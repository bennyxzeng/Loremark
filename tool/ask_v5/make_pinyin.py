"""Optional, book-independent pronunciation data for V5 Ask experiments."""

import argparse
import json
from pathlib import Path

from pypinyin.constants import PINYIN_DICT
from pypinyin.contrib.tone_convert import to_normal


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    # Keep syllable boundaries and secondary pronunciations. No novel input.
    data = {
        chr(n): list(dict.fromkeys(to_normal(readings).split(",")))
        for n, readings in sorted(PINYIN_DICT.items())
        if 0x3400 <= n <= 0x9FFF
    }
    with args.output.open("x", encoding="utf-8") as handle:
        json.dump(data, handle, ensure_ascii=False, separators=(",", ":"))


if __name__ == "__main__":
    main()
