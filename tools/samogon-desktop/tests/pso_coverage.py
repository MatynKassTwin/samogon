"""Read-only audit of reported PSO waits against a single Windows cache.

python -B pso_coverage.py --cache PATH_TO_CACHE --logs PATH_TO_LOGS_OLD
Pass a specific blobs-windows-v1-* directory if the cache has several scopes.
Only the sampled waits have IDs. Counts describe the files on disk now.
"""
import argparse
import hashlib
import json
import re
import struct
from pathlib import Path

ANSI = re.compile(rb"\x1b\[[0-9;]*m")
WAIT = re.compile(rb"waited for its pipeline in play ms=(\d+).*?\bnth=(\d+).*?\bpso=([0-9a-f]{32})\b")


def catalog(path):
    if path.name.startswith("blobs-windows-v1-"):
        scope, path = path, path.parent
    else:
        if (path / "pipelines").is_dir():
            path = path / "pipelines"
        scopes = [p for p in path.glob("blobs-windows-v1-*") if p.is_dir()]
        if len(scopes) != 1:
            raise ValueError("Select exactly one Windows adapter/driver/PIX directory.")
        scope = scopes[0]
    data = (scope / "warm-manifest-v1.bin").read_bytes()
    if len(data) < 40 or data[:8] != b"VICMAN01":
        raise ValueError("Missing or unsupported manifest header.")
    # Match manifest.rs: the last complete record wins for a duplicate key.
    tail = (len(data) - 40) % 32
    entries = dict(struct.iter_unpack("<16s16s", memoryview(data)[40:len(data)-tail]))
    raw = (path / "drawn-pipelines.txt").read_bytes()
    lines = [k.strip() for k in raw.splitlines() if k.strip()]
    valid = [k for k in lines if re.fullmatch(rb"[0-9a-f]{32}", k)]
    drawn = {bytes.fromhex(k.decode()) for k in valid}
    anomalies = dict(ignored_manifest_tail_bytes=tail, invalid_drawn_lines=len(lines) - len(valid),
                     drawn_nul_bytes=raw.count(b"\x00"))
    return scope, entries, drawn, anomalies


def valid_layout(path):
    if not path.is_file():
        return False
    size = path.stat().st_size
    with path.open("rb") as stream:
        header = stream.read(32)
    return (len(header) == 32 and size > 32 and header[:8] == b"VICBLOB1"
            and int.from_bytes(header[8:16], "little") == size - 32)


def audit(cache, logs):
    scope, entries, drawn, anomalies = catalog(cache)
    checked = {}

    def coverage(keys):
        mapped = keys & entries.keys()
        for key in mapped - checked.keys():
            name = entries[key].hex()
            checked[key] = valid_layout(scope / name[:2] / name[2:])
        return dict(unique=len(keys), drawn=len(keys & drawn), mapped=len(mapped),
                    drawn_mapped_and_layout_ok=sum(checked[k] for k in mapped & drawn))

    runs, seen, all_keys = [], set(), set()
    for arg in logs:
        files = sorted(arg.glob("play*.log")) if arg.is_dir() else [arg]
        for path in files:
            data = path.read_bytes()
            stamp = hashlib.sha256(data).digest()
            if stamp in seen:
                continue
            seen.add(stamp)
            data = ANSI.sub(b"", data)
            waits = WAIT.findall(data)
            keys = {bytes.fromhex(k.decode()) for _, _, k in waits}
            all_keys.update(keys)
            run = dict(examples=len(waits), waits_at_least=max((int(w[1]) for w in waits), default=0),
                       max_example_ms=max((int(w[0]) for w in waits), default=0), **coverage(keys))
            for field in (b"shader_cache_hits", b"shader_cache_misses", b"manifest_skipped",
                          b"resident_graphics", b"world_load_marked", b"world_load_kept"):
                match = re.search(rb"\b" + field + rb"=(\d+)", data)
                if match:
                    run[field.decode()] = int(match[1])
            runs.append(run)
    if not runs:
        raise ValueError("No matching logs.")
    return dict(runs=runs, total=coverage(all_keys), manifest_entries=len(entries),
                anomalies=anomalies, drawn_keys=len(drawn), drawn_in_manifest=len(drawn & entries.keys()),
                checks="sampled PSOs, current membership, blob tag and size only")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", required=True, type=Path)
    parser.add_argument("--logs", required=True, nargs="+", type=Path)
    args = parser.parse_args()
    try:
        print(json.dumps(audit(args.cache, args.logs), indent=2))
    except OSError as exc:
        parser.error(f"Cannot read input ({type(exc).__name__}).")
    except ValueError as exc:
        parser.error(str(exc))
