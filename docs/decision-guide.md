# Decision guide

The reporting marts tell the Monday review what happened. The five `dec_` marts tell each
person in the room what to do next, and what it is worth. This page lists the questions
they answer, who asks them, and where the answer lives. The Decisions page of the dashboard
shows the same tables, and the Genie space answers them in plain English.

## How a row is judged

Every decision mart gives each row a status, a next step (`recommended_action`) and an
owner (`owner_role`).

| Status | Meaning |
|---|---|
| act | Far enough from the benchmark to change something now |
| watch | Below the benchmark, but inside the watch band or not clearly outside chance |
| on track | At or better than the benchmark |
| benchmark | The row the others are measured against (the own fleet, the cheapest fuel state) |
| too few | Not enough loads to judge |

The limits and unit costs sit in [`dbt/seeds/decision_assumptions.csv`](../dbt/seeds/decision_assumptions.csv):
the 88% on-time target, the two-point watch band, 150 USD per late load, and the share of
volume or fuel that could move. None of them come from the source systems. Change one in a
pull request, run `dbt seed` and `python data/simulate_drops.py --reference`, then run the
main job; both tracks pick up the same file.

## Board and executive team

| Question | Where | How it is answered |
|---|---|---|
| Are we hitting the on-time target? | `dec_leadership_scorecard` | Monthly on-time rate (definition v2) against `on_time_target`. Below the target minus the watch band is act. |
| What do late loads cost us? | `dec_leadership_scorecard` | Late loads times the assumed cost per late load. |
| How much can we save, and where? | `dec_carrier_mix`, `dec_fuel_policy`, `dec_winter_lane_buffer` | The sum of `est_saving_usd` across the three, split by lever on the dashboard. |

## Directors

| Question | Owner | Where | How it is answered |
|---|---|---|---|
| Which partner carriers should lose volume? | VP Operations | `dec_carrier_mix` | A partner more than the watch band below the network on-time rate is act. A quarter of its loads are priced as if the own fleet ran them at the own fleet's rate. |
| Where should trucks buy fuel? | Fleet director | `dec_fuel_policy` | Each purchase state's average price against the cheapest state. A gap of 25 cents a gallon or more is act; 40% of those gallons are assumed movable. |
| Which lanes need a longer transit quote in winter? | Sales and operations directors | `dec_winter_lane_buffer` | December to February on-time against the rest of the year. A drop of five points or more, on at least 50 winter loads, is act. The extra days come from the winter p90 delay. |

## Terminal managers

| Question | Where | How it is answered |
|---|---|---|
| Who needs coaching this month? | `dec_driver_coaching_queue` | A driver with at least 100 dated deliveries whose 95% Wilson upper bound is still below the fleet rate is act. A low rate on a small sample is watch. |

## What the data says

From the production run on 4 December 2026, twelve months of deliveries.

- October 2026, the last full month, ran at 88.5% on time, just over the target. Four of
  the eleven full months were in act: December to February, when mountain lanes slip, and
  April. At 150 USD a load, late loads cost about 300,000 USD across those eleven months.
- The three levers below add up to about 143,000 USD a year. Most of it is fuel: diesel in
  Washington and Oregon averages 46 cents a gallon more than in Montana. One extra quoted
  transit day from December to February on 20 lanes would have kept 262 late winter loads
  inside the promise.
- Timberline Transport (82.5%) and Pinnacle Cargo (82.8%) trail the network rate of 86.4%
  by more than two points. Moving a quarter of their loads (1,144) to Northstar Linehaul,
  which runs at 89.6%, avoids about 80 late loads. Redline and Harborline are within two
  points and stay on watch.
- 13 of 89 drivers are in the coaching queue. Their average safety score is 3.94, against
  4.69 for drivers on track, so the same drivers show up in both measures.

| Lever | Owner | Saving, USD a year |
|---|---|---|
| Fuel-card rule (WA, OR) | Fleet director | 91,483 |
| Winter transit quotes (20 lanes) | Sales and operations directors | 39,300 |
| Carrier volume (TMT, PCK) | VP Operations | 11,970 |

## Limits

- The savings are only as good as the assumptions. 150 USD per late load is a placeholder for
  re-delivery, detention and service credits; replace it with a real figure before quoting
  any saving outside the team.
- Moving loads to Northstar Linehaul assumes the own fleet has trucks and drivers to spare.
  Nothing in the data measures capacity.
- The data holds one winter. A lane with about a hundred winter loads can show a five-point
  drop by chance, which is likely why OR-OR, with no mountain leg, lands in act. Read the
  lane list again after the next winter.
- Margin is not a lever here. The generator draws each shipment's cost as a random share of
  its revenue, so margin differences between carriers, lanes or customers are noise.
