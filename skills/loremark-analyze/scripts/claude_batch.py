#!/usr/bin/env python3
"""Compatibility entry for older Loremark batch commands that defaulted to Claude."""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "loremark-batch/scripts"))
from batch import main as batch_main  # noqa: E402


def main(argv=None):
    return batch_main(argv, default_provider="claude")


if __name__ == "__main__":
    sys.exit(main())
