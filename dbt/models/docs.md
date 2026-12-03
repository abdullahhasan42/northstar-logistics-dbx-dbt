{% docs bronze_layer %}
Raw extracts as they landed. Every column is a string, because the sources do
not agree on types and bronze is the wrong place to argue with them. Auto
Loader adds `_source_file` (the file in the landing volume) and `_ingested_at`
(when the row reached the lakehouse). Columns a feed starts sending without
notice end up in `_rescued_data` instead of breaking the load.
{% enddocs %}

{% docs col_ingested_at %}
When the row reached the lakehouse (Auto Loader or COPY INTO time, UTC). Source
freshness and the incremental lookback both key on this, never on the source
system's own clock.
{% enddocs %}

{% docs col_event_ts_raw %}
The milestone time as the device sent it. ELD units send local time with a UTC
offset, partner APIs send UTC with a trailing Z, and the driver app sends bare
local time with no zone at all.
{% enddocs %}

{% docs col_event_ts %}
Milestone time in UTC. Bare local times are placed in the zone of the state the
event happened in (WA and OR Pacific, ID on Boise time, MT, UT and CO Mountain),
with daylight saving applied.
{% enddocs %}

{% docs col_is_on_time %}
True when the shipment was delivered on or before its planned delivery date.
Null when it has not been delivered, or when it is marked Delivered but the
proof-of-delivery date never arrived. Those undated deliveries are counted
separately rather than guessed.
{% enddocs %}

{% docs col_delivery_date_missing %}
The TMS says Delivered but `actual_delivery_date` is empty. About three percent
of deliveries look like this until a later extract fills the date in.
{% enddocs %}

{% docs col_quarantine %}
True when the latest version of the row fails a structural rule: missing key,
unparseable created date, weight missing or outside 1 to 50,000 lbs, or a status
the TMS does not define. Flagged rows stay in staging and the quarantine model
and are kept out of the marts.
{% enddocs %}

{% docs on_time_v2 %}
Weekly on-time performance by origin state and carrier, delivered shipments
only. Version 2 stops counting undated deliveries as late: they are reported in
`undated_delivery_count` and left out of `on_time_rate`. Version 1 kept them in
the denominator, which understated on-time performance by two to three points.
{% enddocs %}
