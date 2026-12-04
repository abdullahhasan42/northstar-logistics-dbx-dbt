-- Native track, silver layer (Lakeflow Spark Declarative Pipeline, default schema northstar.silver).
--
-- The parsing rules repeat dbt/macros/parsing.sql expression for expression. They are
-- duplicated on purpose: each track has to stand on its own, and the parity check in
-- ops/parity.py is what keeps them honest.
--
-- Expectations show all three policies:
--   warn  (default)          record the failure in the event log, keep the row
--   ON VIOLATION DROP ROW    drop the row and count it
--   ON VIOLATION FAIL UPDATE stop the update; reserved for "this can never happen"

-- ---------------------------------------------------------------- shipments

CREATE OR REFRESH STREAMING TABLE shipments_versions (
  CONSTRAINT shipment_id_present  EXPECT (shipment_id IS NOT NULL) ON VIOLATION DROP ROW,
  CONSTRAINT created_date_parsed  EXPECT (created_date IS NOT NULL),
  CONSTRAINT weight_in_range      EXPECT (weight_lbs BETWEEN 1 AND 50000),
  CONSTRAINT known_status         EXPECT (status IN ('Created', 'PickedUp', 'InTransit', 'Delivered', 'Exception', 'Returned')),
  CONSTRAINT lineage_recorded     EXPECT (_source_file IS NOT NULL) ON VIOLATION FAIL UPDATE
)
COMMENT 'Every version of every shipment the TMS sent, typed. Late corrections arrive here as new versions.'
AS
WITH typed AS (
  SELECT
    nullif(trim(shipment_id), '') AS shipment_id,
    CASE
      WHEN trim(customer_id) RLIKE '^CUST-[0-9]{4}$' THEN trim(customer_id)
      WHEN trim(customer_id) RLIKE '^C[0-9]{5}$'
        THEN concat('CUST-', lpad(cast(cast(substr(trim(customer_id), 2) AS INT) AS STRING), 4, '0'))
      ELSE nullif(trim(customer_id), '')
    END AS customer_id,
    nullif(trim(origin_facility_id), '') AS origin_facility_id,
    nullif(trim(dest_facility_id), '') AS dest_facility_id,
    nullif(trim(driver_id), '') AS driver_id,
    nullif(trim(vehicle_id), '') AS vehicle_id,
    upper(trim(carrier_code)) AS carrier_code,
    CASE
      WHEN created_date RLIKE '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' THEN cast(try_to_timestamp(created_date, 'yyyy-MM-dd') AS DATE)
      WHEN created_date RLIKE '^[0-9]{1,2}/[0-9]{1,2}/[0-9]{4}$' THEN cast(try_to_timestamp(created_date, 'M/d/yyyy') AS DATE)
      WHEN created_date RLIKE '^[0-9]{8}$' THEN cast(try_to_timestamp(created_date, 'yyyyMMdd') AS DATE)
    END AS created_date,
    cast(try_to_timestamp(planned_pickup_date, 'yyyy-MM-dd') AS DATE) AS planned_pickup_date,
    cast(try_to_timestamp(planned_delivery_date, 'yyyy-MM-dd') AS DATE) AS planned_delivery_date,
    cast(try_to_timestamp(actual_delivery_date, 'yyyy-MM-dd') AS DATE) AS actual_delivery_date,
    trim(status) AS status,
    CASE
      WHEN trim(weight_lbs) RLIKE '^[0-9]+$' THEN cast(trim(weight_lbs) AS DOUBLE)
      WHEN lower(trim(weight_lbs)) RLIKE '^[0-9]+ *lbs?$' THEN cast(regexp_extract(trim(weight_lbs), '^([0-9]+)', 1) AS DOUBLE)
    END AS weight_lbs,
    try_cast(planned_miles AS INT) AS planned_miles,
    try_cast(revenue_usd AS DECIMAL(12, 2)) AS revenue_usd,
    try_cast(cost_usd AS DECIMAL(12, 2)) AS cost_usd,
    source_system,
    try_cast(ingested_at AS TIMESTAMP) AS source_extracted_at,
    _ingested_at AS _loaded_at,
    _source_file
  FROM STREAM(northstar.bronze.shipments)
)
SELECT
  *,
  status = 'Delivered' AND actual_delivery_date IS NULL AS delivery_date_missing,
  (created_date IS NULL OR weight_lbs IS NULL OR weight_lbs <= 0 OR weight_lbs > 50000
   OR coalesce(status, '') NOT IN ('Created', 'PickedUp', 'InTransit', 'Delivered', 'Exception', 'Returned')) AS _is_quarantined
