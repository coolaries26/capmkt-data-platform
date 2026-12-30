select symbol, ex_date, count(*) as row_count
from {{ ref('corporate_actions') }}
group by symbol, ex_date
having count(*) > 1
