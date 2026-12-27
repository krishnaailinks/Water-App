#!/usr/bin/env python3
"""Verify reflective scanner startup in a minified Android APK or base module of a Play bundle.

    python3 scripts/check_scanner_apk.py build/app/outputs/flutter-apk/app-dev-release.apk

The manifest can keep every expected class name even when R8 removes the
constructors. Inspect the methods actually defined in each class in the APK.
This checks packaging only. A device test is still needed for camera access.
"""

import argparse
import re
import struct
import sys
import zipfile


REQUIRED = (
    "com.google.mlkit.common.internal.CommonComponentRegistrar",
    "com.google.mlkit.vision.common.internal.VisionCommonRegistrar",
    "com.google.mlkit.vision.barcode.internal.BarcodeRegistrar",
    "androidx.camera.camera2.Camera2Config$DefaultProvider",
)
PUBLIC = 0x0001
CONSTRUCTOR = 0x10000


def inspect_dex(data):
    """Yield the required class names and whether each defines public <init>()V."""
    if not data.startswith(b"dex\n") or len(data) < 112:
        raise ValueError("Invalid DEX header")

    def u32(offset):
        return struct.unpack_from("<I", data, offset)[0]

    def uleb(offset):
        value = 0
        for shift in range(0, 35, 7):
            byte = data[offset]
            offset += 1
            value |= (byte & 0x7F) << shift
            if byte < 0x80:
                return value, offset
        raise ValueError("Malformed DEX integer")

    def string(index):
        # Only ASCII descriptors and method names are compared here.
        _, start = uleb(u32(string_ids + 4 * index))
        return data[start:data.index(b"\x00", start)]

    def descriptor(index):
        return string(u32(type_ids + 4 * index))

    def has_constructor(class_index, offset):
        if not offset:
            return False
        static, offset = uleb(offset)
        instance, offset = uleb(offset)
        direct, offset = uleb(offset)
        _, offset = uleb(offset)  # virtual methods follow the direct methods
        for _ in range(2 * (static + instance)):
            _, offset = uleb(offset)  # encoded field index delta and flags
        method_index = 0
        for _ in range(direct):
            delta, offset = uleb(offset)
            flags, offset = uleb(offset)
            code, offset = uleb(offset)
            method_index += delta
            if not (code and flags & PUBLIC and flags & CONSTRUCTOR):
                continue
            owner, proto, name = struct.unpack_from(
                "<HHI", data, method_ids + 8 * method_index
            )
            if owner != class_index or string(name) != b"<init>":
                continue
            result, params = struct.unpack_from("<II", data, proto_ids + 12 * proto + 4)
            if descriptor(result) == b"V" and (not params or u32(params) == 0):
                return True
        return False

    # Standard DEX header offsets and class_def_item layout.
    string_ids, type_ids, proto_ids, method_ids = map(u32, (60, 68, 76, 92))
    count, classes = struct.unpack_from("<II", data, 96)
    targets = {("L" + name.replace(".", "/") + ";").encode(): name for name in REQUIRED}
    for index in range(count):
        offset = classes + index * 32
        class_index = u32(offset)
        name = targets.get(descriptor(class_index))
        if name is not None:
            yield name, bool(u32(offset + 4) & PUBLIC) and has_constructor(
                class_index, u32(offset + 24)
            )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk", help="Path to an APK or AAB")
    args = parser.parse_args()
    found = {}
    try:
        with zipfile.ZipFile(args.apk) as apk:
            for entry in apk.infolist():
                if re.fullmatch(r"(?:base/dex/)?classes[0-9]*\.dex", entry.filename):
                    for name, ok in inspect_dex(apk.read(entry)):
                        if name in found:
                            raise ValueError(f"Duplicate class {name}")
                        found[name] = ok
    except (OSError, zipfile.BadZipFile, ValueError, IndexError, struct.error) as exc:
        print(f"Cannot inspect {args.apk} ({exc})", file=sys.stderr)
        return 2

    for name in REQUIRED:
        if name not in found:
            print(f"FAIL  {name} is missing")
        elif not found[name]:
            print(f"FAIL  {name} lacks a public class or public no-argument constructor")
        else:
            print(f"PASS  {name} public <init>()V")
    return 0 if all(found.get(name) for name in REQUIRED) else 1


if __name__ == "__main__":
    sys.exit(main())
