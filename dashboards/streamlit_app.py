"""capmkt dashboard: ingestion health, market summary, and security history.

Reads the tables dbt builds (monitoring.ingestion_health, core.daily_market_summary, core.dim_security,
core.fct_daily_prices, snapshots.snap_security_master). Before the first `dbt build` those do not exist, so
every query is wrapped and shows a hint instead of a stack trace.
"""

import os

import pandas as pd
import plotly.express as px
import psycopg
import streamlit as st

st.set_page_config(page_title="capmkt", layout="wide")
st.title("Capital Markets Data Platform")


def _dsn() -> str:
    return (
        f"host={os.environ.get('PGHOST', 'localhost')} port={os.environ.get('PGPORT', '5432')} "
        f"dbname={os.environ['PGDATABASE']} user={os.environ['PGUSER']} password={os.environ['PGPASSWORD']}"
    )


@st.cache_data(ttl=30)
def query(sql: str, params: tuple | None = None) -> pd.DataFrame:
    with psycopg.connect(_dsn(), connect_timeout=5) as conn, conn.cursor() as cur:
        cur.execute(sql, params)
        columns = [d.name for d in cur.description]
        return pd.DataFrame(cur.fetchall(), columns=columns)


def safe_query(
    sql: str, params: tuple | None = None, hint: str = "Run `dbt build` first."
) -> pd.DataFrame:
    try:
        return query(sql, params)
    except psycopg.Error as exc:
        st.info(f"Not available yet. {hint}")
        st.caption(str(exc).strip().splitlines()[0])
        return pd.DataFrame()


(
    tab_market,
    tab_symbol,
    tab_health,
    tab_dq,
    tab_corp_actions,
    tab_recon,
    tab_delivery,
) = st.tabs(
    [
        "Market Overview",
        "Symbol Drill-Down",
        "Ingestion Health",
        "Data Quality",
        "Corporate Action",
        "Reconciliation",
        "Delivery Analytics",
    ]
)

# ---------------------------------------------------------------- ingestion health
with tab_health:
    health = safe_query(
        "select * from monitoring.ingestion_health order by trade_date desc"
    )
    if not health.empty:
        counts = health["health_status"].value_counts()
        out_of_sync = int(health["fct_in_sync"].eq(False).sum())
        c1, c2, c3, c4, c5 = st.columns(5)
        c1.metric("Loaded days", int(counts.get("LOADED", 0)))
        c2.metric("Holidays / no file", int(counts.get("NO_FILE", 0)))
        c3.metric("Missing weekdays", int(counts.get("MISSING", 0)))
        c4.metric("Failed days", int(counts.get("FAILED", 0)))
        c5.metric("Fact table out of sync", out_of_sync)

        problems = health[
            health["health_status"].isin(["MISSING", "FAILED", "IN_PROGRESS"])
            | health["fct_in_sync"].eq(False)
        ]
        if problems.empty:
            st.success("No gaps, failures or out-of-sync days.")
        else:
            st.warning(f"{len(problems)} day(s) need attention")
            st.dataframe(problems)

        loaded = health[health["health_status"] == "LOADED"].sort_values("trade_date")
        if not loaded.empty:
            st.subheader("Rows loaded per day")
            st.bar_chart(loaded.set_index("trade_date")["rows_loaded"])
        with st.expander("All days"):
            st.dataframe(health)

    with st.expander("Latest load attempts (audit.ingestion_log)"):
        log = safe_query(
            "select load_id, dataset, trade_date, status, rows_loaded, started_at, finished_at "
            "from audit.ingestion_log order by load_id desc limit 25",
            hint="The database is not reachable.",
        )
        if not log.empty:
            st.dataframe(log)

