-- Facilities change a few times a year, so they skip Auto Loader and load with COPY INTO.
-- COPY INTO remembers which files it has loaded: run this ten times and each file still
-- lands once. That is the property worth showing, and the ingest audit checks it.

CREATE TABLE IF NOT EXISTS northstar.bronze.facilities
COMMENT 'Bronze facilities: string-typed rows loaded with COPY INTO, with _source_file and _ingested_at';

COPY INTO northstar.bronze.facilities
FROM (
  SELECT
    facility_id, facility_name, facility_type, city, state, lat, lon, timezone,
    _metadata.file_path AS _source_file,
    current_timestamp() AS _ingested_at
  FROM '/Volumes/northstar/landing/raw_files/facilities/'
)
FILEFORMAT = CSV
FORMAT_OPTIONS ('header' = 'true', 'inferSchema' = 'false', 'escape' = '"')
COPY_OPTIONS ('mergeSchema' = 'true');
