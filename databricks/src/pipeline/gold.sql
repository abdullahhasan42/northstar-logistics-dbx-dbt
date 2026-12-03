-- Native track, gold layer. Same table names, grain and column order as dbt_marts,
-- so the serving views can point at either one without the dashboard noticing.
-- Written into northstar.gold with fully qualified names; the pipeline's default
-- schema stays silver.

CREATE OR REFRESH MATERIALIZED VIEW northstar.gold.fct_shipments
COMMENT 'One row per shipment, current version, quarantined rows excluded. Mirrors dbt_marts.fct_shipments.'
-- Shipment detail questions filter on a lane and a pickup window together, so the
-- keys are chosen by hand rather than left to CLUSTER BY AUTO.
CLUSTER BY (lane, planned_pickup_date)
AS
SELECT
  s.shipment_id,
  s.customer_id,
  c.customer_name,
  c.tier AS customer_tier,
  c.region AS customer_region,
  s.origin_facility_id,
  o.city AS origin_city,
  o.state AS origin_state,
  s.dest_facility_id,
  d.city AS dest_city,
  d.state AS dest_state,
  concat(o.state, '-', d.state) AS lane,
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
  s.revenue_usd - s.cost_usd AS margin_usd,
  CASE WHEN s.actual_delivery_date IS NULL THEN NULL
       ELSE s.actual_delivery_date <= s.planned_delivery_date END AS is_on_time,
  datediff(s.actual_delivery_date, s.planned_delivery_date) AS delivery_delay_days,
  s.source_system,
  s.source_extracted_at,
  s._loaded_at
FROM northstar.silver.shipments s
LEFT JOIN (SELECT * FROM northstar.silver.customers_history WHERE __END_AT IS NULL) c ON s.customer_id = c.customer_id
LEFT JOIN northstar.silver.facilities o ON s.origin_facility_id = o.facility_id
LEFT JOIN northstar.silver.facilities d ON s.dest_facility_id = d.facility_id
LEFT JOIN northstar.silver.drivers dr ON s.driver_id = dr.driver_id
LEFT JOIN northstar.silver.vehicles v ON s.vehicle_id = v.vehicle_id
LEFT JOIN northstar.silver.carriers car ON s.carrier_code = car.carrier_code
WHERE NOT s._is_quarantined;

CREATE OR REFRESH MATERIALIZED VIEW northstar.gold.fct_tracking_events
COMMENT 'Clean tracking milestones in UTC. Mirrors dbt_marts.fct_tracking_events.'
AS
SELECT
  event_id, shipment_id, event_ts, event_status, location_city, location_state,
  exception_reason, latitude, longitude, event_source, received_at, was_nested, _loaded_at
FROM northstar.silver.tracking_events
WHERE NOT _is_quarantined;

CREATE OR REFRESH MATERIALIZED VIEW northstar.gold.rpt_on_time_performance
COMMENT 'Weekly on-time performance by origin state and carrier; undated deliveries counted apart. Mirrors dbt rpt_on_time_performance v2.'
AS
SELECT
  cast(date_trunc('WEEK', planned_delivery_date) AS DATE) AS delivery_week,
  origin_state,
  carrier_code,
  carrier_name,
  count(*) AS delivered_count,
  count_if(NOT delivery_date_missing) AS dated_delivery_count,
  count_if(is_on_time) AS on_time_count,
  count_if(NOT is_on_time) AS late_count,
  count_if(delivery_date_missing) AS undated_delivery_count,
  cast(round(count_if(is_on_time) / nullif(count_if(NOT delivery_date_missing), 0), 4) AS DOUBLE) AS on_time_rate,
  cast(round(avg(delivery_delay_days), 2) AS DOUBLE) AS avg_delay_days,
  cast(sum(revenue_usd) AS DECIMAL(18, 2)) AS total_revenue_usd,
  cast(sum(margin_usd) AS DECIMAL(18, 2)) AS total_margin_usd
FROM northstar.gold.fct_shipments
WHERE status = 'Delivered'
GROUP BY ALL;

