"""Exercise the sample check's failure path without a flaky render."""
import contextlib
import io
import os
from pathlib import Path
import runpy
import sys
import tempfile
import unittest
from unittest.mock import patch


class SampleCheck(unittest.TestCase):
    def compare(self, change, kinds=("layers", "export")):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        cache = root / "cache"
        project = root / "Sample.bombilla"
        for kind in kinds:
            (cache / kind / "project_sample").mkdir(parents=True)
        with patch.object(sys, "argv", ["make-sample.py", "unused", str(project)]):
            check = runpy.run_path(str(Path(__file__).with_name("make-sample.py")))["check"]

        class Editor:
            headline = b"old"

            def __call__(self, tool, **args):
                if tool == "project_open":
                    return {"id": "project_sample"}
                if tool == "layer_list":
                    return {"layers": [{"name": n, "id": n, "clips": [{"id": n}]} for n in ("Title", "Wipe", "Counter")]}
                if tool == "layer_read":
                    return {"source": {"index.html": ""}}
                if tool == "layer_setParams":
                    self.headline = b"new"
                if tool == "frame_capture":
                    return {"png": self.headline}
                if tool == "media_import":
                    self.movie = Path(args["paths"][0]).read_bytes()
                    return {"added": [{"id": "movie"}]}
                if tool == "frame_captureSource":
                    return {"png": self.movie if change and args["time"] == 1.4 else b"same"}
                return {}

            def export(self, path, preset):
                Path(path).write_bytes(self.headline)

            def close(self):
                pass

        # What the check prints here is about made-up films, and would read as a real mismatch in a log.
        with patch.dict(check.__globals__, Editor=Editor), patch.dict(os.environ, BOMBILLA_CACHES=str(cache)), contextlib.redirect_stdout(io.StringIO()):
            if change:
                with self.assertRaisesRegex(SystemExit, "export changed"):
                    check()
            else:
                check()
        for kind in ("layers", "export"):
            self.assertFalse((cache / kind / "project_sample").exists())
        return root

    def test_mismatch_keeps_both_movies_and_only_the_changed_pair(self):
        root = self.compare(True)
        results, = root.glob("Sample mismatch-*")
        self.assertEqual({p.name: p.read_bytes() for p in results.iterdir()}, {
            "first.mp4": b"new", "second.mp4": b"old",
            "first-1.4s.png": b"new", "second-1.4s.png": b"old",
        })

    def test_a_missing_cache_folder_stops_the_check(self):
        with self.assertRaises(FileNotFoundError):
            self.compare(False, kinds=("layers",))

    def test_match_leaves_only_the_export(self):
        root = self.compare(False)
        self.assertEqual(set(root.iterdir()), {root / "cache", root / "Sample export.mp4"})


if __name__ == "__main__":
    unittest.main()
