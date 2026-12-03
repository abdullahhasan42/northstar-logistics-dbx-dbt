# Screenshots to take

Taken from the prod deployment and saved in `docs/img/`: the dashboard pages and Genie on 3 December 2026, each page captured only after every widget had drawn, and the job run and pipeline graph on 2 December, plus `assets/showcase.gif` and `assets/tour.gif`. Lineage and Query Profile captures are still to take.

All captures come from the prod deployment, with data through batch_003 and serving on
`dbt` unless a line says otherwise. Save them to `docs/img/` with the file names below,
as PNG. Crop out the browser chrome, the workspace URL and the user menu.

## Dashboard "Northstar operations"

The dashboard needs a published version to view. That is the owner's call, because
publishing is a share decision.

| File | Page | Width |
|---|---|---|
| `dash-on-time-desktop.png` | Weekly on-time | 1440 px |
| `dash-on-time-mobile.png` | Weekly on-time | 390 px |
| `dash-lanes-desktop.png` | Lanes and drivers | 1440 px |
| `dash-lanes-mobile.png` | Lanes and drivers | 390 px |
| `dash-fuel-desktop.png` | Fuel cost per mile | 1440 px |
| `dash-fuel-mobile.png` | Fuel cost per mile | 390 px |
| `dash-health-desktop.png` | Data health | 1440 px |
| `dash-health-mobile.png` | Data health | 390 px |

While you are on these pages, check that every title is centred and that only "late"
uses amber.

## Genie

- `genie-space.png`: the space opened, showing the sample questions.
- `genie-on-time.png`: "What is the overall on-time rate?" with the generated SQL expanded.
- `genie-late-corrections.png`: "How many late corrections arrived in total across the daily files?"

## Jobs and pipeline

- `job-dag.png`: run 711712495863608 of `northstar_main` in graph view, all tasks green.
- `job-triggers.png`: the job's trigger panel, showing file arrival paused.
- `pipeline-graph.png`: the `northstar_native` graph for update 61069c17, with
  `shipments_versions` selected so the expectations panel shows `shipment_id_present`
  dropping 2 rows.

## Unity Catalog and query performance

- `uc-lineage.png`: lineage of `northstar.serving.rpt_on_time_performance`, from bronze
  through `dbt_marts` and `gold`.
- `query-profile.png`: the Query Profile of the dashboard's weekly on-time query, with
  the scan of `rpt_on_time_performance` visible.
