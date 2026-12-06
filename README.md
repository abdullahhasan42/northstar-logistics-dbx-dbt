<!-- header: assets/brand -->
<p align="center"><img src="assets/brand/banner-dark.svg" alt="Northstar Logistics" width="900"></p>
<p align="center"><img src="assets/brand/tech.svg" alt="Databricks, Apache Spark, Delta Lake, dbt Core, Python, GitHub Actions" height="24"></p>
<p align="center"><img src="assets/brand/badge-dbt.svg" alt="dbt-core 1.12" height="20"> <img src="assets/brand/badge-license.svg" alt="License: MIT" height="20"> <a href="https://github.com/abdullahhasan42/northstar-logistics-dbx-dbt/actions/workflows/ci.yml"><img src="https://github.com/abdullahhasan42/northstar-logistics-dbx-dbt/actions/workflows/ci.yml/badge.svg" alt="CI" height="20"></a></p>

<p align="center"><img src="assets/showcase.gif" alt="Northstar dashboard pages with the side pane, then Genie working through an open question" width="900"></p>
<p align="center">Weekly on-time delivery for a freight carrier, built twice on Databricks Free Edition: in dbt Core and as a Lakeflow pipeline.</p>

Every Monday the ops lead at Northstar, a made-up regional carrier in the Northwest and Mountain West, asks the same thing: what share of last week's deliveries arrived on time, and which lanes, carriers and drivers dragged it down. The answer has to come out of four feeds that never agree on a date format: a TMS, a legacy Oracle export, a driver app and partner EDI.

<p align="center"><img src="docs/architecture.png" alt="Northstar architecture: four feeds land in a volume and bronze, a dbt Core track and a Lakeflow pipeline build the same marts, a parity gate guards the serving switch that the dashboard and Genie read; below, every table by layer, the main job task by task, the jobs and the ops tables" width="900"></p>
<p align="center"><sub>The top band is the flow. Underneath are the real tables in each layer, the main job task by task, the jobs and their triggers, and the ops tables. The steps to deploy and run it are in <a href="#run-it-yourself">Run it</a>.</sub></p>

## <img src="assets/brand/icons/flow.svg" width="25" height="18" alt="">How it fits together

Daily files land in a Unity Catalog volume. Auto Loader picks them up into bronze, with rescue mode catching columns the partner adds without warning, and COPY INTO loads the facility list. From bronze, two builds run side by side. dbt Core writes eleven marts to `dbt_marts`, six for reporting and five for decisions, and a Lakeflow pipeline writes the same eleven, with the same grain and columns, to `gold`.

A parity notebook then compares row counts and key sums for every mart. If anything is off, a condition task stops the run. If all 39 checks pass, the serving switch rebuilds the views in `northstar.serving` over whichever track `ops.serving_config` names. The AI/BI dashboard and the Genie space read only those views, so the track underneath can change without either of them noticing.

Two jobs drive it. `northstar_main` fires when a new shipments file lands; it ingests, builds both tracks, checks parity, switches serving and refreshes the dashboard. `northstar_nightly` runs the same build and then the Delta upkeep: OPTIMIZE on the two biggest dbt facts, their history copied into `ops.table_history`, a time-travel row-count check, and a RESTORE drill on a deep clone.

## <img src="assets/brand/icons/numbers.svg" width="25" height="18" alt="">From numbers to decisions

The first dashboard page is for the people who have to act on the numbers. Each band answers one question for one owner. The board sees on-time against an 88% target and what the proposed changes are worth. Directors get three calls: which partner carriers should lose volume, where trucks should buy fuel, and which lanes need a longer transit quote in winter. Terminal managers get a coaching queue of drivers whose gap to the fleet is too large to be chance. Every row has a status, a next step and an owner, and the targets and unit costs behind the savings sit in one seed, `decision_assumptions`, shown at the foot of the page. On the latest run the calls added up to about 143,000 USD a year, most of it from a fuel-card rule for Washington and Oregon. [docs/decision-guide.md](docs/decision-guide.md) lists every question, how it is judged, and what the data can and cannot support.

## <img src="assets/brand/icons/run.svg" width="25" height="18" alt="">Run it yourself

