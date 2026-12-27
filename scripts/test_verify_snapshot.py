"""Synthetic end-to-end coverage for the private export verifier."""

import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout

import snapshot_mobile
import verify_snapshot
from test_snapshot_mobile import fixture


@unittest.skipUnless(sys.platform.startswith("linux"), "Linux snapshot permissions")
class VerifyTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        self.out = self.base / "private-snapshot"
        self.out.mkdir(mode=0o700)
        self.manifest = self.out / "inventory.json"
        self.photo = self.out / "objects/product-images/folder/private.jpg"
        self.data = self.out / "data.sql"
        old = os.umask(0o077)
        try:
            with redirect_stdout(io.StringIO()):
                snapshot_mobile.collect(self.fake_run, self.out)
        finally:
            os.umask(old)
        self.meta = json.loads(self.manifest.read_text())

    def fake_run(self, *args):
        if args[:2] == ("db", "dump"):
            target = Path(args[args.index("-f") + 1])
            if target != self.data:
                target.write_text("private-sql")
                return
            data = fixture("folder/private.jpg")
            data += "COPY public.private_records (note) FROM stdin;\nprivate-row\n\\.\n"
            data += "COPY public.complaints (note) FROM stdin;\n\\.\n"
            target.write_text(data)
        else:
            self.photo.parent.mkdir(parents=True)
            self.photo.write_bytes(b"img")

    def cli(self, *args):
        result = subprocess.run(
            [sys.executable, "-I", verify_snapshot.__file__, *map(str, args)],
            capture_output=True, text=True)
        for private in ("private", "folder/", "Traceback", "inventory.json", str(self.base)):
            self.assertNotIn(private, result.stdout)
            if private != "private":
                self.assertNotIn(private, result.stderr)
        return result

    def reject(self):
        result = self.cli("--summary-only", self.out)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, "")

    def write_meta(self):
        self.manifest.write_text(json.dumps(self.meta))

    def test_matches_export_hides_other_tables_and_does_not_modify(self):
        before = {p: p.stat().st_mtime_ns for p in self.out.rglob("*")}
        run = self.cli("--summary-only", self.out)
        self.assertEqual(run.returncode, 0, run.stderr)
        report = json.loads(run.stdout)
        self.assertEqual(report["counts"]["auth.users"], 1)
        self.assertEqual(report["counts"]["public.complaints"], 0)
        self.assertNotIn("public.private_records", report["counts"])
        self.assertEqual(report["storage_bytes"], 3)
        self.assertEqual(report["buckets"], {"product-images": 1, "dashboard-banners": 0,
                                             "complaint-attachments": 0})
        self.assertEqual(before, {p: p.stat().st_mtime_ns for p in self.out.rglob("*")})

    def test_missing_inventory(self):
        self.manifest.unlink()
        self.reject()

    def test_missing_sql_even_if_unlisted(self):
        (self.out / "roles.sql").unlink()
        del self.meta["sha256"]["roles.sql"]
        self.write_meta()
        self.reject()

    def test_missing_file_even_if_unlisted(self):
        self.photo.unlink()
        del self.meta["sha256"][self.photo.relative_to(self.out).as_posix()]
        self.write_meta()
        self.reject()

    def test_same_length_corruption(self):
        self.photo.write_bytes(b"bad")
        self.reject()

    def test_wrong_record_totals(self):
        self.meta["counts"]["public.products"] += 1
        self.write_meta()
        self.reject()

    def test_malformed_counts(self):
        self.meta["counts"]["auth.users"] = True
        self.write_meta()
        self.reject()

    def test_wrong_byte_totals(self):
        self.meta["storage_bytes"] = 7
        self.write_meta()
        self.reject()

    def test_duplicate_metadata(self):
        self.manifest.write_text('{"storage_bytes":3,' + self.manifest.read_text()[1:])
        self.reject()

    def test_unlisted_files(self):
        (self.out / "private-record").write_text("x")
        self.reject()

    def test_bad_manifest_path(self):
        self.meta["sha256"]["../private-record"] = "a" * 64
        self.write_meta()
        self.reject()

    def test_incomplete_or_traversing_copy(self):
        for bad in [self.data.read_text()[:-3], fixture("../private.jpg"),
                    fixture().replace("1\n", "1\t2\n", 1)]:
            self.data.write_text(bad)
            self.meta["sha256"]["data.sql"] = snapshot_mobile.digest(self.data)
            self.write_meta()
            self.reject()

    def test_protected_permissions(self):
        self.data.chmod(0o644)
        self.reject()

    def test_file_link(self):
        external = self.photo.rename(self.base / "private.jpg")
        self.photo.symlink_to(external)
        self.reject()

    def test_directory_link(self):
        folder = self.photo.parent
        external = folder.rename(self.base / "private-folder")
        folder.symlink_to(external)
        self.reject()

    def test_root_link(self):
        link = self.base / "private-link"
        link.symlink_to(self.out)
        self.assertEqual(self.cli("--summary-only", link).returncode, 1)

    def test_malformed_args_and_unreadable_folder(self):
        self.assertEqual(self.cli("--private-path").returncode, 2)
        self.assertEqual(self.cli("--summary-only", self.base / "private-missing").returncode, 1)


if __name__ == "__main__":
    unittest.main()
