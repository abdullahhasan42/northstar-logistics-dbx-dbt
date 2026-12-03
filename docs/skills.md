# Skills shown in this repo

One table per credential, and each row names the file that covers the topic. Rows marked `(runbook only)` are written down but were not run in this build.

Sources, retrieved 2026-12-02:
- Databricks Certified Data Engineer Associate: domain names and weights from https://www.databricks.com/learn/certification/data-engineer-associate (exam guide dated August 2026)
- dbt Analytics Engineering Certification: the seven topics of the dbt Labs study guide (updated for dbt Core 1.11), https://www.getdbt.com/dbt-assets/certifications/dbt-certificate-study-guide

## Databricks Certified Data Engineer Associate

| Exam domain (weight) | Where | What it shows |
|---|---|---|
| Databricks Intelligence Platform (6%) | `databricks/src/ops/setup.sql` | One Unity Catalog catalog, a schema per layer, a managed volume for landing files |
| | `databricks/resources/jobs.yml` | Serverless notebook, SQL, pipeline and dbt tasks on one SQL warehouse found by name |
| Data Ingestion and Loading (21%) | `databricks/src/ingest/autoloader_bronze.py` | Auto Loader with `availableNow`, schema location and checkpoint in the volume, `rescue` schema evolution, `_metadata.file_path` lineage |
| | `databricks/src/ingest/copy_into_facilities.sql` | Idempotent `COPY INTO` into a schemaless table with `mergeSchema` |
| | `databricks/src/ingest/check_entity.py` | Exactly-once proof per feed: landed CSV records against bronze rows |
| | `databricks/src/pipeline/silver.sql` | Nested JSON pulled apart with `get_json_object`; `read_files` for a reference CSV |
| Data Transformation and Modeling (22%) | `databricks/src/pipeline/silver.sql` | Streaming tables with expectations on all three policies (warn, `DROP ROW`, `FAIL UPDATE`), a quarantine table fed by two flows |
| | `databricks/src/pipeline/silver.sql` | `AUTO CDC` as SCD type 1 (latest shipment version) and SCD type 2 (customer history) |
| | `databricks/src/pipeline/gold.sql` | Materialized views at the same grain as the dbt marts; percentiles, `GROUP BY ALL`, a full outer join |
| | `dbt/macros/parsing.sql` | Mixed date formats, unit-suffixed weights, three timestamp dialects moved to UTC |
| Working with Lakeflow Jobs (16%) | `databricks/resources/jobs.yml` | Multi-task DAG with retries, a for-each task, a condition task on a task value, pipeline, dbt, SQL file and dashboard tasks |
| | `databricks/resources/jobs.yml` | File-arrival trigger, a schedule that calls another job (`run_job_task`), a table-update trigger, all deployed paused |
| | `docs/runbook.md` | Repairing a failed run with `latest_repair_id` after the first repair (runbook only) |
| Implementing CI/CD (10%) | `databricks/databricks.yml` | Asset bundle with variables, a warehouse `lookup`, a development target and a production target rooted in the deploying user's home |
| | `.github/workflows/ci.yml` | Offline `dbt parse` and `dbt ls` on every push; by hand, the dbt build in a CI schema and `bundle validate` for both targets |
| Troubleshooting, Monitoring, and Optimization (10%) | `databricks/resources/pipeline.yml` | Pipeline event log published as the Delta table `ops.pipeline_event_log`, so expectation results can be queried with SQL |
| | `databricks/src/ops/delta_maintenance.sql` | `OPTIMIZE` on the two largest dbt tables, `DESCRIBE HISTORY` kept in `ops.table_history`, a `VERSION AS OF` row-count check, and a `RESTORE` drill on a deep clone |
| | `databricks/src/pipeline/gold.sql` | Liquid clustering chosen by hand, `CLUSTER BY (lane, planned_pickup_date)`, on the shipment fact that is filtered by both |
| | `databricks/src/pipeline/silver.sql` | `CLUSTER BY AUTO` and change data feed on the silver shipment table |
| | `databricks/src/ops/parity.py` | Row counts and key sums compared across two implementations, written to a table |
| Governance and Security (15%) | `databricks/src/ops/setup.sql` | `GRANT USE CATALOG`, `USE SCHEMA` and `SELECT` on the serving schema to `account users` |
| | `dbt/dbt_project.yml` | `persist_docs` writes table and column comments into Unity Catalog |
| | `docs/screenshots.md` | Unity Catalog lineage from bronze to the serving views (capture listed, screenshot not taken yet) |

## dbt Analytics Engineering Certification

| Study guide topic | Where | What it shows |
|---|---|---|
| Developing and optimizing dbt models | `dbt/models/staging`, `intermediate`, `marts` | Sources, staging views, an ephemeral join model, table marts |
| | `dbt/models/marts/core/fct_shipments.sql` | Incremental `merge` with a lookback on load time, chosen because late corrections update old rows |
| | `dbt/models/marts/core/fct_tracking_events.sql` | `microbatch` by month with `event_time` and `lookback`, chosen because events never change once sent |
| | `dbt/models/marts/reporting/rpt_lane_delay_percentiles.py` | A Python model on serverless compute |
| | `dbt/snapshots/snp_customers.yml` | Snapshot defined in YAML with `hard_deletes` |
| | `dbt/dbt_project.yml` | Folder configs, and a `grants` config giving `account users` select on the marts |
| | `dbt/packages.yml` | The dbt_utils package, used by the generic tests |
| | `dbt/macros/generate_schema_name.sql` | Schema routing per target, documented in the macro |
| Managing dbt models governance | `dbt/models/marts/reporting/_reporting.yml` | Enforced contracts with `not_null` constraints, model versions with a `deprecation_date`, a latest-version alias |
| | `dbt/models/groups_and_exposures.yml` | Groups, with `access` levels (private, protected, public) set per folder in `dbt_project.yml` |
| Implementing dbt tests | `dbt/models/staging/_staging.yml` | Two unit tests on the parsing logic; generic tests using `arguments:` and `config: severity` |
| | `dbt/tests/generic/matches_pattern.sql` | A custom generic test |
| | `dbt/tests/assert_on_time_rate_in_band.sql` | A singular test with its band taken from the generator |
| Implementing and maintaining external dependencies | `dbt/models/staging/_sources.yml` | Source freshness on the bronze load timestamp, checked in the job's dbt task and in CI |
| | `dbt/models/groups_and_exposures.yml` | An exposure for the dashboard, its link held in a var |
| Leveraging the dbt state | `.github/workflows/ci.yml` | Slim CI: the default branch publishes its manifest, other runs build `state:modified+ --defer` against it and fall back to a full build when none exists. Wired as a manual job, not yet run |
| | `dbt/selectors.yml` | Named selectors, including `ci_slim`, the same `state:modified+` selection CI runs |
| | `docs/runbook.md` | `dbt retry` after a partial failure (runbook only) |
| Troubleshooting and optimizing dbt pipelines | `docs/runbook.md` | `dbt clone` from the prod manifest into CI (runbook only) |
| Debugging data modeling errors | | Not shown as a separate artifact in this repo |

Documentation is not a topic of its own in the current guide, but it is still here: doc blocks in `dbt/models/docs.md`, and the static docs site built with `dbt docs generate --static` (runbook only).
