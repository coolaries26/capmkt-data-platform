{{ config(
    materialized='table',
    schema='core'
) }}

select
    p.price_key,
    p.trade_date,
--    p.security_key,
    p.isin,
    p.symbol,
    p.series,
    p.open_price,
    p.high_price,
    p.low_price,
    p.close_price,
    f.cum_factor,
    round(p.open_price  * f.cum_factor, 4) as open_adj,
    round(p.high_price  * f.cum_factor, 4) as high_adj,
    round(p.low_price   * f.cum_factor, 4) as low_adj,
    round(p.close_price * f.cum_factor, 4) as close_adj,
    p.total_traded_qty,
    p.total_traded_value
from {{ ref('fct_daily_prices') }} p
inner join {{ ref('int_adjustment_factors') }} f
    on f.symbol = p.symbol
   and f.trade_date = p.trade_date
