select
    load_id,
    {{ stg_select('sec_bhavdata_full') }},
    loaded_at
from {{ source('raw', 'sec_bhavdata_full') }} r
where exists (
    select 1
    from {{ source('audit', 'ingestion_log') }} l
    where l.load_id = r.load_id
      and l.status = 'SUCCESS'
)
