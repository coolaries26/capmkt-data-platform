select
    trade_id,
    generated_batch,
    trade_date,
    upper(btrim(account_id)) as account_id,
    upper(btrim(isin))       as isin,
    upper(btrim(side))       as side,
    quantity,
    price,
    (quantity * price)::numeric(20, 4) as gross_notional,
    created_at
from {{ source('raw', 'sim_trades') }}
