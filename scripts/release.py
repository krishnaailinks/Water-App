#!/usr/bin/env python3
"""Build a production release bundle for the Play Store, and prove it is the
one you meant to ship before you upload it.

    python scripts/release.py                 # build at the current version
    python scripts/release.py --bump build    # 1.0.1+2 -> 1.0.1+3, then build
    python scripts/release.py --bump patch     # 1.0.1+2 -> 1.0.2+3, then build
    python scripts/release.py --check          # preflight only, build nothing

Check the release version, HTTPS backend, public client configuration,
registered upload certificate, scanner classes and final Android bundle.
No uploads or database writes are performed.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import ipaddress
import json
import os
import re
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path
from urllib.parse import urlsplit

PACKAGE = "com.krishnaailinks.marutiwater"
LAST_PLAY_CODE = 6
UPLOAD_CERT_SHA256 = "9ce89764e56ca021fe9d4781624dfccf8106eb72a4d04c423de14d8c98905508"

REPO = Path(__file__).resolve().parent.parent
PUBSPEC = REPO / "pubspec.yaml"
APPCONFIG = REPO / "lib" / "core" / "config" / "app_config.dart"
PROD_CONFIG = REPO / "config" / "prod.json"
AAB = REPO / "build" / "app" / "outputs" / "bundle" / "prodRelease" / "app-prod-release.aab"

VERSION_RE = re.compile(r"^version:\s*(\d+)\.(\d+)\.(\d+)(?:\+(\d+))?\s*$", re.M)
APPVER_RE = re.compile(r"appVersion\s*=\s*'([^']+)'")


def die(msg: str) -> None:
    sys.exit(f"\nrelease: {msg}")


def flutter(args: list[str]) -> list[str]:
    """Resolve the flutter launcher. On Windows it is flutter.bat, which
    Python's subprocess cannot CreateProcess directly, so it is run through
    cmd /c; elsewhere the resolved path is invoked straight."""
    exe = shutil.which("flutter")
    if not exe:
        die("flutter is not on PATH")
    return (["cmd", "/c", exe, *args] if os.name == "nt" else [exe, *args])


def run(cmd: list[str], **kw) -> subprocess.CompletedProcess:
    print(f"  $ {' '.join(cmd)}")
    return subprocess.run(cmd, cwd=REPO, **kw)


# ---------------------------------------------------------------- version

def read_versions() -> tuple[str, str, bool]:
    m = VERSION_RE.search(PUBSPEC.read_text(encoding="utf-8"))
    if not m:
        die("pubspec.yaml has no 'version: X.Y.Z' line")
    has_build = m.group(4) is not None
    pub = f"{m.group(1)}.{m.group(2)}.{m.group(3)}" + (f"+{m.group(4)}" if has_build else "")
    am = APPVER_RE.search(APPCONFIG.read_text(encoding="utf-8"))
    if not am:
        die("could not find AppConfig.appVersion")
    return pub, am.group(1), has_build


def bump(current: str, kind: str) -> str:
    m = re.match(r"(\d+)\.(\d+)\.(\d+)(?:\+(\d+))?", current)
    major, minor, patch = (int(x) for x in m.groups()[:3])
    build = int(m.group(4)) if m.group(4) else 0
    if kind == "build":
        build += 1
    elif kind == "patch":
        patch, build = patch + 1, build + 1
    elif kind == "minor":
        minor, patch, build = minor + 1, 0, build + 1
    elif kind == "major":
        major, minor, patch, build = major + 1, 0, 0, build + 1
    return f"{major}.{minor}.{patch}+{build}"


def write_versions(new: str) -> None:
    PUBSPEC.write_text(
        VERSION_RE.sub(f"version: {new}", PUBSPEC.read_text(encoding="utf-8"), count=1),
        encoding="utf-8")
    APPCONFIG.write_text(
        APPVER_RE.sub(f"appVersion = '{new}'", APPCONFIG.read_text(encoding="utf-8"), count=1),
        encoding="utf-8")
    print(f"  version set to {new} in pubspec.yaml and app_config.dart")


# ---------------------------------------------------------------- preflight

def validate_configuration(cfg: dict) -> str:
    allowed = {"APP_FLAVOR", "SUPABASE_URL", "SUPABASE_ANON_KEY", "SENTRY_DSN", "SENTRY_RELEASE"}
    if not isinstance(cfg, dict) or set(cfg) - allowed or not all(isinstance(v, str) for v in cfg.values()):
        die("Use only the public client settings in config/prod.json.example.")
    if cfg.get("APP_FLAVOR") != "prod":
        die("Expected APP_FLAVOR=prod.")
    url = cfg.get("SUPABASE_URL", "")
    try:
        u = urlsplit(url)
        host = u.hostname or ""
    except ValueError:
        die("Invalid mobile API address.")
    if (u.scheme != "https" or u.netloc != host or u.path or u.query or u.fragment
            or url != "https://" + host or "." not in host
            or len(host) > 253 or not host.rsplit(".", 1)[-1].isalpha()
            or any(not re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label)
                   for label in host.split("."))
            or host.endswith((".example", ".invalid", ".localhost", ".local", ".test", ".example.com"))
            or host in {"example.com", "api.marutiwatersolution.com"}):
        die("Use the verified HTTPS origin for the mobile API, without a path or trailing slash.")
    try:
        ipaddress.ip_address(host)
    except ValueError:
        pass
    else:
        die("Use the mobile API DNS name.")
    key = cfg.get("SUPABASE_ANON_KEY", "")
    if not re.fullmatch(r"sb_publishable_[a-zA-Z0-9_-]{20,}", key):
        # Only classify the public client credential. The server verifies its signature.
        try:
            _, payload, signature = key.split(".")
            info = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
            valid = bool(signature) and info.get("role") == "anon"
        except (ValueError, TypeError, AttributeError):
            valid = False
        if not valid:
            die("A public publishable or anon client key is required. Never bundle a server credential.")
    return url


def preflight() -> tuple[str, str]:
    pub, app, has_build = read_versions()
    if pub != app or not has_build or int(pub.split("+")[1]) <= LAST_PLAY_CODE:
        die("Set the same Android version and a new build number in pubspec.yaml and AppConfig.")
    if not PROD_CONFIG.is_file():
        die("Missing config/prod.json. Restore the verified mobile backend configuration locally.")
    url = validate_configuration(json.loads(PROD_CONFIG.read_text(encoding="utf-8")))
    for f in ("dev.json", "local-dev.json"):
        dev = REPO / "config" / f
        if dev.exists() and json.loads(dev.read_text(encoding="utf-8")).get("SUPABASE_URL", "").rstrip("/") == url:
            die("Development and production must not write to the same database.")
    props = REPO / "android/key.properties"
    if not props.is_file():
        die("Missing local android/key.properties for the Play upload key.")
    data = dict(line.split("=", 1) for line in props.read_text(encoding="utf-8").splitlines()
                if "=" in line and not line.lstrip().startswith("#"))
    if not all(data.get(k, "").strip() for k in ("storeFile", "keyAlias", "storePassword", "keyPassword")):
        die("Incomplete signing configuration.")
    store = data["storeFile"].strip()
    if not any((d / store).is_file() for d in (REPO / "android/app", REPO / "android")):
        die("The registered upload keystore could not be located.")
    if not shutil.which("jarsigner") or not shutil.which("keytool"):
        die("Add the JDK bin directory to PATH.")
    print(f"Preflight passed for {PACKAGE} {pub}, mobile backend {url}.")
    return pub, url


def matches_manifest(raw: bytes, version: str) -> bool:
    """Check exact short UTF-8 fields in the AAPT2 protobuf manifest."""
    code = version.partition("+")[2]
    if not code.isdigit():
        return False
    for key, value in (("package", PACKAGE), ("versionName", version), ("versionCode", code)):
        name, data = key.encode(), value.encode()
        if len(data) > 127:
            return False
        field = bytes((0x12, len(name))) + name + bytes((0x1a, len(data))) + data
        if field not in raw:
            return False
    return True


def verify_bundle(expected_version: str, expected_url: str, bundle=None) -> bool:
    path = Path(bundle) if bundle else AAB
    if not path.is_file():
        die("Production Android bundle is missing.")
    with zipfile.ZipFile(path) as z:
        if z.testzip() is not None:
            die("Bundle checksum failed.")
        raw = z.read("base/manifest/AndroidManifest.xml")
        if not matches_manifest(raw, expected_version):
            die("Unexpected Android package or version.")
        if re.search(rb"android\.permission\.(?:READ_MEDIA_|READ_EXTERNAL_STORAGE|WRITE_EXTERNAL_STORAGE)", raw):
            die("Unexpected broad media permissions.")
        for abi in ("arm64-v8a", "armeabi-v7a", "x86_64"):
            data = z.read(f"base/lib/{abi}/libapp.so")
            if expected_url.encode() not in data:
                die(f"Unexpected backend for {abi}.")
        if any(n.endswith((".p12", ".jks", ".keystore", ".env", "key.properties")) for n in z.namelist()):
            die("A private configuration file was bundled.")
    verify = subprocess.run(["jarsigner", "-J-Duser.language=en", "-verify", str(path)],
                            capture_output=True, text=True)
    if (verify.returncode or "jar verified." not in verify.stdout.lower()
            or "unsigned entries" in verify.stdout.lower()):
        die("The upload signature is missing, invalid or incomplete.")
    cert = subprocess.check_output(["keytool", "-printcert", "-rfc", "-jarfile", str(path)])
    pems = re.findall(rb"-----BEGIN CERTIFICATE-----(.*?)-----END CERTIFICATE-----", cert, re.S)
    if not pems or hashlib.sha256(base64.b64decode(pems[0])).hexdigest() != UPLOAD_CERT_SHA256:
        die("The bundle signer differs from the registered Play upload certificate.")
    if run([sys.executable, str(REPO / "scripts/check_scanner_apk.py"), str(path)]).returncode:
        die("The packaged scanner failed verification.")
    print(f"Verified upload signature, app identity, native libraries and endpoint for {expected_version}.")
    return True


def main() -> int:
    p = argparse.ArgumentParser(
        description="Build and verify a production release bundle.",
        formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--bump", choices=("build", "patch", "minor", "major"),
                   help="raise the version in pubspec.yaml and AppConfig first")
    p.add_argument("--check", action="store_true",
                   help="run the preflight and exit; build nothing")
    p.add_argument("--no-clean", action="store_true",
                   help="skip 'flutter clean' (faster, slightly less reproducible)")
    args = p.parse_args()

    if not shutil.which("flutter"):
        die("flutter is not on PATH")

    version, url = preflight()
    if args.check:
        print("\npreflight OK. Nothing was built.")
        return 0

    if args.bump:
        version = bump(version, args.bump)
        print(f"\nbumping ({args.bump}) -> {version}")
        write_versions(version)
        r = run(flutter(["test", "test/app_version_test.dart"]))
        if r.returncode != 0:
            die("the version-sync test failed after the bump; not building")

    # build.gradle.kts sets versionName = "<flutter.versionName>+<versionCode>",
    # and versionCode defaults to 1 when pubspec has no +N. So the manifest
    # always carries base+code, which is what verify_bundle must expect.
    base, _, build = re.match(r"(\d+\.\d+\.\d+)(\+(\d+))?", version).groups()
    manifest_version = f"{base}+{build or '1'}"

    print("\nbuilding")
    if not args.no_clean:
        run(flutter(["clean"]))
    if run(flutter(["pub", "get", "--enforce-lockfile"])).returncode != 0:
        die("flutter pub get failed")

    build = run(flutter(["build", "appbundle", "--release", "--no-pub",
                         "--flavor", "prod",
                         "--dart-define-from-file=config/prod.json"]),
                capture_output=True, text=True)
    sys.stdout.write(build.stdout[-2000:] if build.stdout else "")
    if build.returncode != 0:
        sys.stderr.write(build.stderr[-2000:] if build.stderr else "")
        die("flutter build failed")

    if not verify_bundle(manifest_version, url):
        die("the built bundle failed verification -- do NOT upload it")

    print(f"\nrelease {version} ready:")
    print(f"  {AAB}")
    print("\nnext:")
    print("  1. Play Console > Internal testing > Create new release")
    print("  2. Upload the .aab above")
    print("  3. Reviewers need working credentials under")
    print("     Policy > App content > App access (the app cannot be used signed out)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
