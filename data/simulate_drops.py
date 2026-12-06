"""Drop simulator: plays the sources' daily file drops into the landing volume.

    python data/simulate_drops.py --history   upload the initial history extract and the reference CSVs
    python data/simulate_drops.py --reference upload only the reference CSVs (carriers, decision assumptions)
    python data/simulate_drops.py --next      upload the next daily batch not yet in the volume
    python data/simulate_drops.py --all       upload every remaining batch, oldest first
    python data/simulate_drops.py --status    show which batches have landed
    python data/simulate_drops.py --reset     empty the landing folders and the Auto Loader state

Files land in /Volumes/<catalog>/landing/raw_files/<entity>/<entity>_<history|batch_NNN>.csv.
Within a batch the shipments file goes last: the file-arrival trigger watches the
shipments folder, so the job only starts once the rest of the batch is in place.

Uploads go through the Databricks CLI. Set DATABRICKS_CLI to the command that runs
it (default "databricks"), for example DATABRICKS_CLI="sh tools/dbx.sh".
After --reset, run the ingest notebook once with full_refresh=true.
"""
from __future__ import annotations

import argparse
import os
import re
import shlex
import subprocess
import sys
from pathlib import Path

DATA = Path(__file__).resolve().parent
REPO = DATA.parent
FEEDS = ["customers", "drivers", "vehicles", "facilities", "fuel_transactions", "tracking_events", "shipments"]


def cli(*args: str, check: bool = True) -> subprocess.CompletedProcess:
    base = shlex.split(os.environ.get("DATABRICKS_CLI", "databricks"), posix=True)
    env = dict(os.environ, MSYS_NO_PATHCONV="1")
    proc = subprocess.run(base + list(args), capture_output=True, text=True, env=env)
    if check and proc.returncode != 0:
        sys.exit(f"CLI failed: {' '.join(args[:3])} ...\n{proc.stderr.strip()}")
    return proc


def landed_batches(root: str) -> set[int]:
    proc = cli("fs", "ls", f"dbfs:{root}/shipments/", check=False)
    return {int(m) for m in re.findall(r"shipments_batch_(\d{3})\.csv", proc.stdout)}


def upload(local: Path, root: str, entity: str, tag: str):
    dest = f"dbfs:{root}/{entity}/{entity}_{tag}.csv"
    cli("fs", "mkdir", f"dbfs:{root}/{entity}")
    cli("fs", "cp", str(local), dest, "--overwrite")
    rows = sum(1 for _ in local.open(encoding="utf-8")) - 1
    print(f"  {entity}_{tag}.csv  ({rows:,} rows)")


def drop_folder(folder: Path, root: str, tag: str):
    for entity in FEEDS:  # shipments last, see module docstring
        f = folder / f"{entity}.csv"
        if f.exists():
            upload(f, root, entity, tag)


def main():
    ap = argparse.ArgumentParser(description="Northstar drop simulator")
    g = ap.add_mutually_exclusive_group(required=True)
    for flag in ("--history", "--reference", "--next", "--all", "--status", "--reset"):
        g.add_argument(flag, action="store_true")
    ap.add_argument("--catalog", default="northstar")
    a = ap.parse_args()
    root = f"/Volumes/{a.catalog}/landing/raw_files"
    batches = sorted(p for p in (DATA / "batches").glob("batch_*") if p.is_dir())

    if a.history:
        print("history extract:")
        drop_folder(DATA / "raw", root, "history")
    if a.history or a.reference:
        # The native track reads the same CSVs dbt seeds, so both tracks share one copy.
        cli("fs", "mkdir", f"dbfs:{root}/reference")
        for seed in ("carriers.csv", "decision_assumptions.csv"):
            cli("fs", "cp", str(REPO / "dbt" / "seeds" / seed), f"dbfs:{root}/reference/{seed}", "--overwrite")
            print(f"  reference/{seed}")
        return

    done = landed_batches(root)
    if a.status:
        for b in batches:
            n = int(b.name.split("_")[1])
            print(f"{b.name}: {'landed' if n in done else 'waiting'}")
        return

    if a.reset:
        for entity in FEEDS + ["reference", "_autoloader"]:
            cli("fs", "rm", "-r", f"dbfs:{root}/{entity}", check=False)
        print("landing volume emptied; run the ingest notebook with full_refresh=true next")
        return

    pending = [b for b in batches if int(b.name.split("_")[1]) not in done]
    if not pending:
        print("every batch has landed")
        return
    for b in pending if a.all else pending[:1]:
        print(f"{b.name}:")
        drop_folder(b, root, b.name)


if __name__ == "__main__":
    main()
