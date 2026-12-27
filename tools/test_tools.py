"""工具的測試：python -m unittest discover -s tools"""
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps

TOOLS = Path(__file__).parent
sys.path.insert(0, str(TOOLS))
import train_from_boxes as boxes  # noqa: E402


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

    def test_same_photo_stays_in_one_fold(self):
        photos = []
        for i in range(20):
            kind = "cut" if i % 2 else "burn"
            save(self.root, f"{kind}_{i}", photo(i), box=None)
            photos.append(self.root / f"{kind}_{i}.jpg")
        # 自動找出鏡像；裁切過的由人工列出。
        save(self.root, "cut_copy", ImageOps.mirror(photo(1)), box=None)
        photos.append(self.root / "cut_copy.jpg")
        same = self.root / "same.txt"
        same.write_text("# 說明\nburn_0 burn_2\nburn_2 cut_3\n", encoding="utf-8")

        folds = boxes.make_folds(boxes.group_photos(photos, same), 5)
        where = {p.stem: i for i, fold in enumerate(folds) for p in fold}
        self.assertEqual(len(where), 21)
        self.assertEqual(where["cut_1"], where["cut_copy"])
        self.assertEqual(where["burn_0"], where["burn_2"])
        self.assertEqual(where["burn_0"], where["cut_3"])
        self.assertTrue(all(3 <= len(f) <= 6 for f in folds), [len(f) for f in folds])

        same.write_text("burn_0 typo\n", encoding="utf-8")
        with self.assertRaises(SystemExit):
            boxes.group_photos(photos, same)

    def test_box_report(self):
        label = self.root / "a.txt"
        label.write_text("0 0.25 0.5 0.5 1\n\n0 0.9 0.9 0.2 0.2\n")
        truth = boxes.read_boxes(label)
        np.testing.assert_allclose(truth, [[0, 0, 0.5, 1], [0.8, 0.8, 1, 1]])
        # 同一個傷口被框兩次，只能算一次找到。
        found = np.array([[0, 0, 0.5, 1], [0, 0, 0.5, 0.9], [0.8, 0.8, 1, 1]])
        score = np.array([0.9, 0.8, 0.3])
        empty = (None, truth[:1], np.zeros((0, 4)), np.zeros(0))
        values = boxes.report([(None, truth, found, score), empty], 0.35)
        self.assertAlmostEqual(values["找到的傷口"], 1 / 3)
        self.assertAlmostEqual(values["框是對的"], 1 / 2)
        self.assertAlmostEqual(values["至少找到一個的照片"], 1 / 2)

        for bad in ("0 0.5 0.5 1.2 1", "1 0.5 0.5 0.1 0.1", "0 0.5 0.5"):
            label.write_text(bad)
            with self.assertRaises(SystemExit):
                boxes.read_boxes(label)


if __name__ == "__main__":
    unittest.main()
