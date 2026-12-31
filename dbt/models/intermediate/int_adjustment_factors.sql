 -- depends_on: {{ ref('fct_daily_prices') }}
{{ config(materialized='view') }}

with prices as (

    select distinct
        symbol,
        trade_date
    from {{ ref('fct_daily_prices') }}

),

actions as (

    select
        upper(btrim(symbol)) as symbol,
        ex_date::date        as ex_date,
        price_factor::numeric(12, 6) as price_factor
    from {{ ref('corporate_actions') }}
    where price_factor > 0

)

select
    p.symbol,
    p.trade_date,
    coalesce(exp(sum(ln(a.price_factor))), 1.0)::numeric(12, 6) as cum_factor
from prices p
left join actions a
    on a.symbol = p.symbol
   and a.ex_date > p.trade_date
group by
    p.symbol,
    p.trade_date
