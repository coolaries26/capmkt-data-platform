-- SCD2 sanity: every security must have exactly one CURRENT row (dbt_valid_to is null) in the snapshot.
select security_key, count(*) as current_rows
from {{ ref('snap_security_master') }}
where dbt_valid_to is null
group by security_key
having count(*) <> 1
