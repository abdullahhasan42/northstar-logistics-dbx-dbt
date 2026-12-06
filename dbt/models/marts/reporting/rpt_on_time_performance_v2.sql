-- Weekly on-time performance by origin state and carrier. See the on_time_v2 doc block.

select
    cast(date_trunc('WEEK', planned_delivery_date) as date)                          as delivery_week,
    origin_state,
    carrier_code,
    carrier_name,
    count(*)                                                                          as delivered_count,
    count_if(not delivery_date_missing)                                               as dated_delivery_count,
    count_if(is_on_time)                                                              as on_time_count,
    count_if(not is_on_time)                                                          as late_count,
    count_if(delivery_date_missing)                                                   as undated_delivery_count,
    cast(round(count_if(is_on_time) / nullif(count_if(not delivery_date_missing), 0), 4) as double) as on_time_rate,
    cast(round(avg(delivery_delay_days), 2) as double)                                as avg_delay_days,
    cast(sum(revenue_usd) as decimal(18, 2))                                          as total_revenue_usd,
    cast(sum(margin_usd) as decimal(18, 2))                                           as total_margin_usd
from {{ ref('fct_shipments') }}
where status = 'Delivered'
group by all
