import tempfile
import unittest
from pathlib import Path
from release_version import prepare, verify


class ReleaseVersionTests(unittest.TestCase):
    def test_initial_and_bumps(self):
        for kind, target in (("major", "1.0.0"), ("minor", "0.2.0"), ("patch", "0.1.1")):
            with self.subTest(kind=kind), tempfile.TemporaryDirectory() as d:
                root = Path(d)
                manifest = root / "build.zig.zon"
                manifest.write_text('.{\n    .version = "0.1.0",\n    .minimum_zig_version = "0.17.1",\n}\n')
                self.assertEqual(prepare(root, "initial", ""), "0.1.0")
                self.assertEqual(verify(root), "0.1.0")
                self.assertEqual(prepare(root, kind, "0.1.0"), target)
                self.assertEqual(verify(root), target)
                self.assertIn('.minimum_zig_version = "0.17.1"', manifest.read_text())

    def test_reject_stale_and_invalid(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            manifest = root / "build.zig.zon"
            manifest.write_text('.{\n    .version = "0.1.0",\n}\n')
            with self.assertRaises(ValueError):
                prepare(root, "patch", "")
            prepare(root, "initial", "")
            with self.assertRaises(ValueError):
                prepare(root, "initial", "")
            with self.assertRaises(ValueError):
                prepare(root, "patch", "0.0.9")
            (root / "RELEASE_VERSION").write_text("0.1.1\n")
            with self.assertRaises(ValueError):
                verify(root)


if __name__ == "__main__":
    unittest.main()
