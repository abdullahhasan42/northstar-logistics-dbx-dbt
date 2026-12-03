{{
  config(
    materialized='incremental',
    incremental_strategy='merge',
    unique_key='shipment_id',
    on_schema_change='append_new_columns',
    liquid_clustered_by=['planned_delivery_date'],
    tblproperties={'delta.enableChangeDataFeed': 'true'}
  )
}}

/*
  One row per shipment, current version. Incremental merge on shipment_id.

  Late corrections are the reason this is a merge and not an append: a proof
  of delivery or a rebill can arrive weeks after the shipment closed, as a new
  row with the same shipment_id. The filter keys on the bronze load time
  (_loaded_at), not on any business date, so a correction to a March shipment
  that lands today is picked up today. The lookback covers loads that commit
  slightly out of order.
*/

select
    shipment_id,
    customer_id,
    customer_name,
    customer_tier,
    customer_region,
    origin_facility_id,
    origin_city,
    origin_state,
    dest_facility_id,
    dest_city,
    dest_state,
    lane,
    driver_id,
    driver_name,
    vehicle_id,
    vehicle_type,
    carrier_code,
    carrier_name,
    created_date,
    planned_pickup_date,
    planned_delivery_date,
    actual_delivery_date,
    status,
    delivery_date_missing,
    weight_lbs,
    planned_miles,
    revenue_usd,
    cost_usd,
    margin_usd,
    is_on_time,
    delivery_delay_days,
    source_system,
    source_extracted_at,
    _loaded_at
from {{ ref('int_shipments_enriched') }}

{% if is_incremental() %}
where _loaded_at > (select max(_loaded_at) from {{ this }}) - interval {{ var('lookback_days') }} days
{% endif %}
