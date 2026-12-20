{#-
  The CURRENT state of every data-quality test: its most recent result.
  Built over the history table that macros/dq_results.sql fills at the end of each dbt run.
-#}

{{ config(materialized='view') }}

select distinct on (unique_id)
    test_name,
    unique_id,
    test_type,
    tested_model,
    severity,
    status,
    failures,
    run_at,
    invocation_id
from {{ source('monitoring', 'dq_test_results') }}
order by unique_id, run_at desc