-- Clean shipments joined to their dimensions, with the delivery measures the
-- marts share. Ephemeral: it compiles into fct_shipments and never becomes a table.

with shipments as (
    select * from {{ ref('stg_shipments') }}
    where not _is_quarantined
)

select
    s.shipment_id,
    s.customer_id,
    c.customer_name,
    c.tier                                   as customer_tier,
    c.region                                 as customer_region,
    s.origin_facility_id,
    o.city                                   as origin_city,
    o.state                                  as origin_state,
    s.dest_facility_id,
    d.city                                   as dest_city,
    d.state                                  as dest_state,
    concat(o.state, '-', d.state)            as lane,
    s.driver_id,
    dr.driver_name,
    s.vehicle_id,
    v.vehicle_type,
    s.carrier_code,
    car.carrier_name,
    s.created_date,
    s.planned_pickup_date,
    s.planned_delivery_date,
    s.actual_delivery_date,
    s.status,
    s.delivery_date_missing,
    s.weight_lbs,
    s.planned_miles,
    s.revenue_usd,
    s.cost_usd,
    s.revenue_usd - s.cost_usd               as margin_usd,
    case
        when s.actual_delivery_date is null then null
        else s.actual_delivery_date <= s.planned_delivery_date
    end                                      as is_on_time,
    datediff(s.actual_delivery_date, s.planned_delivery_date) as delivery_delay_days,
    s.source_system,
    s.source_extracted_at,
    s._loaded_at
from shipments s
left join {{ ref('stg_customers') }}  c   on s.customer_id = c.customer_id
left join {{ ref('stg_facilities') }} o   on s.origin_facility_id = o.facility_id
left join {{ ref('stg_facilities') }} d   on s.dest_facility_id = d.facility_id
left join {{ ref('stg_drivers') }}    dr  on s.driver_id = dr.driver_id
left join {{ ref('stg_vehicles') }}   v   on s.vehicle_id = v.vehicle_id
left join {{ ref('carriers') }}       car on s.carrier_code = car.carrier_code
