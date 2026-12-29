{#-
  One row per expected trading day, with the health of its load. Expected days come from
  ref.trading_calendar (official holidays and observed loads); if that table is empty the model falls back to
  every weekday between the first and last log entry. Any day with a log entry is always included.

  health_status, in priority order:
    LOADED       a SUCCESS load exists
    NO_FILE      the exchange had no file (holiday) and nothing succeeded
    FAILED       only failed attempts
    IN_PROGRESS  only a STARTED attempt (stuck or running)
    MISSING      a weekday with no attempt at all  -> a real gap, something was never ingested

  Set the start of the expected window with the dbt var health_since, for example in dbt_project.yml:
      vars:
        health_since: '2026-11-01'

  fct_in_sync compares the rows the load wrote with the rows in core.fct_daily_prices for that day.
  FALSE means the fact table is behind or ahead of the raw data (for example a backfill that dbt has not
  picked up yet).
-#}

{{ config(materialized='table') }}

with log as (

    select *
    from {{ source('audit', 'ingestion_log') }}
    where dataset = 'bhavcopy_cm'

),

per_date as (

    select
        trade_date,
        count(*)                                           as attempts,
        count(*) filter (where status = 'FAILED')          as failed_attempts,
        max(load_id) filter (where status = 'SUCCESS')     as success_load_id,
        max(rows_loaded) filter (where status = 'SUCCESS') as rows_loaded,
        bool_or(status = 'SUCCESS')                        as has_success,
        bool_or(status = 'NO_FILE')                        as has_no_file,
        bool_or(status = 'STARTED')                        as has_started,
        max(started_at)                                    as last_attempt_at
    from log
    group by trade_date

),

bounds as (

    select min(trade_date) as first_day, max(trade_date) as last_day
    from log

),

weekdays as (

    select d::date as trade_date
    from bounds
    cross join lateral generate_series(bounds.first_day, bounds.last_day, interval '1 day') as d
    where extract(isodow from d) between 1 and 5

),

calendar_table as (

    -- Trading days according to ref.trading_calendar (official holidays plus what was actually observed).
    select c.cal_date as trade_date
    from {{ source('ref', 'trading_calendar') }} c
    cross join bounds b
    where c.is_trading_day
      and c.cal_date between b.first_day and b.last_day

),

calendar as (

    -- `health_since` (dbt var, default: no limit) lets you say "I only expect data from this date on",
    -- so history you have deliberately not loaded does not show up as MISSING.
    select trade_date
    from calendar_table
    where trade_date >= date '{{ var("health_since", "1900-01-01") }}'

    union

    -- Calendar not loaded for this range (ref.trading_calendar empty): fall back to every weekday.
    select trade_date
    from weekdays
    where not exists (select 1 from calendar_table)
      and trade_date >= date '{{ var("health_since", "1900-01-01") }}'

    union

    -- Any day that has a log entry is always shown (special sessions, loads on days the calendar calls closed).
    select trade_date from per_date
),

stg as (

    select trade_date, count(*) as stg_rows
    from {{ ref('stg_bhavcopy_cm') }}
    where series <> 'T0'
    group by trade_date

),

fct as (

    select trade_date, count(*) as fct_rows
    from {{ ref('fct_daily_prices') }}
    group by trade_date

)

select
    c.trade_date,
    'bhavcopy_cm'::text as dataset,
    case
        when coalesce(p.has_success, false)        then 'LOADED'
        when coalesce(p.has_no_file, false)        then 'NO_FILE'
        when coalesce(p.failed_attempts, 0) > 0    then 'FAILED'
        when coalesce(p.has_started, false)        then 'IN_PROGRESS'
        else 'MISSING'
    end as health_status,
    coalesce(p.attempts, 0)        as attempts,
    coalesce(p.failed_attempts, 0) as failed_attempts,
    p.success_load_id,
    p.rows_loaded,
    s.stg_rows,
    f.fct_rows,
    case
        when coalesce(p.has_success, false) then (f.fct_rows is not distinct from s.stg_rows)
    end as fct_in_sync,
    p.last_attempt_at
from calendar c
left join per_date p on p.trade_date = c.trade_date
left join stg s      on s.trade_date = c.trade_date
left join fct f      on f.trade_date = c.trade_date
