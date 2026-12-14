#!/usr/bin/env python3
"""Verify the native payload inside a signed plugin APK.

The release workflow signs every APK and then calls this checker, so a broken or
mismatched lib/<abi>/librime.so never reaches a GitHub release.

Usage: verify-apk.py <apk> <abi>
"""
import struct
import sys
import zipfile

EXPECTED_MACHINE = {"arm64-v8a": 183, "x86_64": 62}


def main(argv):
    if len(argv) != 3:
        raise SystemExit(__doc__)
    apk, abi = argv[1], argv[2]
    if abi not in EXPECTED_MACHINE:
        raise SystemExit(f"Unsupported ABI: {abi}")
    with zipfile.ZipFile(apk) as bundle:
        natives = sorted(name for name in bundle.namelist() if name.endswith(".so"))
        expected = [f"lib/{abi}/librime.so"]
        if natives != expected:
            raise SystemExit(f"Unexpected native libraries: {natives}, expected {expected}")
        header = bundle.read(expected[0])[:20]
    if header[:6] != b"\x7fELF\x02\x01":
        raise SystemExit("librime.so is not a 64-bit little-endian ELF object")
    machine, = struct.unpack("<H", header[18:20])
    if machine != EXPECTED_MACHINE[abi]:
        raise SystemExit(f"librime.so targets ELF machine {machine}, expected {EXPECTED_MACHINE[abi]}")
    print(f"Verified {apk}: lib/{abi}/librime.so is a valid {abi} ELF object")


if __name__ == "__main__":
    main(sys.argv)
