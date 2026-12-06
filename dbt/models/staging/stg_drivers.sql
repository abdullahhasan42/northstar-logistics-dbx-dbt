select
    trim(driver_id)                        as driver_id,
    driver_name,
    license_class,
    home_terminal,
    {{ parse_flexible_date('hire_date') }} as hire_date,
    status                                 as driver_status,
    try_cast(safety_score as double)       as safety_score
from {{ source('bronze', 'drivers') }}
qualify row_number() over (partition by trim(driver_id) order by _ingested_at desc) = 1
