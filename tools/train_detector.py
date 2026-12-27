"""訓練傷口定位模型並匯出手機用的格式。請在訓練用的電腦執行。用法見 tools/README.md。"""
import argparse
from pathlib import Path

SIZE = 640  # 要跟 App 的 WoundDetector.inputSide 一致
# 紅色深淺是判斷傷口的重要線索，色相只做小幅變化。
OPTIONS = {"hsv_h": 0.01, "flipud": 0.5, "degrees": 20}


def export(model, target):
    made = Path(model.export(format="onnx", opset=17, simplify=False, imgsz=SIZE))
    return made.replace(target)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("dataset", type=Path, help="prepare_dataset.py 的輸出資料夾")
    parser.add_argument("--epochs", type=int, default=150)
    parser.add_argument("--batch", type=int, default=16)
    args = parser.parse_args()

    from ultralytics import YOLO

    data = str(args.dataset / "data.yaml")
    model = YOLO("yolov8n.pt")
    model.train(
        data=data,
        epochs=args.epochs,
        imgsz=SIZE,
        batch=args.batch,
        patience=30,
        **OPTIONS,
    )
    best = YOLO(model.trainer.best)
    result = best.val(data=data, split="test")
    print(f"測試集 mAP50 {result.box.map50:.3f}，mAP50-95 {result.box.map:.3f}")
    target = Path(model.trainer.best).with_name("wound_detector.onnx")
    print("匯出完成：", export(best, target))


if __name__ == "__main__":
    main()
