-- How much of the TMS feed is re-sends, and what changed on the way.
-- Run with: dbt compile -s late_corrections_by_source, then paste into the SQL editor,
-- or dbt show --inline with the compiled query.

with versions as (
    select
        shipment_id,
        source_system,
        status,
        actual_delivery_date,
        revenue_usd,
        try_cast(ingested_at as timestamp) as extracted_at,
        lag(status)               over (partition by shipment_id order by try_cast(ingested_at as timestamp)) as prev_status,
        lag(actual_delivery_date) over (partition by shipment_id order by try_cast(ingested_at as timestamp)) as prev_actual,
        lag(revenue_usd)          over (partition by shipment_id order by try_cast(ingested_at as timestamp)) as prev_revenue
    from {{ source('bronze', 'shipments') }}
)

select
    source_system,
    count_if(prev_status is not null)                                                as resent_rows,
    count_if(prev_status <> status)                                                  as status_moves,
    count_if(prev_status = 'Delivered' and prev_actual is null and actual_delivery_date is not null) as pod_backfills,
    count_if(prev_revenue is not null and prev_revenue <> revenue_usd)               as rebills
from versions
group by source_system
order by resent_rows desc
