select
    trim(vehicle_id)                                   as vehicle_id,
    vin,
    vehicle_type,
    try_cast(capacity_lbs as int)                      as capacity_lbs,
    try_cast(year as int)                              as model_year,
    status                                             as vehicle_status,
    {{ parse_flexible_date('last_maintenance_date') }} as last_maintenance_date
from {{ source('bronze', 'vehicles') }}
qualify row_number() over (partition by trim(vehicle_id) order by _ingested_at desc) = 1
