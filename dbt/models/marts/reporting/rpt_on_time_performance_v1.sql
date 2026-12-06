-- Version 1, kept for one quarter so existing consumers can move at their own pace.
-- It divides on-time deliveries by every Delivered row, including the ones with
-- no proof-of-delivery date, which drags the rate down. Version 2 fixes that.

select
    cast(date_trunc('WEEK', planned_delivery_date) as date)              as delivery_week,
    origin_state,
    carrier_code,
    carrier_name,
    count(*)                                                              as shipment_count,
    count_if(is_on_time)                                                  as on_time_count,
    count_if(not is_on_time)                                              as late_count,
    cast(round(count_if(is_on_time) / count(*), 4) as double)             as on_time_rate,
    cast(round(avg(delivery_delay_days), 2) as double)                    as avg_delay_days,
    cast(sum(revenue_usd) as decimal(18, 2))                              as total_revenue_usd,
    cast(sum(margin_usd) as decimal(18, 2))                               as total_margin_usd
from {{ ref('fct_shipments') }}
where status = 'Delivered'
group by all
