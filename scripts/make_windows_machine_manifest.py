#!/usr/bin/env python3
"""Print a download manifest for a prepared WindowsiOS VM folder."""

import argparse
import hashlib
import json
from pathlib import Path


def describe(path: Path) -> dict:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return {"url": path.name, "bytes": path.stat().st_size, "sha256": digest.hexdigest()}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, help="Folder containing code.fd, vars.fd and the Windows disk.")
    args = parser.parse_args()
    sparse = args.folder / "windows11.hvsparse"
    disk = sparse if sparse.is_file() else args.folder / "windows11.img"
    paths = [args.folder / "code.fd", args.folder / "vars.fd", disk]
    for path in paths:
        if not path.is_file() or path.stat().st_size == 0:
            parser.error(f"Missing or empty machine file: {path}")
    print(json.dumps({"version": 1, "files": {path.name: describe(path) for path in paths}}, indent=2))


if __name__ == "__main__":
    main()