FROM typed;

-- Latest version per shipment. AUTO CDC applies versions in source-extract order, so a
-- correction that arrives late but was extracted later still wins, and a stale re-send
-- of an old version cannot overwrite a newer one.
CREATE OR REFRESH STREAMING TABLE shipments
COMMENT 'Current version of each shipment (AUTO CDC, SCD type 1 on shipment_id). Change data feed on.'
TBLPROPERTIES ('delta.enableChangeDataFeed' = 'true')
CLUSTER BY AUTO;

CREATE FLOW shipments_latest AS AUTO CDC INTO shipments
FROM STREAM(shipments_versions)
KEYS (shipment_id)
SEQUENCE BY struct(source_extracted_at, _loaded_at, _source_file)
STORED AS SCD TYPE 1;

-- ---------------------------------------------------------------- tracking events

CREATE OR REFRESH STREAMING TABLE tracking_events (
  CONSTRAINT event_ts_parsed EXPECT (event_ts IS NOT NULL),
  CONSTRAINT event_has_ids   EXPECT (event_id IS NOT NULL AND shipment_id IS NOT NULL),
  CONSTRAINT lineage_recorded EXPECT (_source_file IS NOT NULL) ON VIOLATION FAIL UPDATE
)
COMMENT 'Tracking milestones, flat and nested JSON in one shape, event_ts in UTC. Quarantined rows are flagged, not dropped.'
CLUSTER BY AUTO
AS
WITH src AS (
  SELECT *, coalesce(try_cast(is_nested AS BOOLEAN), raw_payload IS NOT NULL) AS _nested
  FROM STREAM(northstar.bronze.tracking_events)
),
shaped AS (
  SELECT
    CASE WHEN _nested THEN get_json_object(raw_payload, '$.event.id')         ELSE event_id         END AS event_id_raw,
    CASE WHEN _nested THEN get_json_object(raw_payload, '$.shipment.id')      ELSE shipment_id      END AS shipment_id_raw,
    CASE WHEN _nested THEN get_json_object(raw_payload, '$.event.ts')         ELSE event_ts         END AS event_ts_raw,
    CASE WHEN _nested THEN get_json_object(raw_payload, '$.event.status')     ELSE event_status     END AS event_status_raw,
    CASE WHEN _nested THEN get_json_object(raw_payload, '$.location.city')    ELSE location_city    END AS location_city_raw,
    CASE WHEN _nested THEN get_json_object(raw_payload, '$.location.state')   ELSE location_state   END AS location_state_raw,
    CASE WHEN _nested THEN get_json_object(raw_payload, '$.exception.reason') ELSE exception_reason END AS exception_reason_raw,
    CASE WHEN _nested THEN get_json_object(raw_payload, '$.location.geo.lat') ELSE latitude         END AS latitude_raw,
    CASE WHEN _nested THEN get_json_object(raw_payload, '$.location.geo.lon') ELSE longitude        END AS longitude_raw,
    CASE WHEN _nested THEN get_json_object(raw_payload, '$.source')           ELSE source           END AS event_source,
    received_at,
    _nested AS was_nested,
    _ingested_at,
    _source_file
  FROM src
),
typed AS (
  SELECT
    nullif(trim(event_id_raw), '') AS event_id,
    nullif(trim(shipment_id_raw), '') AS shipment_id,
    CASE
      WHEN event_ts_raw RLIKE '(Z|[+-][0-9]{2}:[0-9]{2})$' THEN try_cast(event_ts_raw AS TIMESTAMP)
      WHEN event_ts_raw RLIKE '^[0-9]{4}-[0-9]{2}-[0-9]{2}[ T][0-9]{2}:[0-9]{2}:[0-9]{2}$'
        THEN to_utc_timestamp(try_cast(event_ts_raw AS TIMESTAMP),
               CASE location_state_raw WHEN 'WA' THEN 'America/Los_Angeles' WHEN 'OR' THEN 'America/Los_Angeles'
                                       WHEN 'ID' THEN 'America/Boise' ELSE 'America/Denver' END)
    END AS event_ts,
    event_ts_raw,
    nullif(trim(event_status_raw), '') AS event_status,
    nullif(trim(location_city_raw), '') AS location_city,
    nullif(trim(location_state_raw), '') AS location_state,
    nullif(trim(exception_reason_raw), '') AS exception_reason,
    try_cast(latitude_raw AS DOUBLE) AS latitude,
    try_cast(longitude_raw AS DOUBLE) AS longitude,
    event_source,
    try_cast(received_at AS TIMESTAMP) AS received_at,
    was_nested,
    _ingested_at AS _loaded_at,
    _source_file
  FROM shaped
)
SELECT
  *,
  (event_id IS NULL OR shipment_id IS NULL OR event_ts IS NULL
   OR coalesce(event_status, '') NOT IN ('Created', 'PickedUp', 'InTransit', 'OutForDelivery', 'Delivered', 'Exception', 'Returned')) AS _is_quarantined
