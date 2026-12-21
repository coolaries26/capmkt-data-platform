"""Tests for scripts/sync_metadata_to_seeds.py (scripts/ is not a package, so load it by path)."""

import csv
import importlib.util
import io
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "sync_metadata_to_seeds.py"


@pytest.fixture(scope="module")
def sync():
    spec = importlib.util.spec_from_file_location("sync_metadata_to_seeds", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


CONFIG = {
    "datasets": {
        "demo": {
            "columns": [
                {
                    "source": "A",
                    "target": "a",
                    "type": "text",
                    "in_staging": True,
                    "transform": "",
                },
                {
                    "source": "B",
                    "target": "b",
                    "type": "text",
                    "in_staging": False,
                    "transform": "nullif(btrim(b), '')",
                },
            ],
            "dq_rules": [
                {"name": "a_positive", "expr": "a > 0", "severity": "error"},
                {
                    "name": "b_format",
                    "expr": "b is null or b ~ '^[A-Z]{2}$'",
                    "severity": "warn",
                },
            ],
        }
    }
}


def test_columns_are_numbered_in_order_and_flags_are_lowercase_booleans(sync):
    columns, _ = sync.build_rows(CONFIG)
    assert [c["ordinal"] for c in columns] == [1, 2]
    assert [c["in_staging"] for c in columns] == ["true", "false"]


def test_rules_keep_severity_and_expression(sync):
    _, rules = sync.build_rows(CONFIG)
    assert {r["rule_name"]: r["severity"] for r in rules} == {
        "a_positive": "error",
        "b_format": "warn",
    }


def test_invalid_severity_is_rejected(sync):
    bad = {
        "datasets": {
            "d": {
                "columns": [],
                "dq_rules": [{"name": "x", "expr": "1=1", "severity": "fatal"}],
            }
        }
    }
    with pytest.raises(ValueError):
        sync.build_rows(bad)


def test_csv_quotes_commas_and_round_trips(sync):
    columns, _ = sync.build_rows(CONFIG)
    text = sync.render(sync.COLUMN_FIELDS, columns)
    rows = list(csv.DictReader(io.StringIO(text)))
    assert rows[1]["transform"] == "nullif(btrim(b), '')"
    assert rows[0]["transform"] == ""


def test_real_datasets_file_produces_valid_seeds(sync):
    import yaml

    config = yaml.safe_load(sync.DATASETS_FILE.read_text(encoding="utf-8"))
    columns, rules = sync.build_rows(config)
    assert columns, "datasets.yml has no columns"
    assert all(r["severity"] in {"error", "warn"} for r in rules)
    assert any(
        c["dataset"] == "bhavcopy_cm" and c["in_staging"] == "true" for c in columns
    )
