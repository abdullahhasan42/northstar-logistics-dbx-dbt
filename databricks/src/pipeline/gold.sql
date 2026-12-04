-- Native track, gold layer. Same table names, grain and column order as dbt_marts,
-- so the serving views can point at either one without the dashboard noticing.
-- Written into northstar.gold with fully qualified names; the pipeline's default
-- schema stays silver.

CREATE OR REFRESH MATERIALIZED VIEW northstar.gold.fct_shipments
COMMENT 'One row per shipment, current version, quarantined rows excluded. Mirrors dbt_marts.fct_shipments.'
-- Shipment detail questions filter on a lane and a pickup window together, so the
-- keys are chosen by hand rather than left to CLUSTER BY AUTO.
CLUSTER BY (lane, planned_pickup_date)
AS
SELECT
  s.shipment_id,
  s.customer_id,
  c.customer_name,
  c.tier AS customer_tier,
  c.region AS customer_region,
  s.origin_facility_id,
  o.city AS origin_city,
  o.state AS origin_state,
  s.dest_facility_id,
  d.city AS dest_city,
  d.state AS dest_state,
  concat(o.state, '-', d.state) AS lane,
  s.driver_id,
  dr.driver_name,
  s.vehicle_id,
  v.vehicle_type,
  s.carrier_code,
  car.carrier_name,
  s.created_date,
  s.planned_pickup_date,
  s.planned_delivery_date,
  s.actual_delivery_date,
  s.status,
  s.delivery_date_missing,
  s.weight_lbs,
  s.planned_miles,
  s.revenue_usd,
  s.cost_usd,
  s.revenue_usd - s.cost_usd AS margin_usd,
  CASE WHEN s.actual_delivery_date IS NULL THEN NULL
       ELSE s.actual_delivery_date <= s.planned_delivery_date END AS is_on_time,
  datediff(s.actual_delivery_date, s.planned_delivery_date) AS delivery_delay_days,
  s.source_system,
  s.source_extracted_at,
  s._loaded_at
FROM northstar.silver.shipments s
LEFT JOIN (SELECT * FROM northstar.silver.customers_history WHERE __END_AT IS NULL) c ON s.customer_id = c.customer_id
LEFT JOIN northstar.silver.facilities o ON s.origin_facility_id = o.facility_id
LEFT JOIN northstar.silver.facilities d ON s.dest_facility_id = d.facility_id
LEFT JOIN northstar.silver.drivers dr ON s.driver_id = dr.driver_id
LEFT JOIN northstar.silver.vehicles v ON s.vehicle_id = v.vehicle_id
LEFT JOIN northstar.silver.carriers car ON s.carrier_code = car.carrier_code
WHERE NOT s._is_quarantined;

CREATE OR REFRESH MATERIALIZED VIEW northstar.gold.fct_tracking_events
COMMENT 'Clean tracking milestones in UTC. Mirrors dbt_marts.fct_tracking_events.'
AS
SELECT
  event_id, shipment_id, event_ts, event_status, location_city, location_state,
  exception_reason, latitude, longitude, event_source, received_at, was_nested, _loaded_at
FROM northstar.silver.tracking_events
WHERE NOT _is_quarantined;

CREATE OR REFRESH MATERIALIZED VIEW northstar.gold.rpt_on_time_performance
COMMENT 'Weekly on-time performance by origin state and carrier; undated deliveries counted apart. Mirrors dbt rpt_on_time_performance v2.'
AS
SELECT
  cast(date_trunc('WEEK', planned_delivery_date) AS DATE) AS delivery_week,
  origin_state,
  carrier_code,
  carrier_name,
  count(*) AS delivered_count,
  count_if(NOT delivery_date_missing) AS dated_delivery_count,
  count_if(is_on_time) AS on_time_count,
  count_if(NOT is_on_time) AS late_count,
  count_if(delivery_date_missing) AS undated_delivery_count,
  cast(round(count_if(is_on_time) / nullif(count_if(NOT delivery_date_missing), 0), 4) AS DOUBLE) AS on_time_rate,
  cast(round(avg(delivery_delay_days), 2) AS DOUBLE) AS avg_delay_days,
  cast(sum(revenue_usd) AS DECIMAL(18, 2)) AS total_revenue_usd,
  cast(sum(margin_usd) AS DECIMAL(18, 2)) AS total_margin_usd
FROM northstar.gold.fct_shipments
WHERE status = 'Delivered'
GROUP BY ALL;

