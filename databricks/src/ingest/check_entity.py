# Databricks notebook source
# MAGIC %md
# MAGIC # Exactly-once check for one feed
# MAGIC
# MAGIC Runs once per feed inside a for-each task. Counts the CSV records sitting in the landing
# MAGIC folder and the rows in bronze; they must match, because every file should be read exactly
# MAGIC once. A gap means a file was skipped, a duplicate means a checkpoint was lost.

# COMMAND ----------

dbutils.widgets.text("catalog", "northstar")
dbutils.widgets.text("entity", "shipments")
dbutils.widgets.text("run_id", "manual")
catalog, entity, run_id = (dbutils.widgets.get(k) for k in ("catalog", "entity", "run_id"))

landed = (
    spark.read.option("header", "true").option("escape", '"')
    .csv(f"/Volumes/{catalog}/landing/raw_files/{entity}/")
    .count()
)
stats = spark.sql(f"""
    SELECT count(*) AS bronze_rows,
           count(DISTINCT _source_file) AS files,
           {"count_if(_rescued_data IS NOT NULL)" if entity != "facilities" else "0"} AS rescued_rows
    FROM {catalog}.bronze.{entity}
""").first()
passed = landed == stats.bronze_rows

spark.sql(f"""
    INSERT INTO {catalog}.ops.ingest_audit
    VALUES ('{run_id}', current_timestamp(), '{entity}', {landed}, {stats.bronze_rows}, {stats.files}, {stats.rescued_rows}, {passed})
""")
print(f"{entity}: landed {landed:,}, bronze {stats.bronze_rows:,}, files {stats.files}, rescued {stats.rescued_rows}, passed={passed}")
if not passed:
    raise AssertionError(f"{entity}: {landed} landed records but {stats.bronze_rows} bronze rows")
