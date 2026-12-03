-- Fuel card feed. Vehicle keys sometimes lose their dash, a few dates come as
-- yyyyMMdd, and about three percent of rows arrive without a total. The total
-- is rebuilt from gallons and price and flagged, so cost per mile stays whole.

with typed as (
    select
        trim(txn_id)                                as txn_id,
        {{ normalize_vehicle_id('vehicle_id') }}    as vehicle_id,
        {{ parse_flexible_date('txn_date') }}       as txn_date,
        try_cast(gallons as double)                 as gallons,
        try_cast(price_per_gallon as double)        as price_per_gallon,
        try_cast(total_cost as decimal(12, 2))      as reported_total_cost,
        vendor,
        state
    from {{ source('bronze', 'fuel_transactions') }}
    where nullif(trim(txn_id), '') is not null
    qualify row_number() over (partition by trim(txn_id) order by _ingested_at desc) = 1
)

select
    txn_id,
    vehicle_id,
    txn_date,
    gallons,
    price_per_gallon,
    coalesce(reported_total_cost, cast(round(gallons * price_per_gallon, 2) as decimal(12, 2))) as total_cost,
    reported_total_cost is null as total_cost_derived,
    vendor,
    state
from typed
