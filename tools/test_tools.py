"""工具的測試：python -m unittest discover -s tools"""
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps

TOOLS = Path(__file__).parent


def run(script, *args):
    return subprocess.run(
        [sys.executable, "-X", "utf8", str(TOOLS / script), *map(str, args)],
        capture_output=True, text=True, encoding="utf-8",
    )


def photo(seed):
    """低頻的隨機圖案，壓縮後仍可辨認。"""
    noise = np.random.default_rng(seed).integers(0, 255, (8, 8, 3), dtype=np.uint8)
    return Image.fromarray(noise).resize((200, 160), Image.BICUBIC)


def save(folder, name, image, box=(50, 40, 100, 80)):
    folder.mkdir(parents=True, exist_ok=True)
    image.save(folder / f"{name}.jpg", quality=90)
    if box:
        mask = Image.new("L", image.size)
        mask.paste(255, box)
        mask.save(folder / f"{name}_mask.png")


class ToolsTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def test_prepare(self):
        raw, out = self.root / "raw", self.root / "out"
        for person in range(10):
            for i in range(3):
                save(raw / f"p{person}", f"{i}", photo(person * 10 + i))
        # p1 有一張是 p0 的鏡像，兩人要在同一份，而且只留一張。
        save(raw / "p1", "copy", ImageOps.mirror(photo(0)))
        save(raw / "p2", "nomask", photo(500), box=None)
        save(raw / "p2", "empty", photo(501), box=(0, 0, 0, 0))

        result = run("prepare_dataset.py", raw, out)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("去除重複 1 張，留下 30 張", result.stdout)
        self.assertIn("沒有遮罩", result.stdout)
        self.assertIn("遮罩是空白的", result.stdout)

        where = {}
        for path in out.glob("images/*/*.jpg"):
            where.setdefault(path.stem.split("_")[0], set()).add(path.parent.name)
        self.assertTrue(all(len(s) == 1 for s in where.values()), where)
        self.assertEqual(where["p0"], where["p1"])
        sizes = {s: len(list(out.glob(f"images/{s}/*"))) for s in ("train", "val", "test")}
        self.assertEqual(sizes, {"train": 18, "val": 6, "test": 6})

        label = next(out.glob("labels/*/p3_0.txt")).read_text().split()
        self.assertEqual([float(v) for v in label], [0, 0.375, 0.375, 0.25, 0.25])

        again = run("prepare_dataset.py", raw, out)
        self.assertNotEqual(again.returncode, 0, "不能覆蓋既有的資料夾")

    def test_evaluate(self):
        for folder, box in (("pred", (0, 0, 10, 20)), ("truth", (0, 0, 10, 10))):
            (self.root / folder).mkdir()
            mask = Image.new("L", (40, 40))
            mask.paste(255, box)
            mask.save(self.root / folder / "a.png")
        Image.new("L", (40, 40)).save(self.root / "truth" / "b.png")
        result = run("evaluate_masks.py", self.root / "pred", self.root / "truth")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("a.png\tIoU 0.500\t面積誤差 +100.0%", result.stdout)
        self.assertIn("b.png: 沒有預測結果", result.stdout)


if __name__ == "__main__":
    unittest.main()
