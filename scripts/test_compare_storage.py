import tempfile
import unittest
from pathlib import Path

from compare_storage import compare


class StorageCheck(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.a, self.b = (Path(folder.name) / name for name in ("source", "restored"))
        self.image = Path("product-images/products/unit/photo.jpg")
        for root in (self.a, self.b):
            (root / self.image).parent.mkdir(parents=True)
            (root / self.image).write_bytes(b"original")
            (root / "dashboard-banners").mkdir()
            (root / "dashboard-banners/banner.jpg").write_bytes(b"hero")

    def test_match(self):
        self.assertEqual(compare(self.a, self.b, [1, 1, 0]), (2, 12))

    def test_equal_length_corruption(self):
        (self.b / self.image).write_bytes(b"altered!")
        with self.assertRaisesRegex(ValueError, "changed 1"):
            compare(self.a, self.b, [1, 1, 0])

    def test_moved_file(self):
        (self.b / self.image).rename(self.b / "product-images/other.jpg")
        with self.assertRaisesRegex(ValueError, "Missing 1, unexpected 1"):
            compare(self.a, self.b, [1, 1, 0])

    def test_wrong_source_counts(self):
        for expected in [(2, 1, 0), (0, 0, 0)]:
            with self.assertRaises(ValueError):
                compare(self.a, self.b, expected)

    def test_same_export(self):
        with self.assertRaises(ValueError):
            compare(self.a, self.a, [1, 1, 0])

    def test_links(self):
        file = self.b / self.image
        file.unlink()
        try:
            file.symlink_to(self.a / self.image)
        except OSError:
            self.skipTest("Cannot create symbolic links on this platform")
        with self.assertRaises(ValueError):
            compare(self.a, self.b, [1, 1, 0])
