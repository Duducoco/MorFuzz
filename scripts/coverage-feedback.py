#!/usr/bin/env python3
import argparse
from pathlib import Path
import sys

_WORKSPACE = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(_WORKSPACE / "dv/vcs"))
from codec import read_raw_bitmap, write_raw_bitmap  # noqa: E402


def update(args):
    (build_id, bit_count), current = read_raw_bitmap(args.hits)
    if args.state.exists():
        (old_build_id, old_count), covered = read_raw_bitmap(args.state)
        if (build_id, bit_count) != (old_build_id, old_count):
            raise ValueError("bitmap layout changed during this campaign")
    else:
        covered = 0
    new_bits = current & ~covered
    combined = covered | current
    write_raw_bitmap(args.state, build_id, bit_count, combined)
    print(f"{new_bits.bit_count()} {combined.bit_count()}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("hits", type=Path)
    parser.add_argument("state", type=Path)
    args = parser.parse_args()
    update(args)


if __name__ == "__main__":
    main()
