-- Nightly Delta maintenance, run after the main job has rebuilt both tracks.
--
-- The two largest dbt tables get OPTIMIZE. The gold side needs nothing here: its
-- tables are pipeline-managed materialized views, which do not accept OPTIMIZE.
-- The rest is evidence that the table history is usable, not only present:
--   ops.table_history       every DESCRIBE HISTORY row of both tables, kept past log retention
--   ops.time_travel_check   row counts at the current and the previous version, and the
--                           result of a RESTORE drill on a throwaway clone
--
-- Parameter :run_id  the job run id, or anything when run by hand.
--
-- VERSION AS OF and RESTORE only take literals, so the version numbers go through
-- session variables and EXECUTE IMMEDIATE, the same way the serving switch builds views.

CREATE TABLE IF NOT EXISTS northstar.ops.table_history (
  captured_at         TIMESTAMP COMMENT 'When the maintenance task copied the row',
  run_id              STRING    COMMENT 'Job run id of the maintenance run',
  table_name          STRING    COMMENT 'Fully qualified table name',
  version             BIGINT,
  committed_at        TIMESTAMP COMMENT 'Commit time from DESCRIBE HISTORY',
  operation           STRING,
  operation_parameters STRING   COMMENT 'operationParameters as JSON',
  operation_metrics   STRING    COMMENT 'operationMetrics as JSON',
  read_version        BIGINT,
  is_blind_append     BOOLEAN
) COMMENT 'Delta commit history of the maintained tables, one row per table version';

CREATE TABLE IF NOT EXISTS northstar.ops.time_travel_check (
  run_id          STRING,
  checked_at      TIMESTAMP,
  check_name      STRING  COMMENT 'previous_version or restore_drill',
  table_name      STRING,
  compared_version BIGINT COMMENT 'Version read with VERSION AS OF, or restored to',
  current_version BIGINT,
  compared_rows   BIGINT,
  current_rows    BIGINT,
  rows_deleted    BIGINT  COMMENT 'Restore drill only: rows removed before the RESTORE',
  passed          BOOLEAN,
  note            STRING
) COMMENT 'Time travel and RESTORE evidence from the nightly maintenance task';

-- ---------------------------------------------------------------- OPTIMIZE

OPTIMIZE northstar.dbt_marts.fct_tracking_events;
OPTIMIZE northstar.dbt_marts.fct_shipments;

-- ---------------------------------------------------------------- time travel

DECLARE OR REPLACE VARIABLE tt_version BIGINT;
DECLARE OR REPLACE VARIABLE tt_operation STRING;
DECLARE OR REPLACE VARIABLE tt_previous_rows BIGINT;
DECLARE OR REPLACE VARIABLE tt_current_rows BIGINT;

SET VAR (tt_version, tt_operation) = (
  SELECT max(version), max_by(operation, version)
  FROM (DESCRIBE HISTORY northstar.dbt_marts.fct_shipments)
);

SET VAR tt_current_rows = (SELECT count(*) FROM northstar.dbt_marts.fct_shipments);

DECLARE OR REPLACE VARIABLE maintenance_sql STRING;

SET VAR maintenance_sql = 'SELECT count(*) FROM northstar.dbt_marts.fct_shipments VERSION AS OF ' || cast(greatest(tt_version - 1, 0) AS STRING);
EXECUTE IMMEDIATE maintenance_sql INTO tt_previous_rows;

-- OPTIMIZE rewrites files and never rows, so when it made the latest commit the two
-- counts must match. After a merge they may differ, and the difference is the new shipments.
INSERT INTO northstar.ops.time_travel_check
SELECT
  :run_id, current_timestamp(), 'previous_version', 'northstar.dbt_marts.fct_shipments',
  greatest(tt_version - 1, 0), tt_version, tt_previous_rows, tt_current_rows, CAST(NULL AS BIGINT),
  CASE WHEN tt_operation = 'OPTIMIZE' THEN tt_previous_rows = tt_current_rows ELSE true END,
  'latest commit: ' || tt_operation;

-- ---------------------------------------------------------------- history

INSERT INTO northstar.ops.table_history
SELECT h.*
FROM (
  SELECT current_timestamp(), :run_id, 'northstar.dbt_marts.fct_shipments',
         version, `timestamp`, operation, to_json(operationParameters), to_json(operationMetrics),
         readVersion, isBlindAppend
  FROM (DESCRIBE HISTORY northstar.dbt_marts.fct_shipments)
  UNION ALL
  SELECT current_timestamp(), :run_id, 'northstar.dbt_marts.fct_tracking_events',
         version, `timestamp`, operation, to_json(operationParameters), to_json(operationMetrics),
         readVersion, isBlindAppend
  FROM (DESCRIBE HISTORY northstar.dbt_marts.fct_tracking_events)
) AS h (captured_at, run_id, table_name, version, committed_at, operation,
        operation_parameters, operation_metrics, read_version, is_blind_append)
LEFT ANTI JOIN northstar.ops.table_history t
  ON t.table_name = h.table_name AND t.version = h.version;

-- ---------------------------------------------------------------- RESTORE drill
-- A deep clone, so deleting and restoring never touches the dbt table or its files.
-- Dropped at the start as well, in case an earlier drill failed before its cleanup.

DROP TABLE IF EXISTS northstar.ops.restore_drill_shipments;

CREATE TABLE northstar.ops.restore_drill_shipments
DEEP CLONE northstar.dbt_marts.fct_shipments;

DECLARE OR REPLACE VARIABLE drill_version BIGINT;
DECLARE OR REPLACE VARIABLE drill_rows_before BIGINT;
DECLARE OR REPLACE VARIABLE drill_rows_deleted BIGINT;
DECLARE OR REPLACE VARIABLE drill_rows_restored BIGINT;

SET VAR drill_version = (SELECT max(version) FROM (DESCRIBE HISTORY northstar.ops.restore_drill_shipments));
SET VAR drill_rows_before = (SELECT count(*) FROM northstar.ops.restore_drill_shipments);

DELETE FROM northstar.ops.restore_drill_shipments WHERE status = 'Delivered';

SET VAR drill_rows_deleted = drill_rows_before - (SELECT count(*) FROM northstar.ops.restore_drill_shipments);

SET VAR maintenance_sql = 'RESTORE TABLE northstar.ops.restore_drill_shipments TO VERSION AS OF ' || cast(drill_version AS STRING);
EXECUTE IMMEDIATE maintenance_sql;

SET VAR drill_rows_restored = (SELECT count(*) FROM northstar.ops.restore_drill_shipments);

INSERT INTO northstar.ops.time_travel_check
SELECT
  :run_id, current_timestamp(), 'restore_drill', 'northstar.ops.restore_drill_shipments',
  drill_version, (SELECT max(version) FROM (DESCRIBE HISTORY northstar.ops.restore_drill_shipments)),
  drill_rows_before, drill_rows_restored, drill_rows_deleted,
  drill_rows_deleted > 0 AND drill_rows_restored = drill_rows_before,
  'deleted Delivered rows, restored to the clone version';

SELECT CASE
  WHEN drill_rows_deleted = 0 THEN raise_error('restore drill deleted nothing, so it proved nothing')
  WHEN drill_rows_restored <> drill_rows_before THEN raise_error('restore drill: row count after RESTORE does not match the clone')
END AS restore_drill_guard;

DROP TABLE northstar.ops.restore_drill_shipments;