CREATE OR REFRESH MATERIALIZED VIEW northstar.gold.rpt_driver_scorecard
COMMENT 'Delivery performance per driver. Mirrors dbt_marts.rpt_driver_scorecard.'
AS
SELECT
  driver_id,
  driver_name,
  count(*) AS delivered_shipments,
  count_if(NOT delivery_date_missing) AS dated_deliveries,
  count_if(is_on_time) AS on_time_deliveries,
  cast(round(count_if(is_on_time) / nullif(count_if(NOT delivery_date_missing), 0), 4) AS DOUBLE) AS on_time_rate,
  cast(round(avg(delivery_delay_days), 2) AS DOUBLE) AS avg_delay_days,
  cast(sum(revenue_usd) AS DECIMAL(18, 2)) AS revenue_usd,
  min(actual_delivery_date) AS first_delivery_date,
  max(actual_delivery_date) AS last_delivery_date
FROM northstar.gold.fct_shipments
WHERE status = 'Delivered' AND driver_id IS NOT NULL
GROUP BY ALL;

CREATE OR REFRESH MATERIALIZED VIEW northstar.gold.rpt_fuel_cost_per_mile
COMMENT 'Fuel cost per loaded mile by vehicle and month. Mirrors dbt_marts.rpt_fuel_cost_per_mile.'
AS
WITH fuel AS (
  SELECT vehicle_id, cast(date_trunc('MONTH', txn_date) AS DATE) AS fuel_month,
         sum(gallons) AS gallons, sum(total_cost) AS fuel_cost_usd, count_if(total_cost_derived) AS derived_cost_txns
  FROM northstar.silver.fuel_transactions
  WHERE vehicle_id IS NOT NULL AND txn_date IS NOT NULL
  GROUP BY ALL
),
miles AS (
  SELECT vehicle_id, cast(date_trunc('MONTH', planned_pickup_date) AS DATE) AS fuel_month,
         sum(planned_miles) AS loaded_miles, count(*) AS shipments
  FROM northstar.gold.fct_shipments
  WHERE vehicle_id IS NOT NULL AND status <> 'Created'
  GROUP BY ALL
)
SELECT
  coalesce(f.vehicle_id, m.vehicle_id) AS vehicle_id,
  v.vehicle_type,
  coalesce(f.fuel_month, m.fuel_month) AS fuel_month,
  cast(coalesce(m.shipments, 0) AS BIGINT) AS shipments,
  cast(coalesce(m.loaded_miles, 0) AS BIGINT) AS loaded_miles,
  cast(round(coalesce(f.gallons, 0), 1) AS DOUBLE) AS gallons,
  cast(coalesce(f.fuel_cost_usd, 0) AS DECIMAL(18, 2)) AS fuel_cost_usd,
  cast(coalesce(f.derived_cost_txns, 0) AS BIGINT) AS derived_cost_txns,
  cast(round(f.fuel_cost_usd / nullif(m.loaded_miles, 0), 4) AS DOUBLE) AS fuel_cost_per_mile,
  cast(round(m.loaded_miles / nullif(f.gallons, 0), 2) AS DOUBLE) AS loaded_mpg
FROM fuel f
FULL OUTER JOIN miles m ON f.vehicle_id = m.vehicle_id AND f.fuel_month = m.fuel_month
LEFT JOIN northstar.silver.vehicles v ON v.vehicle_id = coalesce(f.vehicle_id, m.vehicle_id);

CREATE OR REFRESH MATERIALIZED VIEW northstar.gold.rpt_lane_delay_percentiles
COMMENT 'Median and 90th percentile delivery delay per state-to-state lane. Mirrors the dbt Python model.'
AS
SELECT
  concat(origin_state, '-', dest_state) AS lane,
  origin_state,
  dest_state,
  count(*) AS delivered_count,
  cast(round(percentile(delivery_delay_days, 0.5), 2) AS DOUBLE) AS p50_delay_days,
  cast(round(percentile(delivery_delay_days, 0.9), 2) AS DOUBLE) AS p90_delay_days,
  cast(round(avg(delivery_delay_days), 2) AS DOUBLE) AS avg_delay_days,
  cast(round(avg(CASE WHEN is_on_time THEN 1.0 ELSE 0.0 END), 4) AS DOUBLE) AS on_time_rate
FROM northstar.gold.fct_shipments
WHERE status = 'Delivered' AND actual_delivery_date IS NOT NULL
GROUP BY ALL;
