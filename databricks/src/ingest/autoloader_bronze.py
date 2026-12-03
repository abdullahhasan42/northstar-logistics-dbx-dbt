# Databricks notebook source
# MAGIC %md
# MAGIC # Bronze ingestion with Auto Loader
# MAGIC
# MAGIC Each feed drops CSV files into its own folder in `/Volumes/northstar/landing/raw_files/`.
# MAGIC This notebook picks up whatever arrived since the last run (`availableNow`), keeps every
# MAGIC column as a string, and appends to `northstar.bronze.<feed>` with two lineage columns:
# MAGIC `_source_file` and `_ingested_at`.
# MAGIC
# MAGIC Schema and checkpoint state live next to the data, under `raw_files/_autoloader/<feed>/`,
# MAGIC so a reset of the landing volume resets ingestion with it. Columns a feed adds without
# MAGIC warning (the driver app started sending `app_version` in its second daily drop) go to
# MAGIC `_rescued_data` instead of failing the stream.
# MAGIC
# MAGIC Facilities are not here: they load with `COPY INTO` (`copy_into_facilities.sql`).

# COMMAND ----------

dbutils.widgets.text("catalog", "northstar")
dbutils.widgets.text("entities", "shipments,tracking_events,customers,drivers,vehicles,fuel_transactions")
dbutils.widgets.dropdown("full_refresh", "false", ["false", "true"])

catalog = dbutils.widgets.get("catalog")
entities = [e.strip() for e in dbutils.widgets.get("entities").split(",") if e.strip()]
full_refresh = dbutils.widgets.get("full_refresh") == "true"
landing = f"/Volumes/{catalog}/landing/raw_files"
state_root = f"{landing}/_autoloader"

# COMMAND ----------

from pyspark.sql import functions as F


def ingest(entity: str) -> dict:
    target = f"{catalog}.bronze.{entity}"
    state = f"{state_root}/{entity}"
    if full_refresh:
        spark.sql(f"DROP TABLE IF EXISTS {target}")
        dbutils.fs.rm(state, recurse=True)

    stream = (
        spark.readStream.format("cloudFiles")
        .option("cloudFiles.format", "csv")
        .option("cloudFiles.schemaLocation", f"{state}/schema")
        .option("cloudFiles.inferColumnTypes", "false")      # every column stays a string
        .option("cloudFiles.schemaEvolutionMode", "rescue")  # new columns go to _rescued_data
        .option("rescuedDataColumn", "_rescued_data")
        .option("header", "true")
        .option("escape", '"')                                # nested JSON is quoted with doubled quotes
        .option("mode", "PERMISSIVE")
        .load(f"{landing}/{entity}/")
        .withColumn("_source_file", F.col("_metadata.file_path"))
        .withColumn("_ingested_at", F.current_timestamp())
    )
    query = (
        stream.writeStream
        .option("checkpointLocation", f"{state}/checkpoint")
        .option("mergeSchema", "true")
        .trigger(availableNow=True)
        .toTable(target)
    )
    query.awaitTermination()
    rows = sum((p.get("numInputRows") or 0) for p in query.recentProgress)
    return {"entity": entity, "new_rows": rows, "total_rows": spark.table(target).count()}


if full_refresh:
    # COPY INTO keeps its load history inside the target table, so a rebuild drops
    # facilities too; copy_into_facilities.sql recreates it and reloads every file.
    spark.sql(f"DROP TABLE IF EXISTS {catalog}.bronze.facilities")

results = [ingest(e) for e in entities]
for r in results:
    print(f"{r['entity']:<20} +{r['new_rows']:>7,}   total {r['total_rows']:>8,}")

# COMMAND ----------

for e in entities:
    spark.sql(f"COMMENT ON TABLE {catalog}.bronze.{e} IS 'Bronze {e}: string-typed rows as landed by Auto Loader, with _source_file and _ingested_at'")

dbutils.jobs.taskValues.set("new_rows", sum(r["new_rows"] for r in results))
