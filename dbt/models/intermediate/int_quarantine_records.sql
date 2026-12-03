{{ config(materialized='table', group='data_platform', access='protected') }}

-- Every row the marts refuse, with the first rule it broke. Kept as a table so
-- someone can fix the source and replay, instead of the row quietly vanishing.

select
    'shipments'                                   as entity,
    shipment_id                                   as record_id,
    case
        when shipment_id is null then 'missing shipment_id'
        when created_date is null then 'unparseable created_date'
        when weight_lbs is null then 'unparseable weight'
        when weight_lbs <= 0 or weight_lbs > {{ var('max_weight_lbs') }} then 'weight out of range'
        else 'unknown status'
    end                                           as reason,
    _source_file,
    _loaded_at
from {{ ref('stg_shipments') }}
where _is_quarantined

union all

select
    'tracking_events',
    event_id,
    case
        when event_id is null then 'missing event_id'
        when shipment_id is null then 'missing shipment_id'
        when event_ts is null then 'unparseable event_ts'
        else 'unknown status'
    end,
    _source_file,
    _loaded_at
from {{ ref('stg_tracking_events') }}
where _is_quarantined
