-- Serving switch. Points every northstar.serving view at one track:
--   model_source = dbt     ->  northstar.dbt_marts.<mart>
--   model_source = native  ->  northstar.gold.<mart>
-- The dashboard and the Genie space only ever read northstar.serving, so flipping
-- tracks is a config change and one task run, not a redeploy.
--
-- Parameter :model_source  'dbt' or 'native' changes the switch; anything else
--                          (for example 'keep') rebuilds the views from the current setting.
--
-- A SQL file task runs statements one at a time, split on semicolons, so this uses
-- session variables and EXECUTE IMMEDIATE rather than a BEGIN ... END script.

UPDATE northstar.ops.serving_config
SET model_source = :model_source,
    updated_at = current_timestamp(),
    updated_by = 'serving_switch task'
WHERE :model_source IN ('dbt', 'native')
  AND model_source <> :model_source;

DECLARE OR REPLACE VARIABLE chosen STRING;
DECLARE OR REPLACE VARIABLE source_schema STRING;
DECLARE OR REPLACE VARIABLE view_sql STRING;

SET VAR chosen = (SELECT max(model_source) FROM northstar.ops.serving_config);
SET VAR source_schema = CASE chosen WHEN 'dbt' THEN 'dbt_marts' WHEN 'native' THEN 'gold' END;
SELECT CASE WHEN source_schema IS NULL THEN raise_error('ops.serving_config.model_source must be dbt or native') END AS guard;

SET VAR view_sql = 'CREATE OR REPLACE VIEW northstar.serving.fct_shipments COMMENT "Reads northstar.' || source_schema || '.fct_shipments (model_source ' || chosen || ')" AS SELECT * FROM northstar.' || source_schema || '.fct_shipments';
EXECUTE IMMEDIATE view_sql;

SET VAR view_sql = 'CREATE OR REPLACE VIEW northstar.serving.fct_tracking_events COMMENT "Reads northstar.' || source_schema || '.fct_tracking_events (model_source ' || chosen || ')" AS SELECT * FROM northstar.' || source_schema || '.fct_tracking_events';
EXECUTE IMMEDIATE view_sql;

SET VAR view_sql = 'CREATE OR REPLACE VIEW northstar.serving.rpt_on_time_performance COMMENT "Reads northstar.' || source_schema || '.rpt_on_time_performance (model_source ' || chosen || ')" AS SELECT * FROM northstar.' || source_schema || '.rpt_on_time_performance';
EXECUTE IMMEDIATE view_sql;

SET VAR view_sql = 'CREATE OR REPLACE VIEW northstar.serving.rpt_driver_scorecard COMMENT "Reads northstar.' || source_schema || '.rpt_driver_scorecard (model_source ' || chosen || ')" AS SELECT * FROM northstar.' || source_schema || '.rpt_driver_scorecard';
EXECUTE IMMEDIATE view_sql;

SET VAR view_sql = 'CREATE OR REPLACE VIEW northstar.serving.rpt_fuel_cost_per_mile COMMENT "Reads northstar.' || source_schema || '.rpt_fuel_cost_per_mile (model_source ' || chosen || ')" AS SELECT * FROM northstar.' || source_schema || '.rpt_fuel_cost_per_mile';
EXECUTE IMMEDIATE view_sql;

SET VAR view_sql = 'CREATE OR REPLACE VIEW northstar.serving.rpt_lane_delay_percentiles COMMENT "Reads northstar.' || source_schema || '.rpt_lane_delay_percentiles (model_source ' || chosen || ')" AS SELECT * FROM northstar.' || source_schema || '.rpt_lane_delay_percentiles';
EXECUTE IMMEDIATE view_sql;

-- Decision marts: what to act on, with the owner and the estimated saving.

SET VAR view_sql = 'CREATE OR REPLACE VIEW northstar.serving.dec_leadership_scorecard COMMENT "Reads northstar.' || source_schema || '.dec_leadership_scorecard (model_source ' || chosen || ')" AS SELECT * FROM northstar.' || source_schema || '.dec_leadership_scorecard';
EXECUTE IMMEDIATE view_sql;

SET VAR view_sql = 'CREATE OR REPLACE VIEW northstar.serving.dec_carrier_mix COMMENT "Reads northstar.' || source_schema || '.dec_carrier_mix (model_source ' || chosen || ')" AS SELECT * FROM northstar.' || source_schema || '.dec_carrier_mix';
EXECUTE IMMEDIATE view_sql;

SET VAR view_sql = 'CREATE OR REPLACE VIEW northstar.serving.dec_driver_coaching_queue COMMENT "Reads northstar.' || source_schema || '.dec_driver_coaching_queue (model_source ' || chosen || ')" AS SELECT * FROM northstar.' || source_schema || '.dec_driver_coaching_queue';
EXECUTE IMMEDIATE view_sql;

