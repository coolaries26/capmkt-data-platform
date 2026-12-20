{{ config(severity='warn') }}
-- The calendar must reach at least 30 days into the future, otherwise the trading-day check is guessing.
-- Fix: run `load-calendar` (the daily DAG does it as its last task).
select max(cal_date) as calendar_ends_on
from {{ source('ref', 'trading_calendar') }}
having coalesce(max(cal_date), date '1900-01-01') < current_date + 30
