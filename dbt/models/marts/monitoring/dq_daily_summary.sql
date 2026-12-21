{#-
  One row per calendar day with test outcomes across all runs that day, and an overall status:
    FAIL  at least one test failed or errored
    WARN  no failures, at least one warning
    PASS  everything passed
  For the state right now, use dq_latest.
-#}

{{ config(materialized='view') }}

select
    run_at::date                                         as run_date,
    count(distinct invocation_id)                        as runs,
    count(*)                                             as results,
    count(*) filter (where status = 'pass')              as passed,
    count(*) filter (where status = 'warn')              as warned,
    count(*) filter (where status in ('fail', 'error'))  as failed,
    count(*) filter (where status = 'skipped')           as skipped,
    case
        when count(*) filter (where status in ('fail', 'error')) > 0 then 'FAIL'
        when count(*) filter (where status = 'warn') > 0             then 'WARN'
        else 'PASS'
    end                                                  as overall_status
from {{ source('monitoring', 'dq_test_results') }}
group by 1