CREATE OR REFRESH MATERIALIZED VIEW northstar.gold.rpt_driver_scorecard
COMMENT 'Delivery performance per driver. Mirrors dbt_marts.rpt_driver_scorecard.'
AS
SELECT
  driver_id,
  driver_name,
  count(*) AS delivered_shipments,
  count_if(NOT delivery_date_missing) AS dated_deliveries,
  count_if(is_on_time) AS on_time_deliveries,
  cast(round(count_if(is_on_time) / nullif(count_if(NOT delivery_date_missing), 0), 4) AS DOUBLE) AS on_time_rate,
  cast(round(avg(delivery_delay_days), 2) AS DOUBLE) AS avg_delay_days,
  cast(sum(revenue_usd) AS DECIMAL(18, 2)) AS revenue_usd,
  min(actual_delivery_date) AS first_delivery_date,
  max(actual_delivery_date) AS last_delivery_date
FROM northstar.gold.fct_shipments
WHERE status = 'Delivered' AND driver_id IS NOT NULL
GROUP BY ALL;

CREATE OR REFRESH MATERIALIZED VIEW northstar.gold.rpt_fuel_cost_per_mile
COMMENT 'Fuel cost per loaded mile by vehicle and month. Mirrors dbt_marts.rpt_fuel_cost_per_mile.'
AS
WITH fuel AS (
  SELECT vehicle_id, cast(date_trunc('MONTH', txn_date) AS DATE) AS fuel_month,
         sum(gallons) AS gallons, sum(total_cost) AS fuel_cost_usd, count_if(total_cost_derived) AS derived_cost_txns
  FROM northstar.silver.fuel_transactions
  WHERE vehicle_id IS NOT NULL AND txn_date IS NOT NULL
  GROUP BY ALL
),
miles AS (
  SELECT vehicle_id, cast(date_trunc('MONTH', planned_pickup_date) AS DATE) AS fuel_month,
         sum(planned_miles) AS loaded_miles, count(*) AS shipments
  FROM northstar.gold.fct_shipments
  WHERE vehicle_id IS NOT NULL AND status <> 'Created'
  GROUP BY ALL
)
SELECT
  coalesce(f.vehicle_id, m.vehicle_id) AS vehicle_id,
  v.vehicle_type,
  coalesce(f.fuel_month, m.fuel_month) AS fuel_month,
  cast(coalesce(m.shipments, 0) AS BIGINT) AS shipments,
  cast(coalesce(m.loaded_miles, 0) AS BIGINT) AS loaded_miles,
  cast(round(coalesce(f.gallons, 0), 1) AS DOUBLE) AS gallons,
  cast(coalesce(f.fuel_cost_usd, 0) AS DECIMAL(18, 2)) AS fuel_cost_usd,
  cast(coalesce(f.derived_cost_txns, 0) AS BIGINT) AS derived_cost_txns,
  cast(round(f.fuel_cost_usd / nullif(m.loaded_miles, 0), 4) AS DOUBLE) AS fuel_cost_per_mile,
  cast(round(m.loaded_miles / nullif(f.gallons, 0), 2) AS DOUBLE) AS loaded_mpg
FROM fuel f
FULL OUTER JOIN miles m ON f.vehicle_id = m.vehicle_id AND f.fuel_month = m.fuel_month
LEFT JOIN northstar.silver.vehicles v ON v.vehicle_id = coalesce(f.vehicle_id, m.vehicle_id);

CREATE OR REFRESH MATERIALIZED VIEW northstar.gold.rpt_lane_delay_percentiles
COMMENT 'Median and 90th percentile delivery delay per state-to-state lane. Mirrors the dbt Python model.'
AS
SELECT
  concat(origin_state, '-', dest_state) AS lane,
  origin_state,
  dest_state,
  count(*) AS delivered_count,
  cast(round(percentile(delivery_delay_days, 0.5), 2) AS DOUBLE) AS p50_delay_days,
  cast(round(percentile(delivery_delay_days, 0.9), 2) AS DOUBLE) AS p90_delay_days,
  cast(round(avg(delivery_delay_days), 2) AS DOUBLE) AS avg_delay_days,
  cast(round(avg(CASE WHEN is_on_time THEN 1.0 ELSE 0.0 END), 4) AS DOUBLE) AS on_time_rate
FROM northstar.gold.fct_shipments
WHERE status = 'Delivered' AND actual_delivery_date IS NOT NULL
GROUP BY ALL;

-- ---------------------------------------------------------------- decision marts
-- Copied from dbt/models/marts/decisions with only the relation names changed.
-- Assumptions come from silver.decision_assumptions, the same CSV the dbt seed loads.

