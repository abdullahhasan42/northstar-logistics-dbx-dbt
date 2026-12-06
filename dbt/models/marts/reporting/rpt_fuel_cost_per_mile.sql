-- Fuel cost per loaded mile, by vehicle and month. Fuel comes from the card feed,
-- miles from the TMS planned miles of every shipment the vehicle picked up that
-- month. Deadhead miles are not in the TMS, so this is cost per loaded mile and
-- runs higher than a fleet's all-in figure.

with fuel as (
    select
        vehicle_id,
        cast(date_trunc('MONTH', txn_date) as date)   as fuel_month,
        sum(gallons)                                   as gallons,
        sum(total_cost)                                as fuel_cost_usd,
        count_if(total_cost_derived)                   as derived_cost_txns
    from {{ ref('stg_fuel_transactions') }}
    where vehicle_id is not null
      and txn_date is not null
    group by all
),

miles as (
    select
        vehicle_id,
        cast(date_trunc('MONTH', planned_pickup_date) as date) as fuel_month,
        sum(planned_miles)                                      as loaded_miles,
        count(*)                                                as shipments
    from {{ ref('fct_shipments') }}
    where vehicle_id is not null
      and status <> 'Created'
    group by all
)

select
    coalesce(f.vehicle_id, m.vehicle_id)                                   as vehicle_id,
    v.vehicle_type,
    coalesce(f.fuel_month, m.fuel_month)                                   as fuel_month,
    cast(coalesce(m.shipments, 0) as bigint)                               as shipments,
    cast(coalesce(m.loaded_miles, 0) as bigint)                            as loaded_miles,
    cast(round(coalesce(f.gallons, 0), 1) as double)                       as gallons,
    cast(coalesce(f.fuel_cost_usd, 0) as decimal(18, 2))                   as fuel_cost_usd,
    cast(coalesce(f.derived_cost_txns, 0) as bigint)                       as derived_cost_txns,
    cast(round(f.fuel_cost_usd / nullif(m.loaded_miles, 0), 4) as double)  as fuel_cost_per_mile,
    cast(round(m.loaded_miles / nullif(f.gallons, 0), 2) as double)        as loaded_mpg
from fuel f
full outer join miles m
    on f.vehicle_id = m.vehicle_id
   and f.fuel_month = m.fuel_month
left join {{ ref('stg_vehicles') }} v
    on v.vehicle_id = coalesce(f.vehicle_id, m.vehicle_id)
