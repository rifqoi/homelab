#!/usr/bin/env python3
"""Capture UCI with remote redaction; never retrieve raw credentials."""
import argparse
import json
import subprocess
from pathlib import Path


def normalize(snapshot):
    if snapshot.get("schema_version") != 1 or not snapshot.get("configs"):
        raise ValueError("Missing or unsupported UCI snapshot")
    for config, sections in snapshot["configs"].items():
        if not isinstance(sections, list):
            raise ValueError(f"Invalid sections in {config}")
        for section in sections:
            for field in ("options", "lists"):
                if section[field] == []:
                    section[field] = {}
                if not isinstance(section[field], dict):
                    raise ValueError(f"Invalid {config}.{section['selector']}.{field}")
            if section["redacted_options"] == {}:
                section["redacted_options"] = []
    return snapshot


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default="root@192.168.11.1")
    parser.add_argument("--output", type=Path, required=True,
                        help="Use a new file; compare before replacing the declaration")
    args = parser.parse_args()
    if args.output.exists():
        parser.error("Output already exists; capture to a new path for review")
    script = Path(__file__).with_name("export-uci.lua").read_text()
    response = subprocess.run(
        ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8",
         "-o", "StrictHostKeyChecking=yes", args.host, "lua -"],
        input=script, text=True, capture_output=True, check=False, timeout=60,
    )
    if response.returncode:
        raise SystemExit("Remote sanitized export failed; no snapshot saved")
    try:
        snapshot = normalize(json.loads(response.stdout))
    except (ValueError, KeyError, TypeError) as error:
        raise SystemExit(f"Invalid sanitized export; no snapshot saved: {error}") from error
    args.output.parent.mkdir(parents=True, exist_ok=True)
    # Exclusive creation prevents replacing the desired declaration accidentally.
    with args.output.open("x") as output:
        json.dump(snapshot, output, indent=2, sort_keys=True)
        output.write("\n")
    print(f"Captured {len(snapshot['configs'])} UCI packages to {args.output}")


if __name__ == "__main__":
    main()
