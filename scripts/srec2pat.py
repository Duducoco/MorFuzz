#!/usr/bin/env python3
"""Convert S-record data to the word-addressed .pat format used by C910."""

import argparse
import sys


def read_srec(path):
    memory = {}
    with open(path, "r", encoding="ascii") as stream:
        for raw in stream:
            line = raw.strip()
            if len(line) < 4 or line[0] != "S":
                continue
            kind = line[1]
            if kind not in "123":
                continue
            address_size = {"1": 2, "2": 3, "3": 4}[kind]
            count = int(line[2:4], 16)
            address_start = 4
            address_end = address_start + address_size * 2
            address = int(line[address_start:address_end], 16)
            payload = bytes.fromhex(line[address_end:-2])
            if len(payload) != count - address_size - 1:
                raise ValueError(f"malformed S-record: {line}")
            for offset, byte in enumerate(payload):
                memory[address + offset] = byte
    return memory


def jal_x0(offset):
    if offset & 1 or not -(1 << 20) <= offset < (1 << 20):
        raise ValueError("trampoline target is outside the JAL range")
    return (
        ((offset >> 20) & 1) << 31
        | ((offset >> 1) & 0x3FF) << 21
        | ((offset >> 11) & 1) << 20
        | ((offset >> 12) & 0xFF) << 12
        | 0x6F
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", help="input S-record file")
    parser.add_argument("output", help="output .pat file")
    parser.add_argument(
        "--origin",
        type=lambda value: int(value, 0),
        default=0,
        help="byte address mapped to .pat word zero",
    )
    parser.add_argument(
        "--trampoline",
        type=lambda value: int(value, 0),
        help="place a JAL x0, target at byte address zero",
    )
    args = parser.parse_args()

    memory = read_srec(args.input)
    if args.trampoline is not None:
        instruction = jal_x0(args.trampoline)
        for index in range(4):
            memory[index] = (instruction >> (8 * index)) & 0xFF

    lines = {}
    for address, byte in memory.items():
        if address < args.origin:
            raise ValueError(
                f"address {address:#x} is below origin {args.origin:#x}"
            )
        base = address & ~0xF
        lines.setdefault(base, bytearray(16))[address - base] = byte

    with open(args.output, "w", encoding="ascii") as stream:
        for base in sorted(lines):
            offset = base - args.origin
            if offset % 4:
                raise ValueError(f"unaligned line at {base:#x}")
            words = [
                f"{int.from_bytes(lines[base][index:index + 4], 'big'):08x}"
                for index in range(0, 16, 4)
            ]
            stream.write(f"@{offset // 4:08x}  " + "  ".join(words) + "\n")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError) as error:
        print(f"srec2pat: {error}", file=sys.stderr)
        sys.exit(1)
