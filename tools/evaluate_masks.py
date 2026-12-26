"""比較預測遮罩與人工標註，列出 IoU 與面積誤差。用法見 tools/README.md。"""
import argparse
import sys
from pathlib import Path

import numpy as np
from PIL import Image


def load(path):
    return np.asarray(Image.open(path).convert("L")) > 127


def compare(predicted, truth):
    """回傳 (IoU, 面積誤差比例)。面積誤差為正代表切得太大。"""
    union = (predicted | truth).sum()
    iou = (predicted & truth).sum() / union if union else 1.0
    return iou, predicted.sum() / truth.sum() - 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("predicted", type=Path)
    parser.add_argument("truth", type=Path)
    args = parser.parse_args()

    rows, skipped = [], []
    for truth_path in sorted(args.truth.glob("*.png")):
        path = args.predicted / truth_path.name
        if not path.exists():
            skipped.append((truth_path.name, "沒有預測結果"))
            continue
        predicted, truth = load(path), load(truth_path)
        if predicted.shape != truth.shape:
            skipped.append((truth_path.name, "尺寸不同"))
        elif not truth.any():
            skipped.append((truth_path.name, "標註是空白的"))
        else:
            rows.append((truth_path.name, *compare(predicted, truth)))
    for name, iou, error in sorted(rows, key=lambda r: r[1]):
        print(f"{name}\tIoU {iou:.3f}\t面積誤差 {error:+.1%}")
    for name, reason in skipped:
        print(f"⚠️ {name}: {reason}")
    if not rows:
        sys.exit("沒有可以比較的遮罩")

    iou = np.array([r[1] for r in rows])
    error = np.array([r[2] for r in rows])
    print(f"\n共 {len(rows)} 張，略過 {len(skipped)} 張")
    print(f"IoU：平均 {iou.mean():.3f}，中位數 {np.median(iou):.3f}，最差 {iou.min():.3f}")
    print(f"面積誤差：平均 {error.mean():+.1%}，絕對值中位數 {np.median(abs(error)):.1%}")


if __name__ == "__main__":
    main()
