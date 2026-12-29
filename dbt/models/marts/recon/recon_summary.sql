{{ config(materialized='table', schema='recon') }}

select
    trade_date,
    break_type,
    count(*)            as break_count,
    sum(gross_notional) as break_notional
from {{ ref('recon_trade_breaks') }}
group by trade_date, break_type
order by trade_date desc, break_count desc
