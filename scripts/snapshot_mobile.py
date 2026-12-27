"""Collect a private Maruti migration snapshot from a Linux Docker host.

Use a personal terminal, a dedicated host login and an encrypted private disk.
This is an export only. No database restore or deployment is performed.
"""
import datetime
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request

VERSION = "3.8.0"
RELEASES = {
    "x86_64": ("amd64", "2400039a779e802bd6b347e153162b6bc22e9961d160e3fabe14d032a9dffc96"),
    "aarch64": ("arm64", "d2486d8b98861b051b54a68f6e8dfa79248d30eb3cf4902f6e980749324abe90"),
}
BUCKETS = ("product-images", "dashboard-banners", "complaint-attachments")
REQUIRED = {"auth.users", "auth.identities", "storage.objects", "storage.buckets",
            "public.profiles", "public.product_images", "public.products",
            "public.product_qr_labels", "public.unit_registrations", "public.warranty_claims"}


class CheckFailed(ValueError):
    pass


def require(ok, message):
    if not ok:
        raise CheckFailed(message)


def digest(path):
    value = hashlib.sha256()
    with path.open("rb") as src:
        for block in iter(lambda: src.read(1024 * 1024), b""):
            value.update(block)
    return value.hexdigest()


def get_cli(temp):
    require(platform.system() == "Linux" and platform.machine() in RELEASES,
            "Run this helper on the Linux server.")
    arch, wanted = RELEASES[platform.machine()]
    archive = temp / "cli.tar.gz"
    url = f"https://github.com/supabase/cli/releases/download/v{VERSION}/supabase_{VERSION}_linux_{arch}.tar.gz"
    with urllib.request.urlopen(url, timeout=90) as response, archive.open("xb") as dest:
        shutil.copyfileobj(response, dest)
    require(digest(archive) == wanted, "The Supabase CLI archive did not match its release digest.")
    cli = temp / "supabase-cli"
    with tarfile.open(archive, "r:gz") as tar:
        binary = next((m for m in tar if m.isfile() and Path(m.name).name == "supabase"), None)
        require(binary is not None, "Missing CLI executable.")
        with tar.extractfile(binary) as src, cli.open("xb") as dest:
            shutil.copyfileobj(src, dest)
    cli.chmod(0o700)
    return cli


def inventory(data):
    # Count COPY rows without logging data, account names, passwords or filenames.
    counts, objects = {}, {}
    table = None
    with data.open(encoding="utf-8") as stream:
        for line in stream:
            if table is None:
                if not line.startswith("COPY "):
                    continue
                header = re.fullmatch(r'COPY ([^ ]+) \((.+)\) FROM stdin;', line.strip())
                require(header, "Unsupported COPY format.")
                table = header[1].replace('"', '')
                columns = [x.strip().strip('"') for x in header[2].split(",")]
                counts.setdefault(table, 0)
            elif line.rstrip("\r\n") == r"\.":
                table = None
            else:
                counts[table] += 1
                if table != "storage.objects":
                    continue
                fields = line.rstrip("\r\n").split("\t")
                require(len(columns) == len(fields), "Invalid Storage row.")
                row = dict(zip(columns, fields))
                bucket, name = row["bucket_id"], row["name"]
                require(bucket in BUCKETS and "\\" not in name and not any(
                    part in ("", ".", "..") for part in name.split("/")), "Unexpected object path.")
                key = bucket + "/" + name
                require(key not in objects, "Duplicate object.")
                size = int(json.loads(row["metadata"].replace("\\\\", "\\"))["size"])
                require(size >= 0, "Invalid object size.")
                objects[key] = size
    require(table is None, "Incomplete COPY block.")
    require(all(counts.get(t, 0) > 0 for t in REQUIRED), "Missing required Maruti data or Auth export.")
    return counts, objects


def verify_files(directory, expected):
    found = {}
    for f in directory.rglob("*"):
        require(not f.is_symlink(), "Unexpected symbolic link.")
        if f.is_file():
            found[f.relative_to(directory).as_posix()] = f.stat().st_size
    require(found == expected, "Storage path or byte count mismatch. Keep this snapshot isolated.")