FROM typed;

-- ---------------------------------------------------------------- quarantine

-- One table, two flows. Rows land here with the first rule they broke, so the
-- ops team can fix the source and replay instead of losing them.
CREATE OR REFRESH STREAMING TABLE quarantine (
  entity STRING COMMENT 'Source feed',
  record_id STRING COMMENT 'Business key of the rejected row, if it had one',
  reason STRING COMMENT 'First rule the row broke',
  _source_file STRING,
  _loaded_at TIMESTAMP
)
COMMENT 'Rows kept out of gold, with the reason. Counts every rejected version, unlike the dbt model, which keeps the latest.';

CREATE FLOW quarantine_shipments AS INSERT INTO quarantine BY NAME
SELECT
  'shipments' AS entity,
  shipment_id AS record_id,
  CASE
    WHEN created_date IS NULL THEN 'unparseable created_date'
    WHEN weight_lbs IS NULL THEN 'unparseable weight'
    WHEN weight_lbs <= 0 OR weight_lbs > 50000 THEN 'weight out of range'
    ELSE 'unknown status'
  END AS reason,
  _source_file,
  _loaded_at
FROM STREAM(shipments_versions)
WHERE _is_quarantined;

CREATE FLOW quarantine_events AS INSERT INTO quarantine BY NAME
SELECT
  'tracking_events' AS entity,
  event_id AS record_id,
  CASE
    WHEN event_id IS NULL THEN 'missing event_id'
    WHEN shipment_id IS NULL THEN 'missing shipment_id'
    WHEN event_ts IS NULL THEN 'unparseable event_ts'
    ELSE 'unknown status'
  END AS reason,
  _source_file,
  _loaded_at
FROM STREAM(tracking_events)
WHERE _is_quarantined;

-- ---------------------------------------------------------------- customers (SCD type 2)

CREATE TEMPORARY VIEW customers_changes AS
SELECT
  CASE
    WHEN trim(customer_id) RLIKE '^CUST-[0-9]{4}$' THEN trim(customer_id)
    WHEN trim(customer_id) RLIKE '^C[0-9]{5}$'
      THEN concat('CUST-', lpad(cast(cast(substr(trim(customer_id), 2) AS INT) AS STRING), 4, '0'))
    ELSE nullif(trim(customer_id), '')
  END AS customer_id,
  trim(customer_name) AS customer_name,
  city,
  state,
  region,
  tier,
  try_cast(credit_limit_usd AS DECIMAL(12, 2)) AS credit_limit_usd,
  try_cast(active_flag AS BOOLEAN) AS is_active,
  cast(try_to_timestamp(created_at, 'yyyy-MM-dd') AS DATE) AS created_date,
  try_cast(updated_at AS TIMESTAMP) AS updated_at
FROM STREAM(northstar.bronze.customers);

CREATE OR REFRESH STREAMING TABLE customers_history
COMMENT 'Type 2 history of customer accounts (AUTO CDC). The current row has __END_AT null. Mirrors dbt snp_customers.';

CREATE FLOW customers_scd2 AS AUTO CDC INTO customers_history
FROM STREAM(customers_changes)
KEYS (customer_id)
SEQUENCE BY updated_at
STORED AS SCD TYPE 2;

-- ---------------------------------------------------------------- small dimensions and fuel

