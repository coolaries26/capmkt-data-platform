{#-
  Daily prices, one row per trade_date, symbol and series.

  Incremental (delete+insert on price_key) with a watermark on LOAD time, not on trade date:
  every run picks up the rows loaded since the newest row already here (minus a safety window of
  `reload_window_hours`, default 24, for loads that commit out of order). This means:
    - a new day is picked up                                   (loaded just now)
    - a corrected reload of any old date is picked up          (its rows get a new loaded_at)
    - a historical BACKFILL of any date range is picked up     (loaded after the last dbt run)
  Reprocessing is harmless because delete+insert replaces rows by key.

  A trade_date watermark (the first version of this model) silently ignores a backfill, because the
  backfilled dates are far behind the newest date.

  Known limits:
    - a symbol that disappears from a re-loaded date is not deleted here; a full refresh clears it:
        dbt build --full-refresh --select fct_daily_prices
    - run a full refresh once after changing the logic of this model.
-#}

{{
    config(
        materialized='incremental',
        unique_key='price_key',
        incremental_strategy='delete+insert',
        on_schema_change='append_new_columns'
    )
}}

with src as (

    select * from {{ ref('stg_bhavcopy_cm') }}
    {% if is_incremental() %}
    where loaded_at > (
        select coalesce(max(loaded_at), timestamptz '1900-01-01')
               - interval '{{ var("reload_window_hours", 24) }} hours'
        from {{ this }}
    )
    {% endif %}

)

select
    md5(trade_date::text || '|' || symbol || '|' || series)                      as price_key,
    trade_date,
    symbol,
    series,
    isin,
    instrument_name,
    open_price,
    high_price,
    low_price,
    close_price,
    last_price,
    prev_close_price,
    total_traded_qty,
    total_traded_value,
    total_trades,
    round((close_price - prev_close_price) / nullif(prev_close_price, 0) * 100, 4) as daily_return_pct,
    round((high_price - low_price)         / nullif(prev_close_price, 0) * 100, 4) as range_pct,
    round(total_traded_value / nullif(total_traded_qty, 0), 4)                     as vwap,
    load_id,
    loaded_at
from src
where series <> 'T0'