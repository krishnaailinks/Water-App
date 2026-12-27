"""Compare two independent local exports of the mobile Storage buckets."""

import argparse
import hashlib
import os
from pathlib import Path


BUCKETS = ("product-images", "dashboard-banners", "complaint-attachments")


def inspect_export(root):
    """Return an in-memory manifest. Never log object paths or personal data."""
    result = {}
    counts = dict.fromkeys(BUCKETS, 0)
    with os.scandir(root) as entries:
        for bucket in entries:
            if bucket.name not in counts or not bucket.is_dir(follow_symlinks=False):
                raise ValueError("Unexpected file, link or bucket at export root")
    pending = [root]
    while pending:
        with os.scandir(pending.pop()) as entries:
            for entry in entries:
                path = Path(entry.path)
                if entry.is_dir(follow_symlinks=False):
                    pending.append(path)
                    continue
                if not entry.is_file(follow_symlinks=False):
                    raise ValueError("Non-regular file in export")
                key = path.relative_to(root)
                if len(key.parts) < 2 or key.parts[0] not in counts:
                    raise ValueError("Invalid bucket layout")
                h = hashlib.sha256()
                with path.open("rb") as source:
                    before = os.fstat(source.fileno())
                    for block in iter(lambda: source.read(1024 * 1024), b""):
                        h.update(block)
                    after = path.stat()
                if ((before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns) !=
                        (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns)):
                    raise ValueError("A file changed during verification")
                counts[key.parts[0]] += 1
                result[key] = (after.st_size, h.digest())
    return result, tuple(counts.values())


def compare(source, target, expected):
    if source.is_symlink() or target.is_symlink():
        raise ValueError("Export root must be a directory, not a symbolic link")
    left, right = source.resolve(strict=True), target.resolve(strict=True)
    if left.samefile(right) or left in right.parents or right in left.parents:
        raise ValueError("Use two independent exports")
    if len(expected) != len(BUCKETS) or min(expected) < 0 or sum(expected) == 0:
        raise ValueError("Expected nonempty source inventory")
    original, counts = inspect_export(left)
    restored, restored_counts = inspect_export(right)
    if counts != tuple(expected):
        raise ValueError(f"Source export does not match source counts. Found {counts}")
    missing = original.keys() - restored.keys()
    extra = restored.keys() - original.keys()
    changed = sum(original[k] != restored[k] for k in original.keys() & restored.keys())
    if missing or extra or changed or counts != restored_counts:
        raise ValueError(f"Missing {len(missing)}, unexpected {len(extra)}, changed {changed}")
    return len(original), sum(size for size, _ in original.values())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("target", type=Path)
    parser.add_argument("--counts", required=True, type=int, nargs=3,
                        metavar=("IMAGES", "BANNERS", "ATTACHMENTS"))
    args = parser.parse_args()
    try:
        count, size = compare(args.source, args.target, args.counts)
    except OSError:
        parser.exit(1, "Cannot read one or both exports. Check access and paths.\n")
    except ValueError as exc:
        parser.exit(1, f"Storage verification failed. {exc}\n")
    print(f"Matched {count} objects, {size} bytes, including paths and file contents.")


if __name__ == "__main__":
    main()
