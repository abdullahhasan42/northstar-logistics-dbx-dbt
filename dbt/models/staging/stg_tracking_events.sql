{{ config(event_time='event_ts') }}

/*
  Tracking milestones, flat and nested, in one shape with UTC timestamps.

  Partner APIs send some events as a nested JSON document in raw_payload with
  every flat column empty. Both shapes are pulled apart here and unioned, then
  event_ts is moved to UTC (see the event_ts_to_utc macro for the three
  timestamp dialects). event_time is declared so the microbatch fact can ask
  for one month at a time.
*/

with source as (
    select
        *,
        coalesce(try_cast(is_nested as boolean), raw_payload is not null) as _nested
    from {{ source('bronze', 'tracking_events') }}
),

flat as (
    select
        event_id,
        shipment_id,
        event_ts         as event_ts_raw,
        event_status,
        location_city,
        location_state,
        exception_reason,
        latitude,
        longitude,
        source           as event_source,
        received_at,
        false            as was_nested,
        _ingested_at,
        _source_file
    from source
    where not _nested
),

nested as (
    select
        get_json_object(raw_payload, '$.event.id')            as event_id,
        get_json_object(raw_payload, '$.shipment.id')         as shipment_id,
        get_json_object(raw_payload, '$.event.ts')            as event_ts_raw,
        get_json_object(raw_payload, '$.event.status')        as event_status,
        get_json_object(raw_payload, '$.location.city')       as location_city,
        get_json_object(raw_payload, '$.location.state')      as location_state,
        get_json_object(raw_payload, '$.exception.reason')    as exception_reason,
        get_json_object(raw_payload, '$.location.geo.lat')    as latitude,
        get_json_object(raw_payload, '$.location.geo.lon')    as longitude,
        get_json_object(raw_payload, '$.source')              as event_source,
        received_at,
        true                                                  as was_nested,
        _ingested_at,
        _source_file
    from source
    where _nested
),

unioned as (
    select * from flat
    union all
    select * from nested
),

typed as (
    select
        nullif(trim(event_id), '')                                  as event_id,
        nullif(trim(shipment_id), '')                               as shipment_id,
        {{ event_ts_to_utc('event_ts_raw', 'location_state') }}     as event_ts,
        event_ts_raw,
        nullif(trim(event_status), '')                              as event_status,
        nullif(trim(location_city), '')                             as location_city,
        nullif(trim(location_state), '')                            as location_state,
        nullif(trim(exception_reason), '')                          as exception_reason,
        try_cast(latitude as double)                                as latitude,
        try_cast(longitude as double)                               as longitude,
        event_source,
        try_cast(received_at as timestamp)                          as received_at,
        was_nested,
        _ingested_at                                                as _loaded_at,
        _source_file
    from unioned
)

select
    *,
    (
        event_id is null
        or shipment_id is null
        or event_ts is null
        or coalesce(event_status, '') not in
            ('Created', 'PickedUp', 'InTransit', 'OutForDelivery', 'Delivered', 'Exception', 'Returned')
    ) as _is_quarantined
from typed
