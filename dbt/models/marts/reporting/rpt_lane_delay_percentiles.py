"""Delivery delay percentiles per state-to-state lane.

A Python model because the question is distributional: the median lane is
on time, so averages hide the tail that dispatch actually plans around. pandas
quantile uses linear interpolation, the same rule as Spark SQL percentile(),
which is what the native gold table uses, so the two tracks agree.
"""
from decimal import ROUND_HALF_UP, Decimal

import pandas as pd


def model(dbt, session):
    dbt.config(
        materialized="table",
        submission_method="serverless_cluster",
        tags=["reporting"],
    )

    delivered = (
        dbt.ref("fct_shipments")
        .filter("status = 'Delivered' and actual_delivery_date is not null")
        .select("origin_state", "dest_state", "delivery_delay_days", "is_on_time")
        .toPandas()
    )
    delivered["delivery_delay_days"] = delivered["delivery_delay_days"].astype("float64")
    delivered["is_on_time"] = delivered["is_on_time"].astype("float64")

    grouped = delivered.groupby(["origin_state", "dest_state"])["delivery_delay_days"]
    out = pd.DataFrame({
        "delivered_count": grouped.size(),
        "p50_delay_days": grouped.quantile(0.5),
        "p90_delay_days": grouped.quantile(0.9),
        "avg_delay_days": grouped.mean(),
        "on_time_rate": delivered.groupby(["origin_state", "dest_state"])["is_on_time"].mean(),
    }).reset_index()

    out["lane"] = out["origin_state"] + "-" + out["dest_state"]
    out["delivered_count"] = out["delivered_count"].astype("int64")
    # pandas rounds half to even; Spark SQL round() goes half away from zero.
    # Round the Spark way so a p90 of 2.125 reads 2.13 in both tracks.
    for col in ["p50_delay_days", "p90_delay_days", "avg_delay_days", "on_time_rate"]:
        places = Decimal("0.0001") if col == "on_time_rate" else Decimal("0.01")
        out[col] = out[col].map(lambda v: float(Decimal(repr(v)).quantize(places, ROUND_HALF_UP)))

    cols = ["lane", "origin_state", "dest_state", "delivered_count",
            "p50_delay_days", "p90_delay_days", "avg_delay_days", "on_time_rate"]
    return session.createDataFrame(out[cols])
