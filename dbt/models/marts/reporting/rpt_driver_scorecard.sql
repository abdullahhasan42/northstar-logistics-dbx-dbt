-- One row per driver with at least one delivery. Undated deliveries count as
-- deliveries but stay out of the on-time rate, same rule as on-time v2.

select
    driver_id,
    driver_name,
    count(*)                                                                          as delivered_shipments,
    count_if(not delivery_date_missing)                                               as dated_deliveries,
    count_if(is_on_time)                                                              as on_time_deliveries,
    cast(round(count_if(is_on_time) / nullif(count_if(not delivery_date_missing), 0), 4) as double) as on_time_rate,
    cast(round(avg(delivery_delay_days), 2) as double)                                as avg_delay_days,
    cast(sum(revenue_usd) as decimal(18, 2))                                          as revenue_usd,
    min(actual_delivery_date)                                                         as first_delivery_date,
    max(actual_delivery_date)                                                         as last_delivery_date
from {{ ref('fct_shipments') }}
where status = 'Delivered'
  and driver_id is not null
group by all
