# Decisions

Why the code looks the way it does, in the order the questions came up.

## The data is generated, and the dirt is injected

Every source file comes from `data/generator/generate.py`. Nothing here was found in a
real system. The generator simulates a year of shipments for a regional carrier and then
writes them the way four different systems would, and the mess is deliberate:

| Feed | Injected problem | Where it is handled |
|---|---|---|
| shipments | Legacy Oracle rows use `M/D/YYYY` dates and `C#####` customer keys | `parse_flexible_date`, `normalize_customer_id` |
| shipments | Partner EDI sends weight as `"12345 lbs"` | `parse_weight_lbs` |
| shipments | About 0.9% of rows are sent twice, 1.5% have no customer, a few have impossible weights or a misspelled status | dedupe in staging, quarantine |
| shipments | Some carrier codes arrive lower-case with a trailing space | `upper(trim())` |
| shipments | About 3% of Delivered rows have no delivery date | `delivery_date_missing`, counted apart in on-time v2 |
| shipments | Later batches re-send shipments with newer `ingested_at`: status moves, proof-of-delivery dates that finally arrive, rebills | merge on `shipment_id` (dbt), AUTO CDC type 1 (native) |
| tracking_events | Partner API events arrive as nested JSON with the flat columns empty | `get_json_object` on `raw_payload` |
| tracking_events | ELD sends local time with an offset, partners send UTC, the driver app sends bare local time | `event_ts_to_utc`, zone taken from the event's state |
| tracking_events | About 3% of events sync one to five days late | microbatch lookback (dbt), streaming table (native) |
| tracking_events | Malformed rows (`not-a-timestamp`, status `???`) | quarantine |
| tracking_events | From the second daily drop the driver app adds an `app_version` column | Auto Loader rescue mode, `_rescued_data` |
| fuel_transactions | Vehicle keys lose their dash (`VEH001`), some dates are `yyyyMMdd`, about 3% have no total | `normalize_vehicle_id`, total rebuilt from gallons times price |

The on-time rate is calibrated to about 86% over dated deliveries, with lateness that
depends on the carrier, the driver, and winter lanes through the mountain states.

## Bronze is all strings

The sources disagree on types, so bronze does not try. Auto Loader runs with
`inferColumnTypes` off, and every repair happens in silver (native) or staging (dbt),
where it can be tested.

## Incremental logic keys on load time

`fct_shipments` filters on `_loaded_at`, the time a row reached bronze, never on a business
date. A correction to a March shipment that lands in November is a November load, so it is
picked up by the next run. A three-day lookback covers loads that commit out of order.

## Microbatch for events, merge for shipments

Tracking events never change once sent; they only arrive late. That fits microbatch by
month with a one-batch lookback. Shipments do change, so they merge on the business key.

## Undated deliveries are not late

On-time v1 divided by every Delivered row, so a missing proof-of-delivery date counted as a
miss. v2 counts those rows separately and leaves them out of the rate. v1 stays available,
with a deprecation date, so consumers can move on their own schedule.

## Why the dashboard never reads a track directly

The dashboard and Genie only read `northstar.serving`. The switch task recreates those views
over `dbt_marts` or `gold` from `ops.serving_config`, and only after the parity notebook finds
no differences. Parity compares row counts and key sums per mart; both tracks have to agree
to the cent.

## Quarantine counts differ between tracks, by design

The dbt quarantine model keeps the latest version of a rejected shipment. The native
quarantine table is fed by a stream and records every rejected version. The marts agree;
the quarantine tables are not part of the parity check.

## Rebuild instead of patching, after a generator bug

The first file-arrival run failed in dbt: unique tests on fuel and event ids found
duplicates. The generator had cut batch_001 at the same clock as the history, so its
first day overlapped. The fix moved every batch one day later and added a check that
refuses to write an event or fuel id twice. The landing volume was then reset and
`northstar_rebuild` was added, so starting over is one job run, not a list of manual
steps. The unique tests did their job here.

## Visible drops start at batch_003

The `DROP ROW` expectation on `shipment_id` never fired on the first two drops, because
the generator never sent a null key. From batch_003 the EDI gateway sends two rows per
file with the key blank. The extra draws come after everything else in the batch, so the
history and batches 1 and 2 are byte-identical to before (checked with md5). The bronze
`not_null` source test now warns instead of failing: null keys are expected, and both
tracks keep them out of the marts.

## Serving carries the data-health views too

The dashboard and Genie may only read `northstar.serving`. Quarantine, late corrections,
parity and freshness are therefore exposed there as views, which the serving switch
rebuilds. Quarantine follows the switch; the other three describe bronze and ops, which
both tracks share.

## Decision marts sit on top of the reporting marts

The reporting marts say what happened. Five `dec_` marts say what to do about it: each row
gets a status (act, watch, on track, and benchmark or too few where they apply), a next
step, an owner and, where it can be priced, a saving. [decision-guide.md](decision-guide.md)
lists the questions they answer and who asks them.

They are built only on effects the generator really contains: partner carriers that run
later than the own fleet, drivers whose reliability varies, mountain lanes that slip in
winter, and diesel that costs more in Washington and Oregon. Margin is left out on purpose.
The generator draws each shipment's cost as a random share of its revenue, so margin by
carrier, lane or customer would only rank noise.

Thresholds and unit costs, such as 150 USD per late load and the 88% on-time target, live
in the `decision_assumptions` seed. None of them come from a source system, so they sit in
one reviewed file. The native track reads the same CSV from the landing volume, and
`serving.decision_assumptions` shows them next to the numbers they drive.

A driver goes into the coaching queue only when the upper end of the 95% Wilson interval
around their on-time rate is still below the fleet rate. A plain cut-off at, say, 80% would
flag drivers with few loads and a bad week, and miss steady drivers who are slightly worse
on many loads.

## Dashboard and Genie are generated from source files

`build_dashboard.py` writes the dashboard JSON and `build_genie_space.py` writes the
Genie space from `genie_space.yml`. A generated file keeps one palette, centred titles
and stable ids across edits, and a diff of the source reads better than a diff of the
exported JSON.
