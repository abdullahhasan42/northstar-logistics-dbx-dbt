# Data notes

What the raw files look like, what each problem does to the numbers, and what stays uncertain after the repairs. Every problem here is injected by `data/generator/generate.py`. The counts come from the prod deployment with the history and three daily drops loaded.

## Shipments

The TMS, the legacy Oracle export and the partner EDI gateway all write into one shipments feed. Bronze holds 17,627 rows for 17,163 distinct shipment ids.

| What arrives | Rows | What happens to it |
|---|---:|---|
| Legacy Oracle rows with `M/D/YYYY` dates and `C#####` customer keys | 2,994 | `parse_flexible_date` reads the date by its source system, `normalize_customer_id` maps the key |
| EDI weights written as text, such as `"12345 lbs"` | 1,748 | `parse_weight_lbs` keeps the number |
| The same row twice in the history file | 152 | dropped by the staging dedupe (dbt) and by AUTO CDC on the key (native) |
| Status moves in the daily drops | 248 | merge on `shipment_id` (dbt), AUTO CDC type 1 (native) |
| Late corrections: proof-of-delivery dates that finally arrive, rebills | 62 | the same merge; the Data health page counts them per drop |
| Delivered with no delivery date | 471 | kept, counted in `undated_delivery_count`, left out of the on-time rate |
| No customer | 253 | kept, with a null `customer_id` |
| Impossible or unreadable weight, misspelled status | 13 | quarantine |
| Blank `shipment_id`, two per file from batch_003 | 2 | dropped by the `DROP ROW` expectation (native) and the not-null filter (dbt) |

About 3% of carrier codes arrive lower-case with a trailing space; `upper(trim())` fixes them before any join.

## Tracking events

92,625 events landed from three senders, and each one writes time differently. The ELD units send local time with an offset, partners send UTC, and the driver app sends bare local time. `event_ts_to_utc` turns all three into UTC and takes the zone of a bare timestamp from the state the event happened in.

- 7,513 partner events arrive as nested JSON in `raw_payload` with the flat columns empty. `get_json_object` reads them.
- About 3% of events sync one to five days late. The monthly microbatch model reprocesses the previous month on every run, and the native streaming table simply takes them when they land.
- From the second daily drop the driver app adds an `app_version` column. Auto Loader runs in rescue mode, so 514 rows carry it in `_rescued_data` and the load keeps going.
- 14 malformed events (`not-a-timestamp`, status `???`, no shipment id) go to quarantine under the first rule they break, missing shipment_id.

## Fuel transactions

13,600 fuel card rows. Vehicle keys lose their dash (`VEH001`), some dates come as `yyyyMMdd`, and 389 rows have no total. `normalize_vehicle_id` restores the key and the missing totals are rebuilt as gallons times price per gallon, flagged in `total_cost_derived`.

## What is still uncertain

- A rebuilt fuel total is only as good as the price on the row. A wrong price passes through without a warning.
- A bare driver-app timestamp gets the time zone of the event's state. A stop near a zone line, in Idaho or Oregon, can land an hour off. Delays are whole days, so the on-time rate does not move, but an hourly service level would.
- The 253 shipments without a customer still count in on-time and revenue. If they cluster on one account, any per-customer view undercounts that account.
- Legacy dates are read as month first because that system always wrote them that way. If the export ever changed convention, a date with a day of 12 or less would parse to the wrong month without failing.
- The dbt quarantine keeps the latest version of a rejected shipment and the native table records every version, so the two quarantine counts differ. The two blank-key rows in batch_003 show as one dbt quarantine entry for that reason. The marts are unaffected, and parity does not compare the quarantine tables.
