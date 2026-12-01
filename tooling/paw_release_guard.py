#!/usr/bin/env python3
"""Delegate formal phone mutations to the one PAW release authority."""
import json
from pathlib import Path
import runpy
import sys

ROOT = Path(__file__).resolve().parents[2]
AUTHORITY = ROOT / "paw/scripts/paw_mobile_release_authority.py"
if not AUTHORITY.is_file():
    print(json.dumps({"approved": False, "code": "PAW_RELEASE_AUTHORITY_UNAVAILABLE",
                      "production_mutated": False}), file=sys.stderr)
    raise SystemExit(78)
runpy.run_path(str(AUTHORITY), run_name="__main__")
