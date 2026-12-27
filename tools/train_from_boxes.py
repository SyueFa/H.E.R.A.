"""用已經畫好框的照片訓練傷口定位模型，並用交叉驗證估計準確度。用法見 tools/README.md。"""
import argparse
import random
from collections import defaultdict
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps

from prepare_dataset import IMAGES, find_groups, fingerprint
from train_detector import OPTIONS, SIZE, export

APP_CONFIDENCE = 0.35  # 要跟 App 的 WoundDetector.minConfidence 一致
SAME_BOX = 0.5


def read_boxes(path):
    """回傳 N×4 的（左、上、右、下），範圍 0～1。格式不對就停下來。"""
    boxes = []
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if not line.strip():
            continue
        try:
            kind, x, y, w, h = line.split()
            x, y, w, h = map(float, (x, y, w, h))
        except ValueError:
            raise SystemExit(f"{path} 第 {number} 行格式不對：{line}")
        if int(kind) != 0 or w <= 0 or h <= 0 or not all(0 <= v <= 1 for v in (x, y, w, h)):
            raise SystemExit(f"{path} 第 {number} 行的類別或數字不對：{line}")
        boxes.append((x - w / 2, y - h / 2, x + w / 2, y + h / 2))
    return np.array(boxes).reshape(-1, 4)


def group_photos(photos, same_photo, limit=12):
    """自動找出重複照片，再加上人工列出的同一張照片，回傳每組的照片。"""
    prints = []
    for path in photos:
        image = ImageOps.exif_transpose(Image.open(path)).convert("RGB")
        prints.append((fingerprint(image), fingerprint(ImageOps.mirror(image))))
    label = find_groups(prints, limit)
    where = {p.stem: i for i, p in enumerate(photos)}
    lines = same_photo.read_text(encoding="utf-8").splitlines() if same_photo else []
    for line in lines:
        names = line.split("#")[0].split()
        unknown = [n for n in names if n not in where]
        if unknown:
            raise SystemExit(f"{same_photo} 裡找不到照片：{'、'.join(unknown)}")
        merged = {label[where[n]] for n in names}
        label = [min(merged) if g in merged else g for g in label]
    groups = defaultdict(list)
    for path, g in zip(photos, label):
        groups[g].append(path)
    return list(groups.values())


def make_folds(groups, count, seed=0):
    """同一組不拆開；檔名開頭（傷口種類）相同的平均分到每一份。"""
    order = groups[:]
    random.Random(seed).shuffle(order)
    folds = [[] for _ in range(count)]
    kinds = [defaultdict(int) for _ in range(count)]
    for group in sorted(order, key=lambda g: -len(g)):
        kind = group[0].stem.split("_")[0]
        i = min(range(count), key=lambda i: (kinds[i][kind], len(folds[i])))
        folds[i] += group
        kinds[i][kind] += len(group)
    return folds


def overlap(a, b):
    """兩組框兩兩之間的 IoU。"""
    low = np.maximum(a[:, None, :2], b[None, :, :2])
    high = np.minimum(a[:, None, 2:], b[None, :, 2:])
    both = np.prod(np.clip(high - low, 0, None), axis=2)
    size = lambda v: np.prod(v[:, 2:] - v[:, :2], axis=1)
    return both / (size(a)[:, None] + size(b)[None] - both)


def match(found, truth):
    """可信度高的先配對，每個標註只能用一次。回傳配對到的 IoU。"""
    if not len(found) or not len(truth):
        return []
    table, hits = overlap(found, truth), []
    for row in table:
        j = int(row.argmax())
        if row[j] >= SAME_BOX:
            hits.append(float(row[j]))
            table[:, j] = 0
    return hits


def report(results, confidence):
    """[results] 是（照片、標註框、預測框、可信度）。"""
    hits, truth_count, found_count, images = [], 0, 0, 0
    for _, truth, found, score in results:
        found = found[score >= confidence]
        matched = match(found, truth)
        hits += matched
        truth_count += len(truth)
        found_count += len(found)
        images += bool(matched)
    return {
        "找到的傷口": len(hits) / max(truth_count, 1),
        "框是對的": len(hits) / max(found_count, 1),
        "至少找到一個的照片": images / max(len(results), 1),
        "平均重疊": float(np.mean(hits)) if hits else 0.0,
    }


