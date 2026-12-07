#!/usr/bin/env python3
"""Compare PS5 catalogue, M4A manifest and RPFRadio library without writing to them."""

import argparse
from collections import defaultdict
import difflib
import hashlib
import json
from pathlib import Path
import sys


def load(path):
    return json.loads(path.read_bytes())


def export_files(root, items):
    """Report one stage per physical ID and index declared M4A paths."""
    stages, paths = {}, {}
    root = root.resolve()
    for stream_id, item in items.items():
        status = item["status"]
        if status != "exported":
            stages[stream_id] = status
            continue
        relative = item["relative_file"]
        file = (root / relative).resolve()
        if Path(relative).is_absolute() or root not in file.parents:
            raise ValueError(f"Invalid export path: {relative}")
        if relative in paths:
            raise ValueError(f"Duplicate export path: {relative}")
        if not file.is_file():
            status = "missing_file"
        elif file.stat().st_size != item["bytes"]:
            status = "size_mismatch"
        stages[stream_id] = status
        paths[relative] = stream_id
    return stages, paths


def playlist_tracks(playlist, lists):
    """Return references by pool, voice role or graph fragment."""
    references = {
        f"pool/{key}": lists[value] if isinstance(value, str) else value
        for key, value in playlist.get("pools", {}).items()
    }
    references.update({f"voice/{key}": value for key, value in playlist.get("voices", {}).items()})
    for key, fragment in playlist.get("graph", {}).get("fragments", {}).items():
        references[f"fragment/{key}"] = (
            [fragment["track"]] if fragment.get("track") else
            [track for name in fragment.get("lists", []) for track in lists[name]]
        )
        for index, layer in enumerate(fragment.get("overlays", [])):
            references[f"overlay/{key}/{index}"] = [
                track for name in layer["lists"] for track in lists[name]
            ]
    return references


def stage_counts(ids, stages):
    grouped = defaultdict(list)
    for stream_id in sorted(set(ids)):
        grouped[stages.get(stream_id, "not_exported")].append(stream_id)
    return {stage: {"count": len(group), "ids": group} for stage, group in grouped.items()}


def snapshot(base, root):
    bundle = load(base / "bundle.json")
    catalog = load(base / "metadata/catalog.json")
    manifest = load(root / "export_manifest.json")
    if bundle["bundle_id"] != manifest["context"]["bundle_id"]:
        raise ValueError("Bundle and manifest have different bundle IDs")
    library_data = (root / "rpf_radio.json").read_bytes()
    library = json.loads(library_data)
    if library["version"] != 1:
        raise ValueError(f"Unsupported rpf_radio.json version: {library['version']}")
    streams = catalog["streams"]
    items = manifest["items"]
    unexpected = items.keys() - streams.keys()
    if unexpected:
        raise ValueError(f"Manifest IDs absent from catalogue: {', '.join(sorted(unexpected))}")
    stages, paths = export_files(root, items)
    captured = set(bundle["stream_ids"])
    for stream_id in streams.keys() - captured:
        if stream_id not in stages:
            stages[stream_id] = "not_captured"

    track_ids = {key: paths.get(item["path"]) for key, item in library["tracks"].items()}
    stations, used = {}, set()
    for station in library["stations"]:
        name = station["name"]
        if name in stations:
            raise ValueError(f"Duplicate station: {name}")
        pools = playlist_tracks(station["playlist"], library.get("lists", {}))
        references = {key: {"count": len(ids), "tracks_in_order": ids} for key, ids in pools.items()}
        keys = {track for ids in pools.values() for track in ids}
        stations[name] = {
            "pools": references,
            "unique_tracks": len(keys),
            "m4a_status": {
                key: stages.get(track_ids[key], "absent_from_manifest")
                for key in sorted(keys) if stages.get(track_ids[key]) != "exported"
            },
        }
        used.update(keys)
    in_player = {track_ids[key] for key in used} - {None}
    groups = {}
    for name, group in catalog["stations"].items():
        ids = set(group["streams"])
        groups[name] = {
            "source_categories": group["categories"],
            "stages": stage_counts(ids, stages),
            "matching_station_in_library": name in stations,
            "reused_anywhere_in_library": len(in_player & ids),
        }
    return {
        "snapshot_version": 1,
        "bundle_id": bundle["bundle_id"],
        "library_sha256": hashlib.sha256(library_data).hexdigest(),
        "totals": {
            "catalogue_streams": len(streams),
            "captured_streams": len(captured),
            "manifest_rows": len(items),
            "available_m4a": sum(stage == "exported" for stage in stages.values()),
            "stations_in_library": len(stations),
            "referenced_library_tracks": len(used),
        },
        "physical_stages": stage_counts(streams, stages),
        "source_station_objects": catalog["station_objects"],
        "source_groups": groups,
        "library_stations": stations,
        "library_track_bindings": {
            key: {"path": track["path"], "physical_id": track_ids[key]}
            for key, track in library["tracks"].items()
        },
        "tracks_absent_from_manifest": {
            key: library["tracks"][key]["path"] for key, stream in track_ids.items() if stream is None
        },
        "unused_library_tracks": sorted(track_ids.keys() - used),
    }


def render(data):
    return json.dumps(data, ensure_ascii=False, indent=2, sort_keys=True) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", required=True, type=Path, help="directory with bundle.json and metadata/catalog.json")
    parser.add_argument("--library", required=True, type=Path, help="directory with the M4A export and rpf_radio.json")
    parser.add_argument("--compare", type=Path, help="print a diff against an earlier JSON snapshot")
    args = parser.parse_args()
    try:
        current = render(snapshot(args.base, args.library))
        if args.compare:
            previous = load(args.compare)
            if previous.get("snapshot_version") != 1:
                raise ValueError("Unsupported comparison snapshot")
            diff = difflib.unified_diff(render(previous).splitlines(keepends=True),
                                        current.splitlines(keepends=True), str(args.compare), "current")
            sys.stdout.writelines(diff)
        else:
            sys.stdout.write(current)
    except (OSError, KeyError, TypeError, ValueError) as error:
        parser.exit(1, f"Inventory: {error}\n")


if __name__ == "__main__":
    main()
