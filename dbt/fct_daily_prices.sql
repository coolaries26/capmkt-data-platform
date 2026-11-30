{{ config(
    materialized='incremental',
    incremental_strategy='delete+insert',
    unique_key=['trade_date', 'security_key'],
    on_schema_change='append_new_columns'
) }}

select
    s.trade_date,
    {{ dbt_utils.generate_surrogate_key(['s.isin', 's.series']) }} as security_key,
    s.isin, s.symbol, s.series,
    s.open_price, s.high_price, s.low_price, s.close_price, s.prev_close_price,
    s.total_traded_qty, s.total_traded_value,
    case when s.prev_close_price > 0
         then round((s.close_price / s.prev_close_price - 1) * 100, 4) end as day_return_pct
from {{ ref('stg_bhavcopy_cm') }} s
{% if is_incremental() %}
where s.trade_date >= (select coalesce(max(trade_date), date '1900-01-01') - interval '3 days' from {{ this }})
{% endif %}
