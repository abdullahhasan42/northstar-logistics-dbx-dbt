-- One row per carrier: its on-time rate against the network and the asset fleet,
-- and, for a partner that trails the network by more than the watch band, what
-- moving a share of its loads to Northstar Linehaul would save in late loads.

with a as (
    select
        max(value) filter (where assumption_key = 'watch_band')                 as watch_band,
        max(value) filter (where assumption_key = 'cost_per_late_delivery_usd') as cost_per_late,
        max(value) filter (where assumption_key = 'carrier_shift_share')        as shift_share
    from {{ ref('decision_assumptions') }}
),

carriers as (
    select
        f.carrier_code,
        f.carrier_name,
        c.carrier_type,
        count(*)                            as delivered_count,
        count_if(not f.delivery_date_missing) as dated_delivery_count,
        count_if(f.is_on_time)              as on_time_count,
        count_if(not f.is_on_time)          as late_count
    from {{ ref('fct_shipments') }} f
    left join {{ ref('carriers') }} c
        on c.carrier_code = f.carrier_code
    where f.status = 'Delivered'
    group by all
),

benchmarks as (
    select
        cast(round(sum(on_time_count) / sum(dated_delivery_count), 4) as double) as network_on_time_rate,
        cast(round(sum(on_time_count) filter (where carrier_type = 'asset')
                   / sum(dated_delivery_count) filter (where carrier_type = 'asset'), 4) as double) as asset_on_time_rate
    from carriers
),

rated as (
    select
        c.*,
        cast(round(c.on_time_count / nullif(c.dated_delivery_count, 0), 4) as double) as on_time_rate,
        b.network_on_time_rate,
        b.asset_on_time_rate,
        case
            when c.carrier_type = 'asset'                                      then 'benchmark'
            when c.on_time_count / c.dated_delivery_count < b.network_on_time_rate - a.watch_band then 'act'
            when c.on_time_count / c.dated_delivery_count < b.network_on_time_rate               then 'watch'
            else 'on track'
        end                                                                    as status,
        a.shift_share,
        a.cost_per_late
    from carriers c
    cross join benchmarks b
    cross join a
),

shifted as (
    select
        *,
        cast(case when status = 'act' then round(delivered_count * shift_share) else 0 end as bigint) as shift_loads
    from rated
)

select
    carrier_code,
    carrier_name,
    carrier_type,
    delivered_count,
    dated_delivery_count,
    on_time_count,
    late_count,
    on_time_rate,
    network_on_time_rate,
    asset_on_time_rate,
    status,
    shift_loads,
    cast(round(shift_loads * (asset_on_time_rate - on_time_rate), 1) as double)                 as late_loads_avoided,
    cast(round(round(shift_loads * (asset_on_time_rate - on_time_rate), 1) * cost_per_late, 2) as decimal(18, 2)) as est_saving_usd,
    case status
        when 'act'       then concat('Move ', shift_loads, ' loads to Northstar Linehaul or re-tender with an on-time clause')
        when 'watch'     then 'Keep the volume and raise on-time at the next quarterly review'
        when 'benchmark' then 'Own fleet. Partners are measured against it'
        else 'No change'
    end                                                                                          as recommended_action,
    'VP Operations'                                                                              as owner_role
from shifted
