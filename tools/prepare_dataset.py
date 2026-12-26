"""整理傷口照片：去除重複、依人分組、把遮罩轉成 YOLO 的框。用法見 tools/README.md。"""
import argparse
import random
import shutil
from collections import defaultdict
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps

IMAGES = {".jpg", ".jpeg", ".png", ".webp"}
SPLITS = (("train", 0.6), ("val", 0.2), ("test", 0.2))


def fingerprint(image):
    """差異雜湊，縮放與重新壓縮後幾乎不變。"""
    small = np.asarray(image.convert("L").resize((17, 16), Image.BILINEAR), dtype=int)
    return (small[:, 1:] > small[:, :-1]).ravel()


def find_groups(prints, limit):
    """把內容相同（含左右鏡像）的照片歸成一組，回傳每張照片所屬的組別。"""
    normal = np.array([p[0] for p in prints])
    mirrored = np.array([p[1] for p in prints])
    parent = list(range(len(prints)))

    def root(i):
        while parent[i] != i:
            parent[i] = parent[parent[i]]
            i = parent[i]
        return i

    for i in range(len(prints)):
        distance = np.minimum(
            (normal[i + 1 :] != normal[i]).sum(1), (mirrored[i + 1 :] != normal[i]).sum(1)
        )
        for j in np.nonzero(distance <= limit)[0]:
            parent[root(i + 1 + j)] = root(i)
    return [root(i) for i in range(len(prints))]


def split_people(people_groups, counts, seed):
    """依照片數分配，每次把整組人放進最缺照片的那一份。"""
    order = sorted(people_groups, key=lambda g: sorted(g))
    random.Random(seed).shuffle(order)
    order.sort(key=lambda g: -sum(counts[p] for p in g))
    total = sum(counts.values())
    filled = {name: 0 for name, _ in SPLITS}
    result = {}
    for group in order:
        name = max(SPLITS, key=lambda s: s[1] * total - filled[s[0]])[0]
        filled[name] += sum(counts[p] for p in group)
        result.update({p: name for p in group})
    return result


def yolo_box(mask):
    ys, xs = np.nonzero(mask)
    if len(xs) == 0:
        return None
    h, w = mask.shape
    left, right, top, bottom = xs.min(), xs.max() + 1, ys.min(), ys.max() + 1
    return (left + right) / 2 / w, (top + bottom) / 2 / h, (right - left) / w, (bottom - top) / h


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--seed", type=int, default=0)
    parser.add_argument("--limit", type=int, default=12, help="雜湊差異在 256 位元中幾個以內視為重複")
    args = parser.parse_args()
    if args.output.exists() and any(args.output.iterdir()):
        parser.error(f"{args.output} 已經有內容，請換一個資料夾")

    photos, prints, problems = [], [], []
    for path in sorted(args.source.glob("*/*")):
        if path.suffix.lower() not in IMAGES or path.stem.endswith("_mask"):
            continue
        try:
            # 手機照片的方向存在 EXIF，不轉正會跟遮罩對不起來。
            image = ImageOps.exif_transpose(Image.open(path)).convert("RGB")
        except OSError:
            problems.append((path, "無法讀取"))
            continue
        photos.append(path)
        prints.append((fingerprint(image), fingerprint(ImageOps.mirror(image))))
    if not photos:
        parser.error("找不到照片，請確認資料夾格式是 來源/每個人/照片")

    groups = find_groups(prints, args.limit)

    # 有相同照片的人要放在同一份，否則測試結果會虛高。
    linked = defaultdict(set)
    for path, group in zip(photos, groups):
        linked[group].add(path.parent.name)
    clusters = []
    for people in linked.values():
        touching = [c for c in clusters if c & people]
        clusters = [c for c in clusters if not c & people] + [set.union(people, *touching)]

    kept, seen, duplicates = [], set(), 0
    for path, group in zip(photos, groups):
        mask_path = path.with_name(path.stem + "_mask.png")
        if not mask_path.exists():
            problems.append((path, "沒有遮罩"))
            continue
        if group in seen:
            duplicates += 1
            continue
        image = ImageOps.exif_transpose(Image.open(path)).convert("RGB")
        mask = Image.open(mask_path).convert("L")
        if mask.size != image.size:
            problems.append((path, "遮罩尺寸跟照片不同"))
            continue
        box = yolo_box(np.asarray(mask) > 127)
        if box is None:
            problems.append((path, "遮罩是空白的"))
            continue
        seen.add(group)
        kept.append((path, image, mask_path, box))
    if not kept:
        parser.error("沒有可用的照片：" + "、".join(sorted({r for _, r in problems})))

    counts = defaultdict(int)
    for path, *_ in kept:
        counts[path.parent.name] += 1
    clusters = [c & counts.keys() for c in clusters if c & counts.keys()]
    split = split_people(clusters, counts, args.seed)

    total = defaultdict(int)
    for path, image, mask_path, box in kept:
        name = split[path.parent.name]
        stem = f"{path.parent.name}_{path.stem}"
        for kind in ("images", "labels", "masks"):
            (args.output / kind / name).mkdir(parents=True, exist_ok=True)
        image.save(args.output / "images" / name / f"{stem}.jpg", quality=95)
        (args.output / "labels" / name / f"{stem}.txt").write_text(
            "0 " + " ".join(f"{v:.6f}" for v in box) + "\n"
        )
        shutil.copy(mask_path, args.output / "masks" / name / f"{stem}.png")
        total[name] += 1
    (args.output / "data.yaml").write_text(
        f"path: {args.output.resolve().as_posix()}\n"
        "train: images/train\nval: images/val\ntest: images/test\nnames:\n  0: wound\n",
        encoding="utf-8",
    )

    print(f"照片 {len(photos)} 張，去除重複 {duplicates} 張，留下 {len(kept)} 張")
    for name, ratio in SPLITS:
        people = sum(1 for s in split.values() if s == name)
        print(f"  {name}: {total[name]} 張（{total[name] / len(kept):.0%}，目標 {ratio:.0%}），{people} 人")
    if any(total[name] == 0 for name, _ in SPLITS):
        print("⚠️ 有一份是空的，人數太少，無法依人分組")
    for path, reason in problems:
        print(f"⚠️ {path}: {reason}")


if __name__ == "__main__":
    main()
