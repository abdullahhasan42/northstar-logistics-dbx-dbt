-- Current state of each customer account. The CRM re-sends an account when it
-- changes, so the newest updated_at wins. History lives in snp_customers.

with source as (
    select * from {{ source('bronze', 'customers') }}
),

typed as (
    select
        {{ normalize_customer_id('customer_id') }}   as customer_id,
        trim(customer_name)                          as customer_name,
        city,
        state,
        region,
        tier,
        try_cast(credit_limit_usd as decimal(12, 2)) as credit_limit_usd,
        try_cast(active_flag as boolean)             as is_active,
        {{ parse_flexible_date('created_at') }}      as created_date,
        try_cast(updated_at as timestamp)            as updated_at,
        _ingested_at                                 as _loaded_at
    from source
)

select *
from typed
qualify row_number() over (partition by customer_id order by updated_at desc, _loaded_at desc) = 1
