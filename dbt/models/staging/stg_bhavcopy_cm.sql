{#-
  Staging view over raw.bhavcopy_cm.

  - The column list comes from config/datasets.yml through the stg_select macro (metadata-driven).
  - Only rows that belong to a SUCCESSFUL bhavcopy_cm load are exposed. This keeps out rows written by
    other datasets or by the `load-sample` stand-in command (dataset = 'sample').
  - Materialization and schema (view in `stg`) are set in dbt_project.yml.
-#}

select
    {{ stg_select('bhavcopy_cm') }},
    load_id,
    row_hash,
    loaded_at
from {{ source('raw', 'bhavcopy_cm') }}
where load_id in (
    select load_id
    from {{ source('audit', 'ingestion_log') }}
    where dataset = 'bhavcopy_cm'
      and status = 'SUCCESS'
)
