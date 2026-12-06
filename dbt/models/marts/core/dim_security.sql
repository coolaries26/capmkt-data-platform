{#-
  One row per symbol and series, taken from the most recent trading day it appeared.
  A simple version for now; history of changes (renames, ISIN changes) arrives with the
  SCD2 snapshot in Phase 6.
-#}

{{ config(materialized='table') }}

with latest as (

    select distinct on (symbol, series)
        symbol,
        series,
        isin,
        instrument_name,
        instrument_type,
        trade_date as last_seen_date
    from {{ ref('stg_bhavcopy_cm') }}
    order by symbol, series, trade_date desc

)

select
    md5(symbol || '|' || series) as security_key,
    *
from latest