# ---------------------------------------------------------------- data quality
with tab_dq:
    latest = safe_query(
        "select test_name, tested_model, test_type, severity, status, failures, run_at "
        "from monitoring.dq_latest "
        "order by case status when 'fail' then 1 when 'error' then 1 when 'warn' then 2 else 3 end, test_name"
    )
    if not latest.empty:
        counts = latest["status"].value_counts()
        failing = int(counts.get("fail", 0) + counts.get("error", 0))
        q1, q2, q3, q4 = st.columns(4)
        q1.metric("Tests passing", int(counts.get("pass", 0)))
        q2.metric("Warnings", int(counts.get("warn", 0)))
        q3.metric("Failing", failing)
        q4.metric("Last run", str(latest["run_at"].max())[:19])

        not_ok = latest[latest["status"] != "pass"]
        if not_ok.empty:
            st.success("Every test passed on its latest run.")
        elif failing:
            st.error(f"{failing} test(s) failing")
            st.dataframe(not_ok)
        else:
            st.warning(f"{len(not_ok)} test(s) with warnings")
            st.dataframe(not_ok)

        daily = safe_query(
            "select * from monitoring.dq_daily_summary order by run_date"
        )
        if not daily.empty:
            st.subheader("Test outcomes per day")
            st.bar_chart(daily.set_index("run_date")[["passed", "warned", "failed"]])
        with st.expander("All tests, latest result"):
            st.dataframe(latest)

# ---------------------------------------------------------------- market summary
with tab_market:
    summary = safe_query("select * from core.daily_market_summary order by trade_date")
    if not summary.empty:
        latest = summary.iloc[-1]
        m1, m2, m3, m4 = st.columns(4)
        m1.metric("Latest day", str(latest["trade_date"]))
        m2.metric("Securities traded", int(latest["securities"]))
        m3.metric(
            "Advancers / decliners",
            f"{int(latest['advancers'])} / {int(latest['decliners'])}",
        )
        m4.metric("Traded value", f"{float(latest['total_traded_value'] or 0):,.0f}")

        st.subheader("Traded value")
        st.line_chart(
            summary.set_index("trade_date")["total_traded_value"].astype(float)
        )
        st.subheader("Market breadth")
        st.bar_chart(
            summary.set_index("trade_date")[["advancers", "decliners", "unchanged"]]
        )
        with st.expander("Table"):
            st.dataframe(summary.sort_values("trade_date", ascending=False))

# ---------------------------------------------------------------- securities
with tab_symbol:
    securities = safe_query(
        "select symbol, series, instrument_name from core.dim_security order by symbol, series"
    )
    if not securities.empty:
        labels = [f"{r.symbol} ({r.series})" for r in securities.itertuples()]
        choice = st.selectbox("Security", labels)
        symbol, series = securities.iloc[labels.index(choice)][["symbol", "series"]]

        prices = safe_query(
            "select trade_date, close_price, vwap, daily_return_pct from core.fct_daily_prices "
            "where symbol = %s and series = %s order by trade_date",
            (symbol, series),
        )
        if not prices.empty:
            st.subheader("Close price and VWAP")
            st.line_chart(
                prices.set_index("trade_date")[["close_price", "vwap"]].astype(float)
            )
            with st.expander("Daily prices"):
                st.dataframe(prices.sort_values("trade_date", ascending=False))

        history = safe_query(
            "select instrument_name, isin, instrument_type, dbt_valid_from, dbt_valid_to "
            "from snapshots.snap_security_master where security_key = md5(%s || '|' || %s) "
            "order by dbt_valid_from",
            (symbol, series),
            hint="Run `dbt build` (it also runs the snapshot).",
        )
        if not history.empty:
            st.subheader("Attribute history (SCD2)")
            st.caption(
                "Valid-from/to are when the platform observed each version, not the exchange's effective dates."
            )
            st.dataframe(history)
