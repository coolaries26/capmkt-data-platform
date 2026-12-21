#!/usr/bin/env python
"""Generate the dbt metadata seeds from config/datasets.yml (the single source of truth).

    uv run python scripts/sync_metadata_to_seeds.py           # write dbt/seeds/meta_*.csv
    uv run python scripts/sync_metadata_to_seeds.py --check   # exit 1 if the CSVs are out of date (CI)

Outputs:
    dbt/seeds/meta_columns.csv    dataset, ordinal, source_col, target_col, data_type, in_staging, transform
    dbt/seeds/meta_dq_rules.csv   dataset, rule_name, rule_expr, severity

The dbt macros `stg_select` and `metadata_dq` read these two seeds, so adding a column or a data-quality rule
is a YAML change plus one run of this script, never new SQL.
"""

from __future__ import annotations

import argparse
import csv
import io
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[1]
DATASETS_FILE = ROOT / "config" / "datasets.yml"
SEEDS_DIR = ROOT / "dbt" / "seeds"

COLUMN_FIELDS = [
    "dataset",
    "ordinal",
    "source_col",
    "target_col",
    "data_type",
    "in_staging",
    "transform",
]
RULE_FIELDS = ["dataset", "rule_name", "rule_expr", "severity"]
VALID_SEVERITIES = {"error", "warn"}


def build_rows(config: dict) -> tuple[list[dict], list[dict]]:
    """Flatten the datasets config into column rows and data-quality rule rows."""
    columns: list[dict] = []
    rules: list[dict] = []
    for dataset, spec in config["datasets"].items():
        for ordinal, col in enumerate(spec["columns"], start=1):
            columns.append(
                {
                    "dataset": dataset,
                    "ordinal": ordinal,
                    "source_col": col["source"],
                    "target_col": col["target"],
                    "data_type": col["type"],
                    "in_staging": "true" if col.get("in_staging", True) else "false",
                    "transform": (col.get("transform") or "").strip(),
                }
            )
        for rule in spec.get("dq_rules") or []:
            severity = rule.get("severity", "error")
            if severity not in VALID_SEVERITIES:
                raise ValueError(
                    f"{dataset}.{rule['name']}: severity must be one of {sorted(VALID_SEVERITIES)}, got {severity!r}"
                )
            rules.append(
                {
                    "dataset": dataset,
                    "rule_name": rule["name"],
                    "rule_expr": rule["expr"].strip(),
                    "severity": severity,
                }
            )
    return columns, rules


def render(fields: list[str], rows: list[dict]) -> str:
    """CSV text with LF endings; fields containing commas or quotes are quoted automatically."""
    buffer = io.StringIO()
    writer = csv.DictWriter(buffer, fieldnames=fields, lineterminator="\n")
    writer.writeheader()
    writer.writerows(rows)
    return buffer.getvalue()


def outputs(config: dict) -> dict[Path, str]:
    columns, rules = build_rows(config)
    return {
        SEEDS_DIR / "meta_columns.csv": render(COLUMN_FIELDS, columns),
        SEEDS_DIR / "meta_dq_rules.csv": render(RULE_FIELDS, rules),
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "--check", action="store_true", help="do not write; exit 1 if files differ"
    )
    args = parser.parse_args(argv)

    config = yaml.safe_load(DATASETS_FILE.read_text(encoding="utf-8"))
    expected = outputs(config)

    if args.check:
        stale = [
            p
            for p, text in expected.items()
            if not p.exists() or p.read_text(encoding="utf-8") != text
        ]
        for path in stale:
            print(f"out of date: {path.relative_to(ROOT)}", file=sys.stderr)
        if stale:
            print(
                "run: uv run python scripts/sync_metadata_to_seeds.py", file=sys.stderr
            )
            return 1
        print("metadata seeds are up to date")
        return 0

    SEEDS_DIR.mkdir(parents=True, exist_ok=True)
    for path, text in expected.items():
        path.write_text(text, encoding="utf-8", newline="")
        print(f"wrote {path.relative_to(ROOT)} ({text.count(chr(10)) - 1} rows)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
