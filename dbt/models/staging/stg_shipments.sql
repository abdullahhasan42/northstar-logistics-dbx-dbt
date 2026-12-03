/*
  One row per shipment: the latest version the TMS sent.

  Repairs, in the order a row meets them:
    customer_id   legacy C##### keys become CUST-####
    created_date  ISO or M/D/YYYY
    weight_lbs    "12345" or "12345 lbs"
    carrier_code  trimmed and upper-cased ("pck " is PCK)
    versions      newest ingested_at wins; exact re-sends collapse
  Rows that still break a rule are flagged, not dropped (see _is_quarantined).
*/

with source as (
    select * from {{ source('bronze', 'shipments') }}
),

typed as (
    select
        nullif(trim(shipment_id), '')                         as shipment_id,
        {{ normalize_customer_id('customer_id') }}            as customer_id,
        nullif(trim(origin_facility_id), '')                  as origin_facility_id,
        nullif(trim(dest_facility_id), '')                    as dest_facility_id,
        nullif(trim(driver_id), '')                           as driver_id,
        nullif(trim(vehicle_id), '')                          as vehicle_id,
        upper(trim(carrier_code))                             as carrier_code,
        {{ parse_flexible_date('created_date') }}             as created_date,
        {{ parse_flexible_date('planned_pickup_date') }}      as planned_pickup_date,
        {{ parse_flexible_date('planned_delivery_date') }}    as planned_delivery_date,
        {{ parse_flexible_date('actual_delivery_date') }}     as actual_delivery_date,
        trim(status)                                          as status,
        {{ parse_weight_lbs('weight_lbs') }}                  as weight_lbs,
        try_cast(planned_miles as int)                        as planned_miles,
        try_cast(revenue_usd as decimal(12, 2))               as revenue_usd,
        try_cast(cost_usd as decimal(12, 2))                  as cost_usd,
        source_system,
        try_cast(ingested_at as timestamp)                    as source_extracted_at,
        _ingested_at                                          as _loaded_at,
        _source_file
    from source
),

latest as (
    select *
    from typed
    qualify row_number() over (
        partition by shipment_id
        order by source_extracted_at desc nulls last, _loaded_at desc, _source_file desc
    ) = 1
)

select
    shipment_id,
    customer_id,
    origin_facility_id,
    dest_facility_id,
    driver_id,
    vehicle_id,
    carrier_code,
    created_date,
    planned_pickup_date,
    planned_delivery_date,
    actual_delivery_date,
    status,
    weight_lbs,
    planned_miles,
    revenue_usd,
    cost_usd,
    source_system,
    source_extracted_at,
    _loaded_at,
    _source_file,
    status = 'Delivered' and actual_delivery_date is null as delivery_date_missing,
    (
        shipment_id is null
        or created_date is null
        or weight_lbs is null
        or weight_lbs <= 0
        or weight_lbs > {{ var('max_weight_lbs') }}
        or coalesce(status, '') not in ('Created', 'PickedUp', 'InTransit', 'Delivered', 'Exception', 'Returned')
    ) as _is_quarantined
from latest
