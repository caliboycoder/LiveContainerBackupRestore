#!/usr/bin/env python3
"""Write release-meta.json, read by the in-app updater (Sources/LCBUpdater.m)."""
import argparse
import hashlib
import json
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tag", help="release tag the assets are published under")
    parser.add_argument("dylib", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    data = args.dylib.read_bytes()
    meta = {
        "schema": 1,
        "releaseTag": args.tag,
        "commit": git("rev-parse", "HEAD"),
        # Same value the Makefile embeds as LCB_COMMIT_TIME; later means newer.
        "commitTime": int(git("log", "-1", "--format=%ct")),
        "notes": git("log", "-1", "--format=%s"),
        "assets": {
            "dylib": {
                "fileName": args.dylib.name,
                "sizeBytes": len(data),
                "sha256": hashlib.sha256(data).hexdigest(),
            }
        },
    }
    args.output.write_text(json.dumps(meta, indent=2) + "\n")
    print(json.dumps(meta, indent=2))


if __name__ == "__main__":
    main()
