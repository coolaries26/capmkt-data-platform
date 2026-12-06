{#-
  Daily prices, one row per trade_date, symbol and series.

  Incremental with delete+insert on price_key. Each run reprocesses the last `lookback_days`
  (default 7) so that late or re-loaded files replace what is already here. Older corrections
  need a full refresh:  dbt build --full-refresh --select fct_daily_prices

  Known limit: a symbol that disappears from a re-loaded date is not deleted here (delete+insert
  only replaces keys that are present). A full refresh clears it.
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
    where trade_date >= (
        select coalesce(max(trade_date), date '1900-01-01') - {{ var('lookback_days', 7) }}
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
