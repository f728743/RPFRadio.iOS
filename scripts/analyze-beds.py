"""Print JSON of exported banter hashes with a quiet speech floor. Requires ffmpeg."""
import argparse
import array
import concurrent.futures
import json
import subprocess
from pathlib import Path


def has_quiet_pauses(path):
    pcm = subprocess.check_output(["ffmpeg", "-nostdin", "-v", "error", "-i", str(path),
                                   "-ac", "1", "-ar", "8000", "-f", "s16le", "-"])
    samples = array.array("h")
    samples.frombytes(pcm)
    # 50 ms RMS windows, excluding the first and last 300 ms (AWC radio/awc_dj.py).
    powers = sorted(sum(x*x for x in samples[i:i+400]) / (400 * 32768**2)
                    for i in range(2400, len(samples)-2800+1, 400))
    return bool(powers) and powers[int(.05 * (len(powers)-1))] <= .0001


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("export", type=Path)
    parser.add_argument("catalog", type=Path)
    args = parser.parse_args()
    files = json.loads((args.export / "export_manifest.json").read_bytes())["items"]
    streams = json.loads(args.catalog.read_bytes())["streams"]
    memberships = [(files[key], member) for key, stream in streams.items()
                   if key in files and files[key]["status"] == "exported"
                   for member in stream["memberships"]]
    stations = {m["station"] for _, m in memberships if m["category"] == "music_bed"}
    candidates = {f["sha256"]: args.export / f["relative_file"] for f, m in memberships
                  if m["station"] in stations and m["category"] == "dj_banter"}
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as executor:
        approved = [key for key, dry in zip(candidates, executor.map(has_quiet_pauses, candidates.values())) if dry]
    print(json.dumps(sorted(approved), indent=2))


if __name__ == "__main__":
    main()
