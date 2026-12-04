# Databricks notebook source
# MAGIC %md
# MAGIC # Parity: dbt marts against native gold
# MAGIC
# MAGIC Both tracks read the same bronze tables and claim to produce the same marts. This notebook
# MAGIC checks the claim: for each mart it computes a row count and a few key sums in
# MAGIC `northstar.dbt_marts` and `northstar.gold`, writes one row per metric to
# MAGIC `northstar.ops.parity_results`, and publishes the number of failed checks as a task value
# MAGIC for the condition task that guards the serving switch.

# COMMAND ----------

dbutils.widgets.text("catalog", "northstar")
dbutils.widgets.text("run_id", "manual")
dbutils.widgets.text("tolerance", "0.01")
catalog = dbutils.widgets.get("catalog")
run_id = dbutils.widgets.get("run_id")
tolerance = float(dbutils.widgets.get("tolerance"))

# Metric expressions per mart. Sums are rounded to cents so float summation order cannot fail a check.
CHECKS = {
    "fct_shipments": {
        "row_count": "count(*)",
        "sum_weight_lbs": "sum(weight_lbs)",
        "sum_revenue_usd": "sum(revenue_usd)",
        "on_time_shipments": "count_if(is_on_time)",
        "undated_deliveries": "count_if(delivery_date_missing)",
    },
    "fct_tracking_events": {
        "row_count": "count(*)",
        "distinct_shipments": "count(DISTINCT shipment_id)",
        "nested_events": "count_if(was_nested)",
        "sum_event_epoch_hours": "sum(floor(unix_timestamp(event_ts) / 3600))",
    },
    "rpt_on_time_performance": {
        "row_count": "count(*)",
        "delivered_count": "sum(delivered_count)",
        "on_time_count": "sum(on_time_count)",
        "undated_delivery_count": "sum(undated_delivery_count)",
    },
    "rpt_driver_scorecard": {
        "row_count": "count(*)",
        "delivered_shipments": "sum(delivered_shipments)",
        "on_time_deliveries": "sum(on_time_deliveries)",
    },
    "rpt_fuel_cost_per_mile": {
        "row_count": "count(*)",
        "loaded_miles": "sum(loaded_miles)",
        "fuel_cost_usd": "sum(fuel_cost_usd)",
    },
    "rpt_lane_delay_percentiles": {
        "row_count": "count(*)",
        "delivered_count": "sum(delivered_count)",
        "sum_p90_delay_days": "sum(p90_delay_days)",
    },
    "dec_leadership_scorecard": {
        "row_count": "count(*)",
        "late_count": "sum(late_count)",
        "act_months": "count_if(status = 'act')",
        "est_late_cost_usd": "sum(est_late_cost_usd)",
    },
    "dec_carrier_mix": {
        "row_count": "count(*)",
        "shift_loads": "sum(shift_loads)",
        "est_saving_usd": "sum(est_saving_usd)",
    },
    "dec_driver_coaching_queue": {
        "row_count": "count(*)",
        "act_drivers": "count_if(status = 'act')",
        "late_deliveries": "sum(late_deliveries)",
    },
    "dec_winter_lane_buffer": {
        "row_count": "count(*)",
        "act_lanes": "count_if(status = 'act')",
        "buffer_days": "sum(buffer_days)",
        "est_saving_usd": "sum(est_saving_usd)",
    },
    "dec_fuel_policy": {
        "row_count": "count(*)",
        "shiftable_gallons": "sum(shiftable_gallons)",
        "est_saving_usd": "sum(est_saving_usd)",
    },
}

# COMMAND ----------

rows = []
for mart, metrics in CHECKS.items():
    select = ", ".join(f"cast(round({expr}, 2) AS DECIMAL(38, 4)) AS {name}" for name, expr in metrics.items())
    dbt_vals = spark.sql(f"SELECT {select} FROM {catalog}.dbt_marts.{mart}").first().asDict()
    nat_vals = spark.sql(f"SELECT {select} FROM {catalog}.gold.{mart}").first().asDict()
    for name in metrics:
        d, n = dbt_vals[name], nat_vals[name]
        diff = abs((d or 0) - (n or 0))
        rows.append((run_id, mart, name, d, n, diff, float(diff) <= tolerance))

df = spark.createDataFrame(
    rows, "run_id string, mart string, metric string, dbt_value decimal(38,4), native_value decimal(38,4), abs_diff decimal(38,4), passed boolean"
)
from pyspark.sql import functions as F

(df.withColumn("checked_at", F.current_timestamp())
   .select("run_id", "checked_at", "mart", "metric", "dbt_value", "native_value", "abs_diff", "passed")
   .write.mode("append").saveAsTable(f"{catalog}.ops.parity_results"))

failed = [r for r in rows if not r[6]]
for r in rows:
    print(f"{'PASS' if r[6] else 'FAIL'}  {r[1]:<28} {r[2]:<24} dbt={r[3]}  native={r[4]}")
print(f"\n{len(rows) - len(failed)} of {len(rows)} checks passed")
dbutils.jobs.taskValues.set("failed_checks", len(failed))
