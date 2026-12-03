# Extending Northstar

The repo builds the same marts twice, so most changes come in pairs. This page covers
adding a model, keeping the tracks in step, flipping what serving reads, and dropping one
track for good.

## Add a mart in both tracks

Say ops wants on-time performance by customer tier.

1. In dbt, add `dbt/models/marts/reporting/rpt_on_time_by_tier.sql` reading
   `ref('fct_shipments')`, then describe it in `_reporting.yml`. Give it a contract with
   every `data_type`, because the dashboard depends on the shape. Run
   `dbt build -s rpt_on_time_by_tier` against your dev schema.
2. In the pipeline, add a `CREATE OR REFRESH MATERIALIZED VIEW northstar.gold.rpt_on_time_by_tier`
   to `databricks/src/pipeline/gold.sql`. Use the same name, the same grain and the same
   columns in the same order. Copy the SQL from the dbt model and change only the
   relation names.
3. In `databricks/src/ops/parity.py`, add an entry to `CHECKS`: a row count plus
   one or two sums that would move if the logic drifted.
4. In `databricks/src/ops/serving_switch.sql`, add a `SET VAR view_sql ... EXECUTE IMMEDIATE view_sql` pair for the new
   name.
5. Deploy the bundle and run `northstar_main`. The condition task only lets the serving
   switch run when parity has zero failures, so a mismatch stops the run before anyone sees it.

A staging change works the same way. The parsing rules live in `dbt/macros/parsing.sql`
and are repeated expression for expression in `databricks/src/pipeline/silver.sql`.
Change both, or parity will report the difference.

## Keep parity honest

- Compare sums rounded to cents, never raw doubles. Summation order differs between
  engines.
- pandas rounds half to even and Spark rounds half away from zero. The Python model rounds
  the Spark way on purpose (see `rpt_lane_delay_percentiles.py`).
- Incremental dbt models keep old rows that a materialized view would drop. After a change
  to grain or filters, rebuild with `northstar_rebuild` or `dbt build --full-refresh`
  before trusting a parity run.
- Quarantine tables are not compared. dbt keeps the latest version of a rejected row,
  while the native stream keeps every rejected version.

## Flip what serving reads

Three ways, from quickest to most permanent:

- Run `northstar_serving_switch` with the job parameter `model_source` set to `dbt` or
  `native`. It updates `ops.serving_config` and rebuilds the views.
- Update the config row yourself:
  `UPDATE northstar.ops.serving_config SET model_source = 'native'`. If the switch job's
  table-update trigger is unpaused, it rebuilds the views within a minute. Otherwise run
  the job with `model_source = keep`.
- Change the bundle variable `model_source` and redeploy. Every main run then publishes
  that track after parity passes.

The dashboard and Genie read only `northstar.serving`, so neither needs to change.

## Keep only one track

**dbt only.** Delete the `native_pipeline`, `parity` and `parity_passed` tasks from
`northstar_main`, make `serving_switch` depend on `dbt_build`, and set `model_source` to
`dbt`. Remove `resources/pipeline.yml` and the pipeline task in `northstar_rebuild`. The
silver and gold schemas can then be dropped.

**Native only.** Delete `dbt_build` and the parity pair in the same way, make the switch
depend on `native_pipeline`, and set `model_source` to `native`. The `dbt/` folder and
the CI workflow can go, and so can the `dbt_*` schemas.

Leave the serving switch in place either way. If the other track comes back later, the
dashboard and Genie only need a config change.
