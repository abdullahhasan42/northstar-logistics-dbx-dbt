# Limits

What this project does not do, and what went wrong while building it on Databricks Free
Edition.

## Data

- Every row is synthetic and every data problem is injected by the generator. The
  patterns are realistic, but the numbers do not describe any real carrier.
- Planned miles are the straight-line distance times 1.18. There is no routing engine,
  and the TMS has no deadhead miles, so fuel cost per mile is per loaded mile.
- Delays are whole days and about 86% of deliveries are on time. The median delay is 0
  and the 90th percentile is 1 day on every lane, so lane percentiles do not separate
  lanes. The dashboard charts late share by lane and keeps p50 and p90 in the table.
- The null-key rows that show off the `DROP ROW` expectation start at batch_003. They are
  injected on purpose and described as such.

## Platform behaviour observed while building

- SQL file tasks split on semicolons. A `BEGIN ... END` scripting block in a SQL file
  task fails with a parse error at its first inner statement. The serving switch uses
  session variables and `EXECUTE IMMEDIATE` instead. The variables persist across the
  statements of one task.
- `''` does not escape a quote inside a string built for `EXECUTE IMMEDIATE`. The view
  comments use double-quoted literals inside the single-quoted statement.
- The file-arrival trigger may ignore a path it has already seen. This is unconfirmed.
  After the landing volume was reset and `shipments_batch_001.csv` was uploaded again
  under the same name, the trigger did not fire in seven minutes. Then
  `shipments_batch_002.csv` fired it in about ninety seconds. That fits the trigger
  remembering file paths, but one observation does not prove it. Until it is checked,
  reset the landing volume only together with a fresh drop name.
- Five concurrent tasks per account. The main job gates transformation behind the
  ingestion checks and runs the for-each checks three at a time. At its busiest it runs
  the pipeline, the dbt task and the serverless run that the dbt Python model submits.
- One active pipeline per type. Only this project's pipeline may run while it updates.
- `bundle deploy` publishes the dashboard. Deploying the dashboard resource also
  publishes it inside the workspace, without embedded credentials and shared with nobody.
  The `dashboard_task` refresh needs that published version, and it has refreshed it on
  every prod run since 2 December 2026.
- Source freshness can fail the main job. `northstar_main` ends its dbt task with
  `dbt source freshness`, and the shipments source errors after 48 hours without a new
  load. The job is started by a file landing, so the data is fresh whenever it runs. If
  you run it by hand after a quiet weekend, expect that step to fail after the build has
  already finished.

## Not verified here

- Genie got the fuel question right by the wrong method (see `genie.md`).
- On GitHub, CI runs offline only (`dbt parse`, `dbt ls`, bundle YAML); the repo holds no
  workspace secrets. Slim CI (`state:modified+` with `--defer`) is wired as a manual job
  and has not run. It defers to the manifest of the last main-branch CI build, so unchanged models
  resolve to `dbt_ci`, not to the prod schemas.
- `dbt clone` from prod into CI is documented in the runbook but was not run.
- The manual CI build has not run on GitHub. Its dbt build was proven locally against the
  `ci` target.
