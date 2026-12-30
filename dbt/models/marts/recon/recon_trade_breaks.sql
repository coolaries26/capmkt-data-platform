{{ config(materialized='table', schema='recon') }}

with evaluated as (
    select
        t.trade_id,
        t.generated_batch,
        t.trade_date,
        t.account_id,
        t.isin,
        t.side,
        t.quantity,
        t.price,
        t.gross_notional,
        p.symbol,
        p.low_price,
        p.high_price,
        p.close_price,
        case
            when c.is_trading_day is distinct from true             then 'NON_TRADING_DAY'
            when p.isin is null                                     then 'UNKNOWN_ISIN_OR_NO_PRICE'
            when t.quantity <= 0                                    then 'INVALID_QUANTITY'
            when t.price < p.low_price or t.price > p.high_price    then 'PRICE_OUTSIDE_DAY_RANGE'
        end as break_type
    from {{ ref('stg_sim_trades') }} t
    left join {{ source('ref', 'trading_calendar') }} c
        on c.cal_date = t.trade_date
    left join {{ ref('fct_daily_prices') }} p
        on p.trade_date = t.trade_date
       and p.isin = t.isin
       and p.series = 'EQ'
)

select *
from evaluated
where break_type is not null
