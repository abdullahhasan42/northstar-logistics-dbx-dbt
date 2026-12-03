-- The generator is calibrated to an on-time rate of about 86% over dated
-- deliveries (the last full-history run printed 0.863). Lateness noise by
-- carrier, driver and winter mountain lanes moves it a point or two between
-- seeds, never six. A result outside 80% to 92% means a join, filter or date
-- parse broke, not that the trucks got slower.

select overall_otr
from (
    select count_if(is_on_time) / count_if(not delivery_date_missing) as overall_otr
    from {{ ref('fct_shipments') }}
    where status = 'Delivered'
)
where overall_otr < 0.80 or overall_otr > 0.92