You need a Databricks workspace (Free Edition is enough), the Databricks CLI, Python 3.12 and a SQL warehouse. Everything is deployed as an Asset Bundle, and the dbt project runs on its own from your machine as well.

Create the catalog once, from the SQL editor:

```sql
CREATE CATALOG IF NOT EXISTS northstar;
```

Then set your credentials and deploy:

```bash
git clone https://github.com/abdullahhasan42/northstar-logistics-dbx-dbt.git && cd northstar-logistics-dbx-dbt
export DATABRICKS_HOST=<workspace url> DATABRICKS_TOKEN=<token> DATABRICKS_HTTP_PATH=<warehouse http path>

cd databricks
databricks bundle validate -t dev
databricks bundle deploy -t dev        # your sandbox; -t prod for the shared deployment
cd ..

python data/simulate_drops.py --history
databricks bundle run northstar_main -t dev
```

`dev` prefixes every job, pipeline and dashboard with your user name and keeps schedules paused. `prod` deploys the same resources under their plain names. To feed it a new day, run `python data/simulate_drops.py --next` and run the main job again, or unpause its file-arrival trigger and let the drop start it.

dbt on its own works against the same bronze tables:

```bash
pip install "dbt-core==1.12.7" "dbt-databricks==1.13.1"
mkdir -p ~/.dbt && cp dbt/profiles.yml.example ~/.dbt/profiles.yml
cd dbt && dbt deps && dbt build --target dev
```

To point the dashboard and Genie at the other track, run `northstar_serving_switch` with `model_source` set to `native` or `dbt`. `databricks bundle destroy -t dev` removes everything the bundle created. [docs/runbook.md](docs/runbook.md) covers repairs, `dbt retry`, `dbt clone` and starting over.

## <img src="assets/brand/icons/notes.svg" width="25" height="18" alt="">How the models are built

Shipments change after they are sent, so `fct_shipments` is an incremental merge on `shipment_id` that filters on load time with a three-day lookback. A correction to a March shipment that lands in November is a November load, and the next run picks it up. Tracking events never change once sent; they only arrive late. `fct_tracking_events` is therefore a microbatch model by month that reprocesses one month back on every run. Customer accounts keep their history in a YAML snapshot on the dbt side and in AUTO CDC type 2 on the Lakeflow side. Lane percentiles are a Python model.

The on-time mart has two versions. Everyone reads v2; v1 keeps the old definition and carries a deprecation date of 31 March 2027. Every SQL reporting and decision mart has an enforced contract, sit in an access-controlled group and get their table grants from dbt on every run. Unit tests feed the shipment and event staging models one row per kind of dirt, a custom `matches_pattern` test checks key formats, and on a pull request CI builds only the changed models and defers the rest to the last main-branch build.

| Mart | One row per |
|---|---|
| `fct_shipments` | shipment, latest version |
| `fct_tracking_events` | tracking event |
| `rpt_on_time_performance` (v1, v2) | delivery week, origin state and carrier |
| `rpt_driver_scorecard` | driver |
| `rpt_fuel_cost_per_mile` | vehicle and month |
| `rpt_lane_delay_percentiles` | state-to-state lane |
| `dec_leadership_scorecard` | month |
| `dec_carrier_mix` | carrier |
| `dec_driver_coaching_queue` | driver |
| `dec_winter_lane_buffer` | lane |
| `dec_fuel_policy` | fuel purchase state |

The raw files and every problem in them, with counts and what is still uncertain after the repairs, are in [docs/data-notes.md](docs/data-notes.md).

## <img src="assets/brand/icons/numbers.svg" width="25" height="18" alt="">Numbers from the runs

From the production deployment on Databricks Free Edition, with the history and three daily drops loaded. The job figures come from its last run, which came before the five decision marts.

| | |
|---|---|
| Shipment rows landed in bronze | 17,627 |
| Shipments in the fact table, after dedupe and quarantine | 17,150 |
| Tracking events landed | 92,625 |
| On-time rate, definition v2 | 86.3% |
| On-time rate, old v1 definition, same data | 83.8% |
| Late corrections in the three daily drops | 62 |
| Rows held in quarantine | 28 |
| Parity checks | 22 of 22 on all seven job runs, 39 of 39 once the decision marts were added |
| dbt build in the job | 73 passed, 1 warning (the expected null keys), 0 errors |
| One main job run | about 6 minutes |
| RESTORE drill | 16,262 rows deleted from the clone, all 17,150 restored |

