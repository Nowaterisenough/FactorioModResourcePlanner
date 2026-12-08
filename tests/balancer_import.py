"""Verify source fidelity and reproducible generation of the fixed matrix."""

import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("matrix", ROOT / "scripts/import_balancer_matrix.py")
matrix = importlib.util.module_from_spec(spec)
spec.loader.exec_module(matrix)


class MatrixImport(unittest.TestCase):
    def test_original_entities_survive_normalization(self):
        book = matrix.read_book(matrix.BOOK)
        variants = matrix.load_matrix(book)
        originals = {b["label"]: b for b in matrix.walk(book)}
        self.assertEqual(len(variants), 104)
        for pair, layouts in variants.items():
            for layout in layouts:
                if layout["source"] == "single-splitter":
                    self.assertIn(pair, [(1, 2), (2, 1)])
                    continue
                original = originals[layout["label"]]["entities"]
                self.assertEqual(len(original), len(layout["specs"]))
                self.assertEqual(pair, (len(layout["inputs"]), len(layout["outputs"])))
                offsets = set()
                for entity, spec in zip(original, layout["specs"]):
                    offsets.add(tuple(spec[axis] + entity["position"][axis] for axis in ("x", "y")))
                    self.assertEqual(spec["direction"], (entity.get("direction", 0) + 8) % 16)
                    for key in ("type", "input_priority", "output_priority", "filter"):
                        self.assertEqual(spec.get(key), entity.get(key))
                self.assertEqual(len(offsets), 1)
        self.assertEqual(variants[32, 32][0]["area"], 864)
        self.assertNotIn((21, 11), variants)

    def test_checked_in_data_is_reproducible(self):
        with tempfile.TemporaryDirectory() as directory:
            generated = Path(directory) / "matrix.lua"
            subprocess.run([sys.executable, str(ROOT / "scripts/import_balancer_matrix.py"), "--output", str(generated)], check=True)
            self.assertEqual(generated.read_bytes(), (ROOT / "mpp/balancer_matrix.lua").read_bytes())


if __name__ == "__main__":
    unittest.main()