def collect(run, out):
    for file, flags in [
        ("roles.sql", ["--role-only"]),
        ("schema.sql", []),
        ("data.sql", ["--data-only", "--use-copy", "-x", "storage.buckets_vectors",
                      "-x", "storage.vector_indexes", "-x", "storage.buckets_analytics"]),
    ]:
        print(f"Exporting {file}", flush=True)
        path = out / file
        run("db", "dump", *flags, "-f", str(path))
        require(path.is_file() and path.stat().st_size > 0, "An export file is empty.")
    counts, objects = inventory(out / "data.sql")
    directory = out / "objects"
    directory.mkdir(mode=0o700)
    for bucket in BUCKETS:
        n = sum(key.startswith(bucket + "/") for key in objects)
        print(f"Copying {n} files from {bucket}", flush=True)
        if n:
            run("storage", "cp", "--experimental", "--recursive",
                "ss:///" + bucket + "/", str(directory / bucket))
    verify_files(directory, objects)
    files = [out / name for name in ("roles.sql", "schema.sql", "data.sql")]
    files.extend(directory / name for name in sorted(objects))
    report = {"snapshot_completed_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(),
              "counts": counts, "storage_bytes": sum(objects.values()),
              "sha256": {f.relative_to(out).as_posix(): digest(f) for f in files}}
    with (out / "inventory.json").open("x") as dest:
        json.dump(report, dest, indent=2)
    print(f"Captured {counts['auth.users']} accounts and {len(objects)} objects. A test restore is still required.")


def main():
    require(len(sys.argv) == 2 and re.fullmatch("[a-z]{20}", sys.argv[1]), "Pass the source project reference.")
    require(sys.stdin.isatty() and sys.stdout.isatty(), "Run interactively in your private server terminal.")
    ref = sys.argv[1]
    os.umask(0o077)
    require(shutil.which("docker") and subprocess.run(
        ["docker", "info"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
    ).returncode == 0, "Docker is unavailable for this login.")
    home = Path.home()
    root = home / "maruti-private"
    root.mkdir(mode=0o700, exist_ok=True)
    require(not root.is_symlink() and root.stat().st_uid == os.geteuid() and not root.stat().st_mode & 0o077,
            "Use a private, owner-only backup directory.")
    require(not any((p / ".git").exists() for p in (root, *root.parents)), "Backups must be outside Git.")
    stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    token_name = "Maruti-export-" + stamp
    out = Path(tempfile.mkdtemp(prefix=stamp + "-", dir=root))
    print("Private location:", out, flush=True)
    with tempfile.TemporaryDirectory(dir=root) as scratch:
        temp = Path(scratch)
        cli = get_cli(temp)
        (temp / "supabase").mkdir()
        (temp / "supabase" / "config.toml").write_text(
            'project_id = "maruti-export"\n[db]\nmajor_version = 17\n')
        env = {"PATH": "/usr/local/bin:/usr/bin:/bin", "HOME": str(temp),
               "SUPABASE_HOME": str(temp / ".supabase"), "LANG": "C.UTF-8",
               "XDG_CONFIG_HOME": str(temp / ".config"), "NO_COLOR": "1"}
        print("Open the Supabase login link privately. Enter the code only here.")
        print("Do not reset your password. Revoke the export token after this attempt:", token_name, flush=True)
        try:
            subprocess.run([str(cli), "login", "--no-browser", "--name", token_name],
                           env=env, cwd=temp, check=True)

            def run(*args):
                # The Storage CLI prints file paths. Do not include those in terminal or remote logs.
                result = subprocess.run([str(cli), *args, "--remote=" + ref], cwd=temp, env=env,
                                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                        stdin=subprocess.DEVNULL, timeout=1500)
                require(result.returncode == 0, "Supabase export failed. No restore was attempted.")
            collect(run, out)
        finally:
            print("Revoke only", token_name, "at https://supabase.com/dashboard/account/tokens")


if __name__ == "__main__":
    try:
        main()
    except (OSError, KeyError, tarfile.TarError, subprocess.SubprocessError, ValueError) as error:
        if isinstance(error, CheckFailed):
            print(str(error), file=sys.stderr)
        sys.exit("Stopped. Any partial files must remain private and must not be used for a restore.")
