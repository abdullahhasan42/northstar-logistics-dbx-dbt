# Genie space

The space is defined in `databricks/src/genie/genie_space.yml`, built into
`northstar_ops.geniespace.json` by `build_genie_space.py`, and deployed by the bundle
(`resources/genie.yml`). It can only see `northstar.serving`: the six reporting marts, the
five decision marts, the `decision_assumptions` seed and four data-health views. Whatever track
the serving switch points at is the track Genie answers from.

What it carries:

- Sixteen tables, each with a one-line description.
- One instruction block that defines on-time rate (v2), late, lane, late correction,
  quarantine, weeks and fuel cost per mile, plus the decision statuses, where the savings
  assumptions come from, and that margin is not a lever in this data.
- Nine sample questions and six example question-and-SQL pairs.
- Eleven benchmarks: questions stored with the SQL that produces the right answer.

The three decision questions and their benchmarks came on 4 December 2026. They were asked
once in the Genie UI against the prod space, and all three answers matched the decision
marts. The API benchmark run below predates them and covers the first eight.

## Benchmarks run on 2026-12-01

Data as of batch_003, serving switch on `dbt`. Each of the eight benchmarks went through the
Genie Conversation API once, in a fresh conversation. The first row Genie returned was
compared with the first row of the expected SQL: a question passes when every expected
value appears in Genie's row (numbers compared to one decimal).

**Score: 8 of 8.**

| Question | Expected | Genie returned | Result |
|---|---|---|---|
| What is the overall on-time rate? | 86.3 | 86.3 | pass |
| Which carrier has the lowest on-time rate? | Timberline Transport | Timberline Transport, 82.5, 2656 | pass |
| How many delivered shipments have no delivery date? | 471 | 471 | pass |
| Which lane has the highest average delivery delay? | OR-UT | OR-UT, 290 deliveries, 0.24 days | pass |
| Which driver with at least 150 deliveries has the lowest on-time rate? | Priya Chen | DRV0028, Priya Chen, 165, 0.7125 | pass |
| Which vehicle type has the highest fuel cost per loaded mile? | Reefer | Reefer, 0.775 | pass, with a caveat |
| How many late corrections arrived in total across the daily files? | 62 | 62 | pass |
| How many rows are in quarantine? | 28 | 28 | pass |

On the first run, against the dev space, Genie got the fuel question right by the wrong method: it averaged the
per-vehicle-month ratio (about $0.78) instead of dividing total spend by total loaded miles ($0.774). The same eight
questions were asked again on 2 December 2026, against the space deployed with the prod target. All eight matched,
and the fuel answer came back as $0.775 a mile for reefers.

The undated-delivery question is worth a look too. Genie answered from `fct_shipments`
(`status = 'Delivered' AND delivery_date_missing`) rather than from the report table. It
reached the same 471 by a different route, which also shows the two tables agree.

## Four answers, as Genie gave them

**What is the overall on-time rate?**
> The overall on-time rate is **86.3%** based on delivered shipments with a proof-of-delivery date.

```sql
SELECT round(try_divide(100 * sum(on_time_count), sum(dated_delivery_count)), 1) AS on_time_pct
FROM northstar.serving.rpt_on_time_performance
```

**Which carrier has the lowest on-time rate?**
> The carrier with the lowest on-time rate is **Timberline Transport**, with an on-time rate of **82.5%** and a total of **2,656 delivered shipments**.

**Which lane has the highest average delivery delay?**
> The lane with the **highest average delivery delay** is **OR-UT**, with an average delay of **0.24 days**. This lane had **290 delivered shipments** from origin state OR to destination state UT.
> Would you like to see lanes ranked by median or 90th percentile delivery delay instead of average delay?

**How many late corrections arrived in total across the daily files?**
> A total of **62 late corrections** arrived across the daily files, excluding the 'history' batch.

```sql
SELECT SUM(late_corrections) AS total_late_corrections
FROM northstar.serving.health_late_corrections
WHERE batch <> 'history'
```

On the carrier and driver questions Genie also said its answer was "the only carrier" or
"the only driver" shown. That is true of its own top-1 query, not of the data. It does
not change the answers, but a reader could be misled by it.

## Screenshot plan

See `docs/screenshots.md`. For Genie: the space with its sample questions, then the
overall on-time question with the generated SQL expanded, then the late-corrections
question.

## An open question in agent mode (2026-12-03)

The benchmarks test single answers. To see how the space handles a question with no single right answer, one was asked in agent mode:

> Over the last 12 weeks, how has our on-time rate moved, which lanes and carriers explain most of the misses, and how much of the gap is deliveries with no proof-of-delivery date rather than late trucks? Chart the weekly trend and the biggest contributors.

Genie ran four queries against the serving views and drew three charts: misses by week with the on-time line, and late against undated misses for the top carriers and lanes. It put the 12-week rate at 88.5% on 3,416 dated deliveries. Of 490 misses, 392 were late trucks and 98 had no delivery date, and 40 of those 98 came from Northstar Linehaul. Those figures match `rpt_on_time_performance`. It also flagged the last week as probably incomplete, which is right: the week was still open when the data was cut. The screenshots and both GIFs show this conversation.
