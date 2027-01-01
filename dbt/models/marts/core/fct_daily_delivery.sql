{{ config(materialized='table', schema='core') }}

select
    p.price_key,
    p.trade_date,
    p.isin,
    p.symbol,
    p.series,
    p.close_price,
    p.vwap,
    p.total_traded_qty,
    p.total_traded_value,
    d.deliverable_qty,
    d.deliverable_pct,
    round((d.deliverable_qty * p.vwap)::numeric, 2) as deliverable_turnover_est
from {{ ref('fct_daily_prices') }} p
inner join {{ ref('stg_sec_bhavdata_full') }} d
    on d.trade_date = p.trade_date
   and d.symbol     = p.symbol
   and d.series     = p.series
where p.series = 'EQ'
