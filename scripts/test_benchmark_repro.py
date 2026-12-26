"""Regression tests for the package prefetch and fixed benchmark runners."""
import importlib.util
import io
from pathlib import Path
import tarfile
import tempfile
import unittest
from unittest.mock import patch

import fetch_spindle

ROOT = Path(__file__).resolve().parents[1]


def load_script(name, path):
    spec = importlib.util.spec_from_file_location(name, ROOT / path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


paired = load_script("paired_run", "docs/benchmarks/spindle-epoch/paired-run.py")
background = load_script("background_paired", "docs/benchmarks/spindle-adaptive/background-paired.py")


class TestArchive(unittest.TestCase):
    def make_archive(self, path, names):
        with tarfile.open(path, "w:gz") as archive:
            for name, kind in names:
                entry = tarfile.TarInfo(name)
                entry.type = kind
                if kind == tarfile.REGTYPE:
                    entry.size = 3
                    archive.addfile(entry, io.BytesIO(b"abc"))
                else:
                    entry.linkname = "../outside"
                    archive.addfile(entry)

    def test_flatten(self):
        with tempfile.TemporaryDirectory() as tmp:
            archive = Path(tmp) / "input.tgz"
            target = Path(tmp) / "output.tgz"
            self.make_archive(archive, [("root/src/file", tarfile.REGTYPE)])
            fetch_spindle.flatten(archive, target)
            with tarfile.open(target) as out:
                self.assertEqual(out.extractfile("src/file").read(), b"abc")

    def test_reject_unsafe_entries(self):
        for names in [
            [("root/../outside", tarfile.REGTYPE)],
            [("/absolute", tarfile.REGTYPE)],
            [("root/link", tarfile.SYMTYPE)],
            [("root/hardlink", tarfile.LNKTYPE)],
            [("root/a", tarfile.REGTYPE), ("other/b", tarfile.REGTYPE)],
        ]:
            with self.subTest(names=names), tempfile.TemporaryDirectory() as tmp:
                archive = Path(tmp) / "input.tgz"
                target = Path(tmp) / "output.tgz"
                self.make_archive(archive, names)
                with self.assertRaises(ValueError):
                    fetch_spindle.flatten(archive, target)
                self.assertFalse(target.exists())


class TestOutput(unittest.TestCase):
    def test_numeric_fields(self):
        text = "checksum=42 nanos=13.5 gc=epoch batches=8 nope=garbage"
        self.assertEqual(paired.fields(text), {"checksum": 42, "nanos": 13.5, "batches": 8})
        self.assertEqual(background.parse_values(text), {"checksum": 42, "batches": 8})

    def test_arbitrary_executable_rejected(self):
        with self.assertRaises(ValueError):
            paired.run("/tmp/not-a-benchmark", "short_lived", 4)
        with self.assertRaises(ValueError):
            paired.run("./workloads-repo", "--unexpected", 4)
        with self.assertRaises(ValueError):
            background.compare([("base", "/tmp/not-a-benchmark")], 1, io.StringIO())

    def test_paired_checksums(self):
        output = io.StringIO()
        with patch.object(paired, "run", return_value={"checksum": 3, "reclaimed": 4, "nanos": 10, "wall_ns": 20}):
            paired.run_experiment(("short_lived",), [("base", "./workloads-repo", 4), ("adaptive", "./workloads-adaptive", 4)], 1, 1, output)
        self.assertIn('"checksum": 3', output.getvalue())
        with patch.object(paired, "run", side_effect=[
            {"checksum": 3, "nanos": 10, "wall_ns": 20},
            {"checksum": 4, "nanos": 10, "wall_ns": 20},
        ]):
            with self.assertRaises(RuntimeError):
                paired.run_experiment(("short_lived",), [("base", "./workloads-repo", 4), ("adaptive", "./workloads-adaptive", 4)], 1, 1, io.StringIO())



if __name__ == "__main__":
    unittest.main()
