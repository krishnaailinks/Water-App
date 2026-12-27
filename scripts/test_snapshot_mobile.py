"""Offline export tests using synthetic PostgreSQL COPY output."""

import io
import json
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

from snapshot_mobile import REQUIRED, collect, inventory


def fixture(name="catalogue/one.jpg"):
    data = ""
    for table in sorted(REQUIRED - {"storage.objects"}):
        data += 'COPY "' + table.replace(".", '"."') + '" (id) FROM stdin;\n1\n\\.\n'
    data += 'COPY "storage"."objects" ("name", "bucket_id", "metadata") FROM stdin;\n'
    data += name + '\tproduct-images\t{"size":3}\n'
    return data + "\\.\n"


class SnapshotTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.out = Path(directory.name)
        self.file = self.out / "data.sql"

    def test_truncation_and_missing_users(self):
        for text in [fixture()[:-3], fixture().replace('"auth"."users"', '"public"."other"')]:
            self.file.write_text(text)
            with self.assertRaises(ValueError):
                inventory(self.file)

    def test_unexpected_paths(self):
        for name in ["../a.jpg", "a/../b", "/abs", "a//b", ""]:
            self.file.write_text(fixture(name))
            with self.assertRaises(ValueError):
                inventory(self.file)

    def fake_run(self, *args):
        if args[:2] == ("db", "dump"):
            out = Path(args[args.index("-f") + 1])
            out.write_text(fixture() if out == self.file else "SQL")
        else:
            self.assertEqual(args[:2], ("storage", "cp"))
            self.assertEqual(args[-2], "ss:///product-images/")
            image = Path(args[-1]) / "catalogue" / "one.jpg"
            image.parent.mkdir(parents=True)
            image.write_bytes(self.payload)

    def test_export_with_empty_bucket_and_hidden_names(self):
        self.payload = b"img"
        output = io.StringIO()
        with redirect_stdout(output):
            collect(self.fake_run, self.out)
        summary = json.loads((self.out / "inventory.json").read_text())
        self.assertEqual(summary["storage_bytes"], 3)
        self.assertEqual(summary["counts"]["auth.users"], 1)
        self.assertEqual(len(summary["sha256"]), 4)
        self.assertNotIn("one.jpg", output.getvalue())

    def test_incomplete_object(self):
        self.payload = b"i"
        with redirect_stdout(io.StringIO()), self.assertRaises(ValueError):
            collect(self.fake_run, self.out)
        self.assertFalse((self.out / "inventory.json").exists())
