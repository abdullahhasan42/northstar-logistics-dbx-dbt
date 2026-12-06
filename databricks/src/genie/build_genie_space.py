"""Turns genie_space.yml into northstar_ops.geniespace.json for the bundle.

Genie wants 32-character hex ids and arrays pre-sorted by id (tables by identifier).
Ids here are derived from the text they label, so rebuilding never reshuffles them.

    python databricks/src/genie/build_genie_space.py
"""
import hashlib
import json
from pathlib import Path

import yaml

HERE = Path(__file__).resolve().parent
SRC = HERE / "genie_space.yml"
OUT = HERE / "northstar_ops.geniespace.json"


def hid(*parts: str) -> str:
    return hashlib.md5("|".join(parts).encode("utf-8")).hexdigest()


def lines(text: str) -> list[str]:
    rows = text.rstrip("\n").split("\n")
    return [r + "\n" for r in rows[:-1]] + [rows[-1]]


def build(spec: dict) -> dict:
    tables = sorted(({"identifier": t["identifier"], "description": [t["description"]]} for t in spec["tables"]),
                    key=lambda t: t["identifier"])
    samples = sorted(({"id": hid("sample", q), "question": [q]} for q in spec["sample_questions"]), key=lambda s: s["id"])
    examples = sorted(({"id": hid("example", e["question"]), "question": [e["question"]], "sql": lines(e["sql"])}
                       for e in spec["example_sqls"]), key=lambda e: e["id"])
    bench = sorted(({"id": hid("bench", b["question"]), "question": [b["question"]],
                     "answer": [{"format": "SQL", "content": lines(b["sql"])}]} for b in spec["benchmarks"]),
                   key=lambda b: b["id"])
    return {
        "version": 2,
        "config": {"sample_questions": samples},
        "data_sources": {"tables": tables},
        "instructions": {
            "text_instructions": [{"id": hid("instructions"), "content": lines(spec["instructions"])}],
            "example_question_sqls": examples,
        },
        "benchmarks": {"questions": bench},
    }


if __name__ == "__main__":
    spec = yaml.safe_load(SRC.read_text(encoding="utf-8"))
    space = build(spec)
    OUT.write_text(json.dumps(space, indent=2) + "\n", encoding="utf-8")
    print(f"wrote {OUT.name}: {len(space['data_sources']['tables'])} tables, "
          f"{len(space['config']['sample_questions'])} sample questions, "
          f"{len(space['instructions']['example_question_sqls'])} example SQL, "
          f"{len(space['benchmarks']['questions'])} benchmarks")
