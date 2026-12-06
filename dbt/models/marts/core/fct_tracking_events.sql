{{
  config(
    materialized='incremental',
    incremental_strategy='microbatch',
    event_time='event_ts',
    batch_size='month',
    begin='2025-11-01',
    lookback=1
  )
}}

/*
  Clean tracking milestones, built one calendar month at a time.

  Microbatch suits this feed: events are immutable once sent, and the only
  lateness is ELD units that sync days after the fact. A lookback of one batch
  rebuilds the previous month as well as the current one, which comfortably
  covers a five-day sync delay. dbt filters stg_tracking_events on its declared
  event_time for each batch, so no is_incremental() block is needed.
*/

select
    event_id,
    shipment_id,
    event_ts,
    event_status,
    location_city,
    location_state,
    exception_reason,
    latitude,
    longitude,
    event_source,
    received_at,
    was_nested,
    _loaded_at
from {{ ref('stg_tracking_events') }}
where not _is_quarantined
