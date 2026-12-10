{#-
  Current view of each security (one row per symbol and series): latest attributes from
  int_security_latest plus when it was first and last traded.
  For the HISTORY of changes (renames, ISIN changes) see the snapshot snap_security_master.
-#}

{{ config(materialized='table') }}

with seen as (

    select
        symbol,
        series,
        min(trade_date) as first_seen_date,
        max(trade_date) as last_seen_date
    from {{ ref('stg_bhavcopy_cm') }}
    group by symbol, series

)

select
    i.security_key,
    i.symbol,
    i.series,
    i.isin,
    i.instrument_name,
    i.instrument_type,
    s.first_seen_date,
    s.last_seen_date
from {{ ref('int_security_latest') }} i
join seen s
  on s.symbol = i.symbol
 and s.series = i.series