SET VAR view_sql = 'CREATE OR REPLACE VIEW northstar.serving.dec_winter_lane_buffer COMMENT "Reads northstar.' || source_schema || '.dec_winter_lane_buffer (model_source ' || chosen || ')" AS SELECT * FROM northstar.' || source_schema || '.dec_winter_lane_buffer';
EXECUTE IMMEDIATE view_sql;

SET VAR view_sql = 'CREATE OR REPLACE VIEW northstar.serving.dec_fuel_policy COMMENT "Reads northstar.' || source_schema || '.dec_fuel_policy (model_source ' || chosen || ')" AS SELECT * FROM northstar.' || source_schema || '.dec_fuel_policy';
EXECUTE IMMEDIATE view_sql;

SET VAR view_sql = 'CREATE OR REPLACE VIEW northstar.serving.decision_assumptions COMMENT "Targets, thresholds and unit costs behind the decision marts (model_source ' || chosen || ')" AS SELECT assumption_key, value, unit, basis FROM '
  || CASE chosen WHEN 'dbt' THEN 'northstar.dbt_seeds.decision_assumptions' ELSE 'northstar.silver.decision_assumptions' END;
EXECUTE IMMEDIATE view_sql;

-- Data health views. The dashboard and Genie read only northstar.serving, so the
-- operational evidence is exposed here too. Quarantine follows the switch; the rest
-- describe bronze and ops, which both tracks share.

SET VAR view_sql = 'CREATE OR REPLACE VIEW northstar.serving.health_quarantine COMMENT "Rows kept out of the marts, with the first rule they broke (model_source ' || chosen || ')" AS SELECT entity, record_id, reason, _source_file, _loaded_at FROM '
  || CASE chosen WHEN 'dbt' THEN 'northstar.dbt_staging.int_quarantine_records' ELSE 'northstar.silver.quarantine' END;
EXECUTE IMMEDIATE view_sql;

CREATE OR REPLACE VIEW northstar.serving.health_late_corrections
COMMENT 'Per landed shipments file: new shipments, status moves, late corrections to delivered shipments, and same-file re-sends'
AS
WITH versions AS (
  SELECT
    shipment_id,
    regexp_extract(_source_file, 'shipments_([a-z0-9_]+)[.]csv', 1) AS batch,
    min(_ingested_at) OVER (PARTITION BY _source_file) AS landed_at,
    trim(status) AS status,
    lag(trim(status)) OVER (PARTITION BY shipment_id ORDER BY try_cast(ingested_at AS TIMESTAMP), _ingested_at) AS prev_status,
    lag(_source_file) OVER (PARTITION BY shipment_id ORDER BY try_cast(ingested_at AS TIMESTAMP), _ingested_at) AS prev_file,
    _source_file
  FROM northstar.bronze.shipments
  WHERE shipment_id IS NOT NULL
)
SELECT
  batch,
  min(landed_at) AS landed_at,
  count(*) AS rows_in_file,
  count_if(prev_status IS NULL) AS new_shipments,
  count_if(prev_file <> _source_file AND prev_status <> 'Delivered') AS status_moves,
  count_if(prev_file <> _source_file AND prev_status = 'Delivered') AS late_corrections,
  count_if(prev_file = _source_file) AS same_file_resends
FROM versions
GROUP BY batch;

CREATE OR REPLACE VIEW northstar.serving.health_parity
COMMENT 'Parity checks from the most recent run: row counts and key sums per mart in both tracks'
AS
SELECT run_id, checked_at, mart, metric, dbt_value, native_value, abs_diff, passed
FROM northstar.ops.parity_results
WHERE run_id = (SELECT max_by(run_id, checked_at) FROM northstar.ops.parity_results);

CREATE OR REPLACE VIEW northstar.serving.health_freshness
COMMENT 'Last bronze load per feed and hours since, measured on _ingested_at'
AS
SELECT feed, rows, last_loaded_at, round((unix_timestamp(current_timestamp()) - unix_timestamp(last_loaded_at)) / 3600, 1) AS hours_since_load
FROM (
  SELECT 'shipments' AS feed, count(*) AS rows, max(_ingested_at) AS last_loaded_at FROM northstar.bronze.shipments
  UNION ALL SELECT 'tracking_events', count(*), max(_ingested_at) FROM northstar.bronze.tracking_events
  UNION ALL SELECT 'fuel_transactions', count(*), max(_ingested_at) FROM northstar.bronze.fuel_transactions
  UNION ALL SELECT 'customers', count(*), max(_ingested_at) FROM northstar.bronze.customers
  UNION ALL SELECT 'drivers', count(*), max(_ingested_at) FROM northstar.bronze.drivers
  UNION ALL SELECT 'vehicles', count(*), max(_ingested_at) FROM northstar.bronze.vehicles
  UNION ALL SELECT 'facilities', count(*), max(_ingested_at) FROM northstar.bronze.facilities
);
