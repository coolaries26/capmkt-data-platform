{#-
  One row per trading day: breadth (advancers, decliners, unchanged) and traded volume and value.
  Built from fct_daily_prices, so it refreshes whenever the fact table does.
-#}

{{ config(materialized='table') }}

select
    trade_date,
    count(*)                                                        as securities,
    count(*) filter (where series = 'EQ')                           as eq_securities,
    count(*) filter (where close_price > prev_close_price)          as advancers,
    count(*) filter (where close_price < prev_close_price)          as decliners,
    count(*) filter (where close_price = prev_close_price)          as unchanged,
    sum(total_traded_qty)                                           as total_traded_qty,
    sum(total_traded_value)                                         as total_traded_value,
    sum(total_trades)                                               as total_trades,
    round(avg(daily_return_pct) filter (where series = 'EQ'), 4)    as avg_return_pct_eq
from {{ ref('fct_daily_prices') }}
group by trade_date