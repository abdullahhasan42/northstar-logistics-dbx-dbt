-- One row per driver with deliveries. A driver goes in the coaching queue only when
-- the gap to the fleet is larger than chance: the top of the 95% Wilson interval
-- around their on-time rate still sits below the fleet rate. A low rate on few
-- loads is watched, not acted on.

with a as (
    select
        max(value) filter (where assumption_key = 'watch_band')            as watch_band,
        max(value) filter (where assumption_key = 'min_driver_deliveries') as min_deliveries
    from {{ ref('decision_assumptions') }}
),

fleet as (
    select cast(round(sum(on_time_deliveries) / sum(dated_deliveries), 4) as double) as fleet_on_time_rate
    from {{ ref('rpt_driver_scorecard') }}
),

drivers as (
    select
        s.driver_id,
        s.driver_name,
        d.home_terminal,
        d.safety_score,
        cast(floor(months_between(s.last_delivery_date, d.hire_date) / 12) as int) as tenure_years,
        s.dated_deliveries,
        s.on_time_deliveries,
        s.dated_deliveries - s.on_time_deliveries                                 as late_deliveries,
        s.on_time_rate,
        s.on_time_deliveries / s.dated_deliveries                                 as p,
        s.dated_deliveries                                                        as n
    from {{ ref('rpt_driver_scorecard') }} s
    left join {{ ref('stg_drivers') }} d
        on d.driver_id = s.driver_id
    where s.dated_deliveries > 0
),

scored as (
    select
        drivers.*,
        -- Wilson score interval, upper bound, z = 1.96
        cast(round((p + 1.9208 / n + 1.96 * sqrt(p * (1 - p) / n + 0.9604 / (n * n))) / (1 + 3.8416 / n), 4) as double)
                                                                                 as on_time_upper_95,
        fleet.fleet_on_time_rate,
        a.watch_band,
        a.min_deliveries
    from drivers
    cross join fleet
    cross join a
),

judged as (
    select
        *,
        case
            when n < min_deliveries                        then 'too few'
            when on_time_upper_95 < fleet_on_time_rate     then 'act'
            when on_time_rate < fleet_on_time_rate - watch_band then 'watch'
            else 'on track'
        end as status
    from scored
)

select
    driver_id,
    driver_name,
    home_terminal,
    safety_score,
    tenure_years,
    dated_deliveries,
    on_time_deliveries,
    late_deliveries,
    on_time_rate,
    on_time_upper_95,
    fleet_on_time_rate,
    status,
    case status
        when 'act'     then 'Coach: ride-along and route review with the terminal manager'
        when 'watch'   then 'Check again next month'
        when 'too few' then 'Too few deliveries to judge'
        else 'No action'
    end                 as recommended_action,
    'Terminal manager'  as owner_role
from judged