# ---------------------------------------------------------------- Corporate Action
with tab_corp_actions:
    st.subheader("Corporate Actions — Raw vs. Split/Bonus-Adjusted Close Price")

    actions_df = safe_query(
        "SELECT symbol, ex_date, action_type, price_factor::float AS price_factor, notes "
        "FROM ref.corporate_actions ORDER BY ex_date DESC"
    )
    if not actions_df.empty:
        st.dataframe(actions_df, use_container_width=True, hide_index=True)

        symbols = actions_df["symbol"].unique().tolist()
        selected_sym = st.selectbox("Select Symbol with Corporate Action", symbols)

        adj_df = safe_query(
            """
            SELECT trade_date,
                   close_price::float AS "Raw Close",
                   close_adj::float   AS "Adjusted Close",
                   cum_factor::float  AS cum_factor
            FROM core.fct_daily_prices_adj
            WHERE symbol = %s AND series = 'EQ'
            ORDER BY trade_date
            """,
            params=(selected_sym,),
        )

        if not adj_df.empty:
            fig = px.line(
                adj_df,
                x="trade_date",
                y=["Raw Close", "Adjusted Close"],
                title=f"{selected_sym} — Raw vs. Backward-Adjusted Close Price",
                labels={
                    "value": "Price (INR)",
                    "trade_date": "Trade Date",
                    "variable": "Series",
                },
            )
            ex_rows = actions_df[actions_df["symbol"] == selected_sym]
            for _, r in ex_rows.iterrows():
                fig.add_vline(
                    x=str(r["ex_date"]), line_dash="dash", line_color="orange"
                )
            st.plotly_chart(fig, use_container_width=True)
# ---------------------------------------------------------------- Reconciliation
with tab_recon:
    st.subheader("Trade Reconciliation & Break Management")

    kpi_df = safe_query(
        """
        SELECT
            (SELECT count(*) FROM stg.stg_sim_trades) AS total_trades,
            (SELECT count(*) FROM recon.recon_trade_breaks) AS total_breaks,
            (SELECT coalesce(sum(gross_notional), 0)::float FROM recon.recon_trade_breaks) AS break_notional
        """
    )
    if not kpi_df.empty:
        row = kpi_df.iloc[0]
        total_trades = int(row["total_trades"] or 0)
        total_breaks = int(row["total_breaks"] or 0)
        break_notional = float(row["break_notional"] or 0.0)
        break_pct = (total_breaks / total_trades * 100) if total_trades else 0.0

        c1, c2, c3, c4 = st.columns(4)
        c1.metric("Total Trades", f"{total_trades:,}")
        c2.metric("Total Breaks", f"{total_breaks:,}")
        c3.metric("Break Rate", f"{break_pct:.2f}%")
        c4.metric("Break Notional", f"₹{break_notional:,.2f}")

    by_type_df = safe_query(
        """
        SELECT break_type,
               sum(break_count)::int      AS breaks,
               sum(break_notional)::float AS notional
        FROM recon.recon_summary
        GROUP BY break_type
        ORDER BY breaks DESC
        """
    )
    if not by_type_df.empty:
        fig_breaks = px.bar(
            by_type_df,
            x="break_type",
            y="breaks",
            color="break_type",
            title="Reconciliation Breaks by Category",
        )
        st.plotly_chart(fig_breaks, use_container_width=True)

    breaks_detail_df = safe_query(
        """
        SELECT trade_id, trade_date, account_id, isin, symbol, side,
               quantity, price::float AS price, low_price::float AS low_price,
               high_price::float AS high_price, break_type
        FROM recon.recon_trade_breaks
        ORDER BY trade_date DESC, trade_id DESC
        LIMIT 200
        """
    )
    if not breaks_detail_df.empty:
        st.dataframe(breaks_detail_df, use_container_width=True, hide_index=True)
