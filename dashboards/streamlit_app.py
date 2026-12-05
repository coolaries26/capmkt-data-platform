import os

import pandas as pd
import psycopg
import streamlit as st

st.set_page_config(page_title="capmkt", layout="wide")
st.title("Capital Markets Data Platform")


@st.cache_data(ttl=30)
def query(sql: str) -> pd.DataFrame:
    dsn = (
        f"host={os.environ.get('PGHOST', 'localhost')} port={os.environ.get('PGPORT', '5432')} "
        f"dbname={os.environ['PGDATABASE']} user={os.environ['PGUSER']} password={os.environ['PGPASSWORD']}"
    )
    with psycopg.connect(dsn, connect_timeout=5) as conn, conn.cursor() as cur:
        cur.execute(sql)
        cols = [d.name for d in cur.description]
        return pd.DataFrame(cur.fetchall(), columns=cols)


st.subheader("Ingestion log")
st.dataframe(
    query(
        "select load_id, dataset, trade_date, status, rows_loaded, finished_at "
        "from audit.ingestion_log order by load_id desc limit 20"
    )
)
st.subheader("Rows per trade date")
st.bar_chart(
    query(
        "select trade_date, count(*) as rows from raw.bhavcopy_cm group by 1 order by 1"
    ),
    x="trade_date",
    y="rows",
)
