# Runbook

## Quick start from a clean clone

You need a Databricks workspace (Free Edition works), the Databricks CLI, Python 3.12 and
a personal access token.

1. Create the catalog once, from the SQL editor, because Free Edition refuses it over
   REST: `CREATE CATALOG IF NOT EXISTS northstar;`
2. Set the connection in your shell. The values come from the SQL warehouse's
   connection details:

   ```bash
   export DATABRICKS_HOST=<workspace host>
   export DATABRICKS_TOKEN=<personal access token>
   export DATABRICKS_HTTP_PATH=<warehouse http path>
   export DBT_DEV_SCHEMA=<your sandbox prefix>   # optional, defaults to dbt_dev
   ```

3. Install dbt and set up the profile:

   ```bash
   python -m venv .venv && source .venv/bin/activate
   pip install "dbt-core==1.12.7" "dbt-databricks==1.13.1" pyyaml
   mkdir -p ~/.dbt && cp dbt/profiles.yml.example ~/.dbt/profiles.yml
   cd dbt && dbt deps && cd ..
   ```

4. Deploy the bundle: `cd databricks && databricks bundle deploy -t dev`. Every trigger
   and schedule deploys paused.
5. Run `databricks/src/ops/setup.sql` once, in the SQL editor or as the `setup` task. It
   creates the schemas, the landing volume and the ops tables.
6. Land the history: `python data/simulate_drops.py --history`.
7. Run the main job: `databricks bundle run northstar_main -t dev`.
8. Drop the next day and run again: `python data/simulate_drops.py --next`, or unpause
   the file-arrival trigger and let the drop start the run.

To change the data itself, run `python data/generator/generate.py` (same seed, same
files) and use `--batches` or `--late-rate` to vary it.

## Repair a failed run

Fix the cause, redeploy if code changed, then rerun only the failed tasks. Once a run
has been repaired, the API needs the id of the latest repair:

```python
from databricks.sdk import WorkspaceClient
w = WorkspaceClient()
run = w.jobs.get_run(RUN_ID, include_history=True)
latest = run.repair_history[-1].id if run.repair_history else None
w.jobs.repair_run(run_id=RUN_ID, rerun_all_failed_tasks=True, latest_repair_id=latest)
```

The serving switch in the first full run was fixed exactly this way (see `limits.md`).

## dbt retry

When a local build fails partway, fix the model and run `dbt retry`. It reruns the failed
and skipped nodes from `target/run_results.json` and leaves the rest alone.

## dbt clone, prod into CI

To give CI the prod tables without rebuilding them, fetch the prod manifest and clone:

```bash
dbt clone --target ci --state path/to/prod-manifest-folder
```

On Delta tables this makes shallow clones in `dbt_ci`, so nothing is copied. It is not
part of the CI workflow yet, and it was not run in this build.

## Static docs site

Build the dbt docs against the prod schemas as one self-contained HTML file:

```bash
cd dbt
dbt docs generate --static --target prod
```

The result is `dbt/target/static_index.html`. It opens straight from disk with no
server, and `target/` stays out of the repo.

## Nightly maintenance

```bash
databricks bundle run northstar_nightly -t dev
```

It runs `northstar_main`, then `databricks/src/ops/delta_maintenance.sql`. Results land in
`northstar.ops.table_history` and `northstar.ops.time_travel_check`.

## Start over

When the generator changes, or the landing volume holds files you want gone:

```bash
python data/simulate_drops.py --reset      # empties the feed folders and Auto Loader state
python data/simulate_drops.py --history
databricks bundle run northstar_rebuild -t dev
```

`northstar_rebuild` drops and reloads bronze (facilities included, because COPY INTO keeps
its load history inside the table). It also runs a full refresh of the pipeline and
`dbt build --full-refresh`, then checks parity.

After a reset, give the next drop a file name the trigger has not seen before (see
`limits.md`).

## Quota

- Check `system.billing.usage` before a run phase. It lags by hours, so an empty result
  for today does not mean zero use.
- One run of `northstar_main` runs ten tasks, seven for-each iterations and one pipeline
  update. In this build a run took between 3.7 and 4.9 minutes.
- The account allows five concurrent tasks. Do not run another project's pipeline while
  this one updates.
- Leave every trigger paused when you are done.
