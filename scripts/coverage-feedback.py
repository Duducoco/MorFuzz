#!/usr/bin/env python3
import argparse
import lzma
import struct
from pathlib import Path


HEADER = struct.Struct(">8s32sQ")


def read_bitmap(path):
    with lzma.open(path, "rb") as stream:
        header = stream.read(HEADER.size)
        if len(header) != HEADER.size:
            raise ValueError(f"truncated bitmap header: {path}")
        magic, build_id, bit_count = HEADER.unpack(header)
        payload = stream.read((bit_count + 7) // 8 + 1)
    width = (bit_count + 7) // 8
    if len(payload) != width:
        raise ValueError(f"invalid bitmap payload: {path}")
    value = int.from_bytes(payload, "big")
    if value.bit_length() > bit_count:
        raise ValueError(f"bitmap has bits outside point table: {path}")
    return magic, build_id, bit_count, value


def update(args):
    magic, build_id, bit_count, current = read_bitmap(args.hits)
    if args.state.exists():
        old_magic, old_build_id, old_count, covered = read_bitmap(args.state)
        if (magic, build_id, bit_count) != (old_magic, old_build_id, old_count):
            raise ValueError("bitmap layout changed during this campaign")
    else:
        covered = 0
    new_bits = current & ~covered
    combined = covered | current
    args.state.parent.mkdir(parents=True, exist_ok=True)
    with lzma.open(args.state, "wb") as stream:
        stream.write(HEADER.pack(magic, build_id, bit_count))
        stream.write(combined.to_bytes((bit_count + 7) // 8, "big"))
    print(f"{bin(new_bits).count('1')} {bin(combined).count('1')}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("hits", type=Path)
    parser.add_argument("state", type=Path)
    args = parser.parse_args()
    update(args)


if __name__ == "__main__":
    main()
