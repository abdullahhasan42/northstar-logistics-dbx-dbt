-- One row per lane: winter (December to February) against the rest of the year.
-- Where winter on-time drops by more than the trigger, quote a longer transit time
-- for those months. The buffer is the extra days the winter p90 delay needs over the
-- rest of the year, at least one. late_loads_avoided counts the winter loads that
-- arrived within that buffer, so they would have met the longer promise.

with a as (
    select
        max(value) filter (where assumption_key = 'watch_band')                 as watch_band,
        max(value) filter (where assumption_key = 'winter_gap_trigger')         as gap_trigger,
        max(value) filter (where assumption_key = 'min_winter_deliveries')      as min_deliveries,
        max(value) filter (where assumption_key = 'cost_per_late_delivery_usd') as cost_per_late
    from {{ ref('decision_assumptions') }}
),

deliveries as (
    select
        lane,
        origin_state,
        dest_state,
        month(planned_delivery_date) in (12, 1, 2) as is_winter,
        delivery_delay_days,
        is_on_time
    from {{ ref('fct_shipments') }}
    where status = 'Delivered'
      and actual_delivery_date is not null
),

lanes as (
    select
        lane,
        origin_state,
        dest_state,
        count_if(is_winter)                                                     as winter_deliveries,
        cast(round(count_if(is_winter and is_on_time) / count_if(is_winter), 4) as double) as winter_on_time_rate,
        cast(round(count_if(not is_winter and is_on_time) / count_if(not is_winter), 4) as double) as other_on_time_rate,
        cast(round(percentile(delivery_delay_days, 0.9) filter (where is_winter), 2) as double)     as winter_p90_delay_days,
        cast(round(percentile(delivery_delay_days, 0.9) filter (where not is_winter), 2) as double) as other_p90_delay_days
    from deliveries
    group by all
),

judged as (
    select
        l.*,
        case
            when l.winter_deliveries < a.min_deliveries                          then 'too few'
            when l.other_on_time_rate - l.winter_on_time_rate >= a.gap_trigger   then 'act'
            when l.other_on_time_rate - l.winter_on_time_rate >= a.watch_band    then 'watch'
            else 'on track'
        end as status,
        a.cost_per_late
    from lanes l
    cross join a
),

buffered as (
    select
        *,
        case when status = 'act'
             then greatest(1, cast(ceil(winter_p90_delay_days) - ceil(other_p90_delay_days) as int))
             else 0
        end as buffer_days
    from judged
),

avoided as (
    select
        b.lane,
        count_if(d.is_winter and d.delivery_delay_days between 1 and b.buffer_days) as late_loads_avoided
    from buffered b
    join deliveries d
        on d.lane = b.lane
    group by b.lane
)

select
    b.lane,
    b.origin_state,
    b.dest_state,
    b.winter_deliveries,
    b.winter_on_time_rate,
    b.other_on_time_rate,
    b.winter_p90_delay_days,
    b.other_p90_delay_days,
    b.status,
    b.buffer_days,
    cast(v.late_loads_avoided as bigint)                                    as late_loads_avoided,
    cast(round(v.late_loads_avoided * b.cost_per_late, 2) as decimal(18, 2)) as est_saving_usd,
    case b.status
        when 'act'     then concat('Quote ', b.buffer_days, ' extra transit day', if(b.buffer_days > 1, 's', ''), ' from December to February')
        when 'watch'   then 'Check again after next winter'
        when 'too few' then 'Too few winter deliveries to judge'
        else 'No change'
    end                                                                     as recommended_action,
    'Sales and operations directors'                                        as owner_role
from buffered b
join avoided v
    on v.lane = b.lane