CREATE OR REFRESH MATERIALIZED VIEW northstar.gold.dec_leadership_scorecard
COMMENT 'Monthly on-time against target, late-load cost, revenue and fuel cost per mile. Mirrors dbt_marts.dec_leadership_scorecard.'
AS
with a as (
    select
        max(value) filter (where assumption_key = 'on_time_target')             as on_time_target,
        max(value) filter (where assumption_key = 'watch_band')                 as watch_band,
        max(value) filter (where assumption_key = 'cost_per_late_delivery_usd') as cost_per_late
    from northstar.silver.decision_assumptions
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
    from northstar.gold.fct_shipments
    where status = 'Delivered'
    group by all
),

fuel as (
    select
        fuel_month                                                          as report_month,
        sum(fuel_cost_usd)                                                  as fuel_cost_usd,
        sum(fuel_cost_usd) filter (where loaded_miles > 0 and gallons > 0)  as matched_fuel_cost_usd,
        sum(loaded_miles) filter (where loaded_miles > 0 and gallons > 0)   as matched_loaded_miles
    from northstar.gold.rpt_fuel_cost_per_mile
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
cross join a;

CREATE OR REFRESH MATERIALIZED VIEW northstar.gold.dec_carrier_mix
COMMENT 'Carriers against the network and the asset fleet, with the loads to move. Mirrors dbt_marts.dec_carrier_mix.'
AS
with a as (
    select
        max(value) filter (where assumption_key = 'watch_band')                 as watch_band,
        max(value) filter (where assumption_key = 'cost_per_late_delivery_usd') as cost_per_late,
        max(value) filter (where assumption_key = 'carrier_shift_share')        as shift_share
    from northstar.silver.decision_assumptions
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
    from northstar.gold.fct_shipments f
    left join northstar.silver.carriers c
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
from shifted;

CREATE OR REFRESH MATERIALIZED VIEW northstar.gold.dec_driver_coaching_queue
COMMENT 'Drivers below the fleet on-time rate by more than chance. Mirrors dbt_marts.dec_driver_coaching_queue.'
AS
with a as (
    select
        max(value) filter (where assumption_key = 'watch_band')            as watch_band,
        max(value) filter (where assumption_key = 'min_driver_deliveries') as min_deliveries
    from northstar.silver.decision_assumptions
),

fleet as (
    select cast(round(sum(on_time_deliveries) / sum(dated_deliveries), 4) as double) as fleet_on_time_rate
    from northstar.gold.rpt_driver_scorecard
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
    from northstar.gold.rpt_driver_scorecard s
    left join northstar.silver.drivers d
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
from judged;

CREATE OR REFRESH MATERIALIZED VIEW northstar.gold.dec_winter_lane_buffer
COMMENT 'Winter against the rest of the year per lane, with the transit buffer to quote. Mirrors dbt_marts.dec_winter_lane_buffer.'
AS
with a as (
    select
        max(value) filter (where assumption_key = 'watch_band')                 as watch_band,
        max(value) filter (where assumption_key = 'winter_gap_trigger')         as gap_trigger,
        max(value) filter (where assumption_key = 'min_winter_deliveries')      as min_deliveries,
        max(value) filter (where assumption_key = 'cost_per_late_delivery_usd') as cost_per_late
    from northstar.silver.decision_assumptions
),

deliveries as (
    select
        lane,
        origin_state,
        dest_state,
        month(planned_delivery_date) in (12, 1, 2) as is_winter,
        delivery_delay_days,
        is_on_time
    from northstar.gold.fct_shipments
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
    on v.lane = b.lane;

CREATE OR REFRESH MATERIALIZED VIEW northstar.gold.dec_fuel_policy
COMMENT 'Fuel price by purchase state against the cheapest state. Mirrors dbt_marts.dec_fuel_policy.'
AS
with a as (
    select
        max(value) filter (where assumption_key = 'fuel_premium_trigger_usd') as premium_trigger,
        max(value) filter (where assumption_key = 'fuel_shiftable_share')     as shiftable_share
    from northstar.silver.decision_assumptions
),

states as (
    select
        state,
        count(*)                                                     as fill_ups,
        cast(round(sum(gallons), 1) as double)                       as gallons,
        cast(sum(total_cost) as decimal(18, 2))                      as fuel_cost_usd,
        cast(round(sum(total_cost) / sum(gallons), 3) as double)     as avg_price_per_gallon
    from northstar.silver.fuel_transactions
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
from judged;
