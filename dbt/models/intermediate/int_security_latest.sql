{#-
  Latest known attributes of each security (one row per symbol and series).
  This is the relation that snapshots/snap_security_master.yml watches for changes.

  Deliberately NO date columns here: a column that changes every day (like "last seen") would make
  every row look changed on every run. Dates live in dim_security instead.
-#}
-- depends_on: {{ ref('stg_bhavcopy_cm') }}
select distinct on (symbol, series)
    md5(symbol || '|' || series) as security_key,
    symbol,
    series,
    isin,
    instrument_name,
    instrument_type
from {{ ref('stg_bhavcopy_cm') }}
order by symbol, series, trade_date desc