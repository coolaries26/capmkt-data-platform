{{ config(materialized='table', schema='core') }}

with clean_trades as (
    select t.*
    from {{ ref('stg_sim_trades') }} t
    left join {{ ref('recon_trade_breaks') }} b
        on b.trade_id = t.trade_id
    where b.trade_id is null
),

daily_net as (
    select
        trade_date,
        account_id,
        isin,
        sum(case when side = 'B' then quantity else -quantity end) as net_qty_change
    from clean_trades
    group by trade_date, account_id, isin
)

select
    trade_date,
    account_id,
    isin,
    net_qty_change,
    sum(net_qty_change) over (
        partition by account_id, isin
        order by trade_date
        rows between unbounded preceding and current row
    ) as cumulative_qty
from daily_net