def show(title, results):
    print(f"\n{title}（{len(results)} 張）")
    for confidence in (0.15, 0.25, APP_CONFIDENCE, 0.5):
        values = report(results, confidence)
        note = "  ← App 目前的設定" if confidence == APP_CONFIDENCE else ""
        print(f"  可信度 {confidence:.2f}：" + "，".join(f"{k} {v:.0%}" for k, v in values.items()) + note)


def predict(model, photos, label_folder):
    results = []
    for path in photos:
        # NMS 門檻跟 App 的 WoundDetector.maxOverlap 一致。
        boxes = model.predict(str(path), imgsz=SIZE, conf=0.05, iou=0.5, verbose=False)[0].boxes
        results.append((
            path, read_boxes(label_folder / f"{path.stem}.txt"),
            boxes.xyxyn.cpu().numpy(), boxes.conf.cpu().numpy(),
        ))
    return results


def write_data(folder, train, val):
    folder.mkdir(parents=True)
    for name, photos in (("train", train), ("val", val)):
        text = "\n".join(p.resolve().as_posix() for p in photos)
        (folder / f"{name}.txt").write_text(text, encoding="utf-8")
    path = folder / "data.yaml"
    path.write_text(
        f"path: {folder.resolve().as_posix()}\ntrain: train.txt\nval: val.txt\nnames:\n  0: wound\n",
        encoding="utf-8",
    )
    return path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="裡面有 images 與 labels 兩個資料夾")
    parser.add_argument("output", type=Path)
    parser.add_argument("--same-photo", type=Path, help="每行列出屬於同一張照片的檔名")
    parser.add_argument("--extra-test", type=Path, help="不參與訓練、只拿來測試的另一批照片")
    parser.add_argument("--folds", type=int, default=5)
    parser.add_argument("--epochs", type=int, default=100)
    parser.add_argument("--batch", type=int, default=16)
    args = parser.parse_args()
    if args.output.exists() and any(args.output.iterdir()):
        parser.error(f"{args.output} 已經有內容，請換一個資料夾")

    def listed(folder):
        photos = sorted(p for p in (folder / "images").glob("*") if p.suffix.lower() in IMAGES)
        missing = [p.name for p in photos if not (folder / "labels" / f"{p.stem}.txt").exists()]
        if not photos or missing:
            parser.error(f"{folder} 沒有照片，或缺少標註：{'、'.join(missing)}")
        for p in photos:
            read_boxes(folder / "labels" / f"{p.stem}.txt")
        return photos

    photos = listed(args.source)
    extra = listed(args.extra_test) if args.extra_test else []
    groups = group_photos(photos, args.same_photo)
    print(f"照片 {len(photos)} 張，{len(groups)} 組（同一張照片算同一組）")
    folds = make_folds(groups, args.folds)

    from ultralytics import YOLO

    def train(name, chosen, held_out):
        data = write_data(args.output / name, chosen, held_out)
        model = YOLO("yolov8n.pt")
        # 固定訓練輪數、不看驗證成績挑模型，交叉驗證的分數才不會虛高。
        model.train(
            data=str(data), epochs=args.epochs, imgsz=SIZE, batch=args.batch,
            val=False, plots=False, verbose=False, workers=4, cache="ram",
            project=str(args.output.resolve() / "runs"), name=name, **OPTIONS,
        )
        return YOLO(model.trainer.last)

    results = []
    for i, held_out in enumerate(folds):
        kept = [p for j, fold in enumerate(folds) if j != i for p in fold]
        results += predict(train(f"fold{i}", kept, held_out), held_out, args.source / "labels")

    # 每張照片都由沒看過它的模型預測。
    show("交叉驗證", results)
    kinds = defaultdict(list)
    for r in results:
        kinds[r[0].stem.split("_")[0]].append(r)
    for kind, rows in sorted(kinds.items()):
        show(f"交叉驗證：{kind}", rows)

    final = train("final", photos, photos[:1])
    if extra:
        show("另一批照片", predict(final, extra, args.extra_test / "labels"))
    print("\n匯出完成：", export(final, args.output / "wound_detector.onnx"))


if __name__ == "__main__":
    main()
