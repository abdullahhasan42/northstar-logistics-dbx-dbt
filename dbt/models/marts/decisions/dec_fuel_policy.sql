-- One row per state where the fleet buys fuel. The cheapest state sets the benchmark
-- price. Where a state's premium clears the trigger, a fuel-card rule that moves part
-- of those fill-ups across the border is worth writing; the saving uses the assumed
-- share of fill-ups a route can actually move.

with a as (
    select
        max(value) filter (where assumption_key = 'fuel_premium_trigger_usd') as premium_trigger,
        max(value) filter (where assumption_key = 'fuel_shiftable_share')     as shiftable_share
    from {{ ref('decision_assumptions') }}
),

states as (
    select
        state,
        count(*)                                                     as fill_ups,
        cast(round(sum(gallons), 1) as double)                       as gallons,
        cast(sum(total_cost) as decimal(18, 2))                      as fuel_cost_usd,
        cast(round(sum(total_cost) / sum(gallons), 3) as double)     as avg_price_per_gallon
    from {{ ref('stg_fuel_transactions') }}
    where state is not null
      and gallons > 0
    group by state
),

priced as (
    select
        s.*,
        min(s.avg_price_per_gallon) over ()                                      as benchmark_price_per_gallon,
        cast(round(s.avg_price_per_gallon - min(s.avg_price_per_gallon) over (), 3) as double) as premium_per_gallon,
        a.premium_trigger,
        a.shiftable_share
    from states s
    cross join a
),

judged as (
    select
        *,
        case
            when premium_per_gallon = 0                     then 'benchmark'
            when premium_per_gallon >= premium_trigger      then 'act'
            when premium_per_gallon >= premium_trigger / 2  then 'watch'
            else 'on track'
        end as status
    from priced
)

select
    state,
    fill_ups,
    gallons,
    fuel_cost_usd,
    avg_price_per_gallon,
    benchmark_price_per_gallon,
    premium_per_gallon,
    status,
    cast(case when status = 'act' then round(gallons * shiftable_share, 1) else 0 end as double) as shiftable_gallons,
    cast(case when status = 'act' then round(round(gallons * shiftable_share, 1) * premium_per_gallon, 2) else 0 end
         as decimal(18, 2))                                                                     as est_saving_usd,
    case status
        when 'act'       then concat('Fuel-card rule: fill up before entering ', state, ' when the route allows')
        when 'watch'     then 'Watch the price gap'
        when 'benchmark' then 'Cheapest state. Sets the benchmark price'
        else 'No change'
    end                                                                                         as recommended_action,
    'Fleet director'                                                                            as owner_role
from judged
