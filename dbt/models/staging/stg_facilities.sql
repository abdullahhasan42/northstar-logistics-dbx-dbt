select
    trim(facility_id)         as facility_id,
    facility_name,
    facility_type,
    city,
    state,
    try_cast(lat as double)   as latitude,
    try_cast(lon as double)   as longitude,
    timezone
from {{ source('bronze', 'facilities') }}
qualify row_number() over (partition by trim(facility_id) order by _ingested_at desc) = 1