The two on-time figures differ because v1 divided by every delivery, so a delivery with no proof-of-delivery date counted as late. v2 reports those 471 deliveries on their own and leaves them out of the rate. v1 is still published until 31 March 2027 so anyone reading it has time to move.

The five decision marts came later and added 17 parity checks. They have run once, by hand, and all 39 checks passed.

## <img src="assets/brand/icons/images.svg" width="25" height="18" alt="">Screenshots

Captured from the prod deployment: the dashboard pages, Genie, the job run and pipeline graph. The Genie frames show agent mode working through one open question about the last twelve weeks of deliveries. The [full tour](assets/tour.gif) also walks through the job run and the pipeline graph, and ends on the architecture.

<details>
<summary>Dashboard pages, Genie, the job run and the pipeline</summary>

<p align="center"><img src="docs/img/dashboard-1.png" alt="Decisions page: on-time against the 88% target, savings by lever, and the partner carrier calls" width="800"><br><sub>Decisions</sub></p>
<p align="center"><img src="docs/img/dashboard-2.png" alt="Weekly on-time page" width="800"><br><sub>Weekly on-time</sub></p>
<p align="center"><img src="docs/img/dashboard-3.png" alt="Lanes and drivers page" width="800"><br><sub>Lanes and drivers</sub></p>
<p align="center"><img src="docs/img/dashboard-4.png" alt="Fuel cost per mile page" width="800"><br><sub>Fuel cost per mile</sub></p>
<p align="center"><img src="docs/img/dashboard-5.png" alt="Data health page" width="800"><br><sub>Data health</sub></p>
<p align="center"><img src="docs/img/genie.png" alt="Genie in agent mode on an open question: twelve weeks of on-time delivery, the carriers and lanes behind the misses, and how much of the gap is missing proof of delivery" width="800"><br><sub>Genie in agent mode on one open question, with the charts it drew</sub></p>
<p align="center"><img src="docs/img/job-run.png" alt="The main job run, task by task" width="800"><br><sub>The main job run, task by task</sub></p>
<p align="center"><img src="docs/img/pipeline.png" alt="The Lakeflow pipeline graph and its tables" width="800"><br><sub>The Lakeflow pipeline graph and its tables</sub></p>

</details>

## <img src="assets/brand/icons/decision.svg" width="25" height="18" alt="">Dead ends and tradeoffs

The first file-arrival run failed in dbt: the unique tests on fuel and event ids found duplicates, because the generator had cut the first daily drop at the same clock as the history. The batches moved one day later, the generator now refuses to write an id twice, and `northstar_rebuild` was added so that starting over is one job run. The serving switch began as a SQL scripting block, which a SQL file task cannot run, so it uses session variables and `EXECUTE IMMEDIATE` instead. Lane percentiles were meant to rank lanes, but delays come in whole days and the 90th percentile is one day everywhere, so the lane page ranks by late share.

Building everything twice doubles the code and the compute. In return, every mart is checked against an independent build before anyone sees it, and the dashboard can move between tracks without a change. Margin is left out of the decisions on purpose: the generator draws cost as a random share of revenue, so a margin ranking would only rank noise. [docs/decisions.md](docs/decisions.md) has the longer story behind each choice.

## <img src="assets/brand/icons/limits.svg" width="25" height="18" alt="">Limits

The data is synthetic, and every problem in it was put there by the generator. Fuel cost per mile counts loaded miles only, because the TMS has no deadhead. Delays come in whole days, so the 90th percentile delay is one day on every lane and the lane page leans on the late share instead. On GitHub, CI only parses the project offline; the warehouse build with slim CI runs by hand against your own workspace and has not run there. [docs/limits.md](docs/limits.md) has the rest, including what Free Edition does not allow.

## <img src="assets/brand/icons/credits.svg" width="25" height="18" alt="">Credits

Built by SentientShawarma. The original project skeleton came with an MIT licence, which this repository keeps; see [LICENSE](LICENSE).
