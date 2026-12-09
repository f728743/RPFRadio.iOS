#!/usr/bin/env python3
"""Run the PS5 inventory audit and save a summary and the detailed audit files."""

import argparse
from difflib import unified_diff
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from inventory_snapshot import load, render, snapshot
from inventory_summary import summarize


def compare(previous, current, files):
    for name in files:
        before = (previous / name).read_text(encoding="utf-8")
        after = (current / name).read_text(encoding="utf-8")
        if before == after:
            print(f"{name}: unchanged")
            continue
        sys.stdout.writelines(unified_diff(
            before.splitlines(keepends=True),
            after.splitlines(keepends=True),
            str(previous / name),
            str(current / name),
        ))


def update_project_summary(destination, report):
    with tempfile.NamedTemporaryFile(dir=destination.parent, delete=False) as temporary:
        path = Path(temporary.name)
    try:
        path.write_text(report, encoding="utf-8")
        path.chmod(0o644)
        path.replace(destination)
    finally:
        path.unlink(missing_ok=True)


def main():
    project = Path(__file__).resolve().parents[1]
    data = project.parent / "GTA Radio Sources" / "GTA6Radio" / "GTA6RadioExtractor" / "data"
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", type=Path, default=data / "Extracted", help="saved PS5 extraction")
    parser.add_argument("--library", type=Path, default=data / "Exports/M4A", help="M4A export directory")
    parser.add_argument("--compare", type=Path, help="directory from a previous audit")
    parser.add_argument("--update-summary", action="store_true", help="refresh docs/station-inventory-summary.md")
    args = parser.parse_args()
    files = ("inventory.json", "coverage.tsv")

    try:
        if args.compare:
            for name in files:
                if not (args.compare / name).is_file():
                    raise ValueError(f"Previous audit is missing {name}: {args.compare}")

        inventory = snapshot(args.base, args.library)
        if args.compare and load(args.compare / files[0]).get("snapshot_version") != inventory["snapshot_version"]:
            raise ValueError("Previous inventory uses a different snapshot version")
        output = Path(tempfile.mkdtemp(prefix="rpf-inventory-")).resolve()
        print(f"Audit reports: {output}", flush=True)
        (output / files[0]).write_text(render(inventory), encoding="utf-8")
        coverage = output / files[1]
        subprocess.run(
            ["swift", "test", "--filter", "InventoryCoverageTests"],
            cwd=project,
            env={**os.environ, "RPF_LIBRARY": str(args.library.resolve()), "RPF_INVENTORY_OUTPUT": str(coverage)},
            check=True,
        )
        if not coverage.is_file() or coverage.stat().st_size == 0:
            raise ValueError("Swift did not produce the coverage report")
        summary = output / "summary.md"
        report = summarize(inventory, coverage)
        summary.write_text(report, encoding="utf-8")
        if args.compare:
            compare(args.compare, output, files)
        if args.update_summary:
            destination = project / "docs/station-inventory-summary.md"
            update_project_summary(destination, report)
            print(f"Обновлена сводка в проекте: {destination}")
        print(f"Краткий отчёт: {summary}")
    except (OSError, KeyError, TypeError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Inventory audit: {error}\n")


if __name__ == "__main__":
    main()