# ---------------------------------------------------------------- Delivery Analytics
with tab_delivery:
    st.subheader("Institutional Delivery Analytics (EQ Segment)")

    deliv_dates_df = safe_query(
        "SELECT DISTINCT trade_date FROM core.fct_daily_delivery ORDER BY trade_date DESC"
    )
    if deliv_dates_df.empty:
        st.info(
            "No delivery data loaded yet. Run `ingest --dataset sec_bhavdata_full` and `dbt build`."
        )
    else:
        available_dates = deliv_dates_df["trade_date"].tolist()
        selected_deliv_date = st.selectbox(
            "Select Trade Date", available_dates, key="deliv_date"
        )

        summary_df = safe_query(
            """
            SELECT
                count(*)::int AS eq_symbols,
                coalesce(sum(deliverable_turnover_est), 0)::float / 1e7 AS total_deliv_cr,
                coalesce(sum(total_traded_value), 0)::float / 1e7       AS total_traded_cr,
                coalesce(avg(deliverable_pct), 0)::float                AS avg_deliv_pct
            FROM core.fct_daily_delivery
            WHERE trade_date = %s
            """,
            params=(selected_deliv_date,),
        )

        if not summary_df.empty:
            s = summary_df.iloc[0]
            traded_cr = float(s["total_traded_cr"] or 0.0)
            deliv_cr = float(s["total_deliv_cr"] or 0.0)
            value_weighted_pct = (deliv_cr / traded_cr * 100) if traded_cr > 0 else 0.0

            c1, c2, c3, c4 = st.columns(4)
            c1.metric("EQ Symbols", f"{int(s['eq_symbols']):,}")
            c2.metric("Est. Delivery Turnover", f"₹{deliv_cr:,.2f} Cr")
            c3.metric("Value-Weighted Delivery %", f"{value_weighted_pct:.2f}%")
            c4.metric(
                "Equal-Weighted Avg Delivery %", f"{float(s['avg_deliv_pct']):.2f}%"
            )

        top_deliv_df = safe_query(
            """
            SELECT
                symbol,
                close_price::float                   AS close_price,
                vwap::float                          AS vwap,
                total_traded_qty::bigint             AS total_traded_qty,
                deliverable_qty::bigint              AS deliverable_qty,
                deliverable_pct::float               AS deliverable_pct,
                (deliverable_turnover_est / 1e7)::float AS deliv_turnover_cr
            FROM core.fct_daily_delivery
            WHERE trade_date = %s
            ORDER BY deliverable_turnover_est DESC NULLS LAST
            LIMIT 15
            """,
            params=(selected_deliv_date,),
        )

        if not top_deliv_df.empty:
            fig_deliv = px.bar(
                top_deliv_df,
                x="symbol",
                y="deliv_turnover_cr",
                color="deliverable_pct",
                color_continuous_scale="Blues",
                title=f"Top 15 EQ Stocks by Deliverable Turnover (₹ Cr) — {selected_deliv_date}",
                labels={
                    "symbol": "Symbol",
                    "deliv_turnover_cr": "Est. Delivery Turnover (₹ Cr)",
                    "deliverable_pct": "Delivery %",
                },
            )
            st.plotly_chart(fig_deliv, use_container_width=True)

        min_pct = st.slider(
            "Minimum Delivery % Filter", min_value=0, max_value=100, value=50
        )
        filtered_deliv_df = safe_query(
            """
            SELECT
                symbol,
                isin,
                close_price::float                      AS close_price,
                vwap::float                             AS vwap,
                total_traded_qty                        AS traded_qty,
                deliverable_qty                         AS delivery_qty,
                deliverable_pct::float                  AS delivery_pct,
                round((deliverable_turnover_est / 1e7)::numeric, 2)::float AS deliv_turnover_cr
            FROM core.fct_daily_delivery
            WHERE trade_date = %s
              AND deliverable_pct >= %s
            ORDER BY deliverable_turnover_est DESC NULLS LAST
            LIMIT 200
            """,
            params=(selected_deliv_date, min_pct),
        )
        if not filtered_deliv_df.empty:
            st.dataframe(filtered_deliv_df, use_container_width=True, hide_index=True)