CREATE OR REFRESH MATERIALIZED VIEW drivers COMMENT 'Driver roster, typed' AS
SELECT
  trim(driver_id) AS driver_id, driver_name, license_class, home_terminal,
  cast(try_to_timestamp(hire_date, 'yyyy-MM-dd') AS DATE) AS hire_date,
  status AS driver_status, try_cast(safety_score AS DOUBLE) AS safety_score
FROM northstar.bronze.drivers
QUALIFY row_number() OVER (PARTITION BY trim(driver_id) ORDER BY _ingested_at DESC) = 1;

CREATE OR REFRESH MATERIALIZED VIEW vehicles COMMENT 'Fleet master, typed' AS
SELECT
  trim(vehicle_id) AS vehicle_id, vin, vehicle_type,
  try_cast(capacity_lbs AS INT) AS capacity_lbs, try_cast(year AS INT) AS model_year,
  status AS vehicle_status,
  cast(try_to_timestamp(last_maintenance_date, 'yyyy-MM-dd') AS DATE) AS last_maintenance_date
FROM northstar.bronze.vehicles
QUALIFY row_number() OVER (PARTITION BY trim(vehicle_id) ORDER BY _ingested_at DESC) = 1;

CREATE OR REFRESH MATERIALIZED VIEW facilities COMMENT 'Facilities with IANA timezone (bronze loaded by COPY INTO)' AS
SELECT
  trim(facility_id) AS facility_id, facility_name, facility_type, city, state,
  try_cast(lat AS DOUBLE) AS latitude, try_cast(lon AS DOUBLE) AS longitude, timezone
FROM northstar.bronze.facilities
QUALIFY row_number() OVER (PARTITION BY trim(facility_id) ORDER BY _ingested_at DESC) = 1;

CREATE OR REFRESH MATERIALIZED VIEW carriers COMMENT 'Carrier reference, read from the same CSV dbt seeds' AS
SELECT carrier_code, carrier_name, carrier_type
FROM read_files('/Volumes/northstar/landing/raw_files/reference/carriers.csv', format => 'csv', header => true, inferSchema => false);

CREATE OR REFRESH MATERIALIZED VIEW decision_assumptions COMMENT 'Targets, thresholds and unit costs for the decision marts, read from the same CSV dbt seeds' AS
SELECT assumption_key, cast(value AS DOUBLE) AS value, unit, basis
FROM read_files('/Volumes/northstar/landing/raw_files/reference/decision_assumptions.csv', format => 'csv', header => true, inferSchema => false);

CREATE OR REFRESH MATERIALIZED VIEW fuel_transactions (
  CONSTRAINT txn_date_parsed EXPECT (txn_date IS NOT NULL)
)
COMMENT 'Fuel card purchases with repaired vehicle keys and dates; missing totals rebuilt from gallons x price' AS
WITH typed AS (
  SELECT
    trim(txn_id) AS txn_id,
    CASE WHEN trim(vehicle_id) RLIKE '^VEH[0-9]{3}$' THEN concat('VEH-', substr(trim(vehicle_id), 4))
         ELSE nullif(trim(vehicle_id), '') END AS vehicle_id,
    CASE
      WHEN txn_date RLIKE '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' THEN cast(try_to_timestamp(txn_date, 'yyyy-MM-dd') AS DATE)
      WHEN txn_date RLIKE '^[0-9]{8}$' THEN cast(try_to_timestamp(txn_date, 'yyyyMMdd') AS DATE)
    END AS txn_date,
    try_cast(gallons AS DOUBLE) AS gallons,
    try_cast(price_per_gallon AS DOUBLE) AS price_per_gallon,
    try_cast(total_cost AS DECIMAL(12, 2)) AS reported_total_cost,
    vendor,
    state
  FROM northstar.bronze.fuel_transactions
  WHERE nullif(trim(txn_id), '') IS NOT NULL
  QUALIFY row_number() OVER (PARTITION BY trim(txn_id) ORDER BY _ingested_at DESC) = 1
)
SELECT
  txn_id, vehicle_id, txn_date, gallons, price_per_gallon,
  coalesce(reported_total_cost, cast(round(gallons * price_per_gallon, 2) AS DECIMAL(12, 2))) AS total_cost,
  reported_total_cost IS NULL AS total_cost_derived,
  vendor, state
FROM typed;
