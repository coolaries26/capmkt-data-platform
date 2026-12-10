{{ config(severity='warn') }}
-- A day that LOADED successfully must have the same number of rows in raw (rows_loaded) and in the fact table.
-- A mismatch means the fact table is behind (e.g. an unprocessed backfill) or has stale rows (a symbol that
-- vanished from a reload). Fix: dbt build --full-refresh --select fct_daily_prices
select trade_date, rows_loaded, fct_rows
from {{ ref('ingestion_health') }}
where fct_in_sync = false
