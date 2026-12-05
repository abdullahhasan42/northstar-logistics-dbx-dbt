<p align="center"><img src="assets/icon.png" alt="Northstar icon: a compass star over a delivery route" width="96"></p>
<h1 align="center">Northstar Logistics</h1>
<p align="center"><img src="assets/showcase.gif" alt="Northstar dashboard pages with the side pane, then Genie working through an open question" width="900"></p>
<p align="center">Weekly on-time delivery for a freight carrier, built twice on Databricks Free Edition: in dbt Core and as a Lakeflow pipeline.</p>

Every Monday the ops lead at Northstar, a made-up regional carrier in the Northwest and Mountain West, asks the same thing: what share of last week's deliveries arrived on time, and which lanes, carriers and drivers dragged it down. The answer has to come out of four feeds that never agree on a date format: a TMS, a legacy Oracle export, a driver app and partner EDI.

<p align="center"><img src="docs/architecture.png" alt="Northstar architecture: four feeds land in a volume and bronze, a dbt Core track and a Lakeflow pipeline build the same marts, a parity gate guards the serving switch that the dashboard and Genie read; below, every table by layer, the main job task by task, the jobs and the ops tables" width="900"></p>
<p align="center"><sub>The top band is the flow. Underneath are the real tables in each layer, the main job task by task, the jobs and their triggers, and the ops tables. The steps to deploy and run it are in <a href="#run-it-yourself">Run it</a>.</sub></p>

## How it fits together

Daily files land in a Unity Catalog volume. Auto Loader picks them up into bronze, with rescue mode catching columns the partner adds without warning, and COPY INTO loads the facility list. From bronze, two builds run side by side. dbt Core writes eleven marts to `dbt_marts`, six for reporting and five for decisions, and a Lakeflow pipeline writes the same eleven, with the same grain and columns, to `gold`.

A parity notebook then compares row counts and key sums for every mart. If anything is off, a condition task stops the run. If all 39 checks pass, the serving switch rebuilds the views in `northstar.serving` over whichever track `ops.serving_config` names. The AI/BI dashboard and the Genie space read only those views, so the track underneath can change without either of them noticing.

Two jobs drive it. `northstar_main` fires when a new shipments file lands; it ingests, builds both tracks, checks parity, switches serving and refreshes the dashboard. `northstar_nightly` runs the same build and then the Delta upkeep: OPTIMIZE on the two biggest dbt facts, their history copied into `ops.table_history`, a time-travel row-count check, and a RESTORE drill on a deep clone.

## From numbers to decisions

The first dashboard page is for the people who have to act on the numbers. Each band answers one question for one owner. The board sees on-time against an 88% target and what the proposed changes are worth. Directors get three calls: which partner carriers should lose volume, where trucks should buy fuel, and which lanes need a longer transit quote in winter. Terminal managers get a coaching queue of drivers whose gap to the fleet is too large to be chance. Every row has a status, a next step and an owner, and the targets and unit costs behind the savings sit in one seed, `decision_assumptions`, shown at the foot of the page. On the latest run the calls added up to about 143,000 USD a year, most of it from a fuel-card rule for Washington and Oregon. [docs/decision-guide.md](docs/decision-guide.md) lists every question, how it is judged, and what the data can and cannot support.

## Run it yourself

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

## What it shows for the two certifications

For the Databricks Data Engineer Associate the weight is on getting data in and keeping it moving: Auto Loader with schema evolution, COPY INTO, nested JSON, expectations that warn, drop or fail, AUTO CDC for customer history, a job with retries, a for-each task, a condition task and three kinds of trigger, Delta maintenance, and the bundle that deploys all of it.

For the dbt Analytics Engineering certification, the same marts are built with incremental merge and microbatch models, a YAML snapshot, a Python model, contracts, versioned models with a deprecation date, groups and access, table grants, unit tests and a custom generic test. On a branch, CI builds only what changed and defers the rest to the last main-branch build.

[docs/skills.md](docs/skills.md) lists each exam topic next to the file that covers it.

## Numbers from the runs

From the production deployment on Databricks Free Edition, with the history and three daily drops loaded.

| | |
|---|---|
| Shipment rows landed in bronze | 17,627 |
| Shipments in the fact table, after dedupe and quarantine | 17,150 |
| Tracking events landed | 92,625 |
| On-time rate, definition v2 | 86.3% |
| On-time rate, old v1 definition, same data | 83.8% |
| Late corrections in the three daily drops | 62 |
| Rows held in quarantine | 28 |
| Parity checks | 22 of 22 on every run |
| dbt build in the job | 73 passed, 1 warning (the expected null keys), 0 errors |
| One main job run | about 6 minutes |
| RESTORE drill | 16,262 rows deleted from the clone, all 17,150 restored |

The two on-time figures differ because v1 divided by every delivery, so a delivery with no proof-of-delivery date counted as late. v2 reports those 471 deliveries on their own and leaves them out of the rate. v1 is still published until 31 March 2027 so anyone reading it has time to move.

The five decision marts came later and added 17 parity checks; all 39 passed on their first run.

## Screenshots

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

## Limits

The data is synthetic, and every problem in it was put there by the generator. Fuel cost per mile counts loaded miles only, because the TMS has no deadhead. Delays come in whole days, so the 90th percentile delay is one day on every lane and the lane page leans on the late share instead. On GitHub, CI only parses the project offline; the warehouse build with slim CI runs by hand against your own workspace and has not run there. [docs/limits.md](docs/limits.md) has the rest, including what Free Edition does not allow.

## Credits

Built by SentientShawarma. The original project skeleton came with an MIT licence, which this repository keeps; see [LICENSE](LICENSE).
