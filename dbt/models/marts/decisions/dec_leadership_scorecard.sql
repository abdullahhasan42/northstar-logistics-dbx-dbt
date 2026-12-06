-- One row per planned delivery month: on-time against the target, what late loads
-- cost at the assumed rate, revenue, and fuel cost per loaded mile. The first and
-- last month in the data are partial; the dashboard leaves them out of the headline.

with a as (
    select
        max(value) filter (where assumption_key = 'on_time_target')             as on_time_target,
        max(value) filter (where assumption_key = 'watch_band')                 as watch_band,
        max(value) filter (where assumption_key = 'cost_per_late_delivery_usd') as cost_per_late
    from {{ ref('decision_assumptions') }}
),

delivered as (
    select
        cast(date_trunc('MONTH', planned_delivery_date) as date) as report_month,
        count(*)                                                 as delivered_count,
        count_if(not delivery_date_missing)                      as dated_delivery_count,
        count_if(is_on_time)                                     as on_time_count,
        count_if(not is_on_time)                                 as late_count,
        sum(revenue_usd)                                         as revenue_usd,
        sum(margin_usd)                                          as margin_usd
    from {{ ref('fct_shipments') }}
    where status = 'Delivered'
    group by all
),

fuel as (
    select
        fuel_month                                                          as report_month,
        sum(fuel_cost_usd)                                                  as fuel_cost_usd,
        sum(fuel_cost_usd) filter (where loaded_miles > 0 and gallons > 0)  as matched_fuel_cost_usd,
        sum(loaded_miles) filter (where loaded_miles > 0 and gallons > 0)   as matched_loaded_miles
    from {{ ref('rpt_fuel_cost_per_mile') }}
    group by all
),

rated as (
    select
        d.*,
        cast(round(d.on_time_count / nullif(d.dated_delivery_count, 0), 4) as double) as on_time_rate
    from delivered d
)

select
    r.report_month,
    r.delivered_count,
    r.dated_delivery_count,
    r.on_time_count,
    r.late_count,
    r.on_time_rate,
    cast(a.on_time_target as double)                                         as on_time_target,
    case
        when r.on_time_rate >= a.on_time_target                then 'on track'
        when r.on_time_rate >= a.on_time_target - a.watch_band then 'watch'
        else 'act'
    end                                                                      as status,
    cast(round(r.late_count * a.cost_per_late, 2) as decimal(18, 2))         as est_late_cost_usd,
    cast(r.revenue_usd as decimal(18, 2))                                    as revenue_usd,
    cast(r.margin_usd as decimal(18, 2))                                     as margin_usd,
    cast(coalesce(f.fuel_cost_usd, 0) as decimal(18, 2))                     as fuel_cost_usd,
    cast(round(f.matched_fuel_cost_usd / nullif(f.matched_loaded_miles, 0), 4) as double) as fuel_cost_per_mile
from rated r
left join fuel f
    on f.report_month = r.report_month
cross join a
