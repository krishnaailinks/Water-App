"""Read-only Linux verifier for snapshot_mobile.py. Use on a quiescent copy.

Run with python3 -I verify_snapshot.py --summary-only SNAPSHOT_DIRECTORY.
This checks local consistency, not authenticity or the success of a restore.
Only known aggregate counts are reported. No SQL is executed.
"""

import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import sys

BUCKETS = ("product-images", "dashboard-banners", "complaint-attachments")
SQL = {"data.sql", "schema.sql", "roles.sql"}
REQUIRED = {"auth.users", "auth.identities", "storage.objects", "storage.buckets",
            "public.profiles", "public.product_images", "public.products",
            "public.product_qr_labels", "public.unit_registrations", "public.warranty_claims"}
REPORT = REQUIRED | {"public.scan_events", "public.complaints", "public.complaint_messages",
                     "public.complaint_attachments", "public.dashboard_banners",
                     "public.audit_log", "public.business_settings", "public.unit_services",
                     "public.product_label_sequences", "public.replacement_reminders"}


class Invalid(ValueError):
    """Messages must be constant because the CLI shows them to the operator."""


def check(condition, message):
    if not condition:
        raise Invalid(message)


def unique_dict(pairs):
    result = dict(pairs)
    check(len(result) == len(pairs), "Duplicate metadata key.")
    return result


def check_number(value):
    check(type(value) is int and value >= 0, "Invalid count in export.")


def parse_inventory(stream):
    meta = json.load(stream, object_pairs_hook=unique_dict)
    check(isinstance(meta, dict) and set(meta) == {
        "snapshot_completed_utc", "counts", "storage_bytes", "sha256"
    }, "Incomplete inventory.")
    completed = datetime.datetime.fromisoformat(meta["snapshot_completed_utc"])
    check(completed.utcoffset() == datetime.timedelta(), "Invalid completion time.")
    check_number(meta["storage_bytes"])
    check(isinstance(meta["counts"], dict) and isinstance(meta["sha256"], dict), "Invalid inventory.")
    for n in meta["counts"].values():
        check_number(n)
    for digest in meta["sha256"].values():
        check(re.fullmatch(r"[0-9a-f]{64}", digest), "Invalid file digest.")
    return meta


def parse_data(stream):
    counts, sizes = {}, {}
    table = None
    for raw in stream:
        line = raw.decode("utf-8").rstrip("\r\n")
        if table is None:
            if not line.startswith("COPY "):
                continue
            match = re.fullmatch(r"COPY ([^ ]+) \((.+)\) FROM stdin;", line)
            check(match, "Unsupported COPY format.")
            table = match[1].replace('"', '')
            columns = [c.strip().strip('"') for c in match[2].split(",")]
            check(all(columns) and len(columns) == len(set(columns)), "Invalid COPY columns.")
            counts.setdefault(table, 0)
        elif line == r"\.":
            table = None
        else:
            fields = line.split("\t")
            check(len(fields) == len(columns), "Incomplete COPY row.")
            counts[table] += 1
            if table != "storage.objects":
                continue
            row = dict(zip(columns, fields))
            bucket, name = row["bucket_id"], row["name"]
            check(bucket in BUCKETS and "\\" not in name and all(
                part not in ("", ".", "..") for part in name.split("/")), "Invalid object key.")
            key = "objects/" + bucket + "/" + name
            check(key not in sizes, "Duplicate object key.")
            info = json.loads(row["metadata"].replace("\\\\", "\\"), object_pairs_hook=unique_dict)
            size = info["size"]
            if isinstance(size, str) and size.isdecimal():
                size = int(size)
            check_number(size)
            sizes[key] = size
    check(table is None, "Incomplete COPY block.")
    check(all(counts.get(t, 0) > 0 for t in REQUIRED), "Missing required table data.")
    return counts, sizes


def check_private(info):
    check(info.st_uid == os.geteuid() and not (info.st_mode & 0o077),
          "Snapshot permissions are not private.")


def fail_walk(error):
    raise error


def verify(directory):
    root = Path(directory).absolute()
    check(root.resolve(strict=True) == root and root.is_dir(), "Invalid snapshot directory.")
    check_private(root.stat())
    meta, counts, sizes = None, None, None
    digests, objects = {}, {}
    # Enumerate actual entries, never open a path supplied by the inventory or SQL.
    for folder, dirs, files, fd in os.fwalk(root, onerror=fail_walk, follow_symlinks=False):
        check_private(os.fstat(fd))
        rel = Path(folder).relative_to(root)
        for name in dirs:
            check(stat.S_ISDIR(os.stat(name, dir_fd=fd, follow_symlinks=False).st_mode),
                  "Linked directory in snapshot.")
            parts = (rel / name).parts
            check(parts[0] == "objects" and (len(parts) == 1 or parts[1] in BUCKETS),
                  "Unexpected directory.")
        for name in files:
            path = (rel / name).as_posix()
            info = os.stat(name, dir_fd=fd, follow_symlinks=False)
            check(stat.S_ISREG(info.st_mode) and info.st_nlink == 1, "Linked or nonregular file.")
            check_private(info)
            with os.fdopen(os.open(name, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW,
                                   dir_fd=fd), "rb") as stream:
                check(os.path.samestat(info, os.fstat(stream.fileno())), "File changed.")
                if path == "inventory.json":
                    meta = parse_inventory(stream)
                else:
                    if path in SQL:
                        check(info.st_size > 0, "Empty SQL file.")
                    else:
                        check(path.startswith("objects/"), "Unexpected file.")
                        objects[path] = info.st_size
                    if path == "data.sql":
                        counts, sizes = parse_data(stream)
                        stream.seek(0)
                    digests[path] = hashlib.file_digest(stream, "sha256").hexdigest()
                after = os.fstat(stream.fileno())
                check(info.st_ctime_ns == after.st_ctime_ns, "File changed during verification.")
    check(meta is not None and SQL.issubset(digests), "Incomplete snapshot.")
    check(digests == meta["sha256"], "File coverage or checksum mismatch.")
    check(counts == meta["counts"], "Record count mismatch.")
    check(sizes == objects and sum(objects.values()) == meta["storage_bytes"], "Storage mismatch.")
    return {"counts": {t: counts[t] for t in REPORT if t in counts},
            "buckets": {b: sum(p.startswith("objects/" + b + "/") for p in objects) for b in BUCKETS},
            "storage_bytes": sum(objects.values())}


def main(args):
    if len(args) != 2 or args[0] != "--summary-only":
        print("Usage: verify_snapshot.py --summary-only SNAPSHOT_DIRECTORY", file=sys.stderr)
        return 2
    try:
        result = verify(args[1])
    except Invalid as error:
        print(str(error), file=sys.stderr)
        return 1
    except (OSError, ValueError, TypeError, KeyError, RuntimeError, OverflowError):
        print("Unreadable or malformed snapshot.", file=sys.stderr)
        return 1
    print(json.dumps(result, sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
