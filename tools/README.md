# 資料與模型工具

都在電腦上執行，不會打包進 App。需要 Python 3.10 以上：

```
pip install numpy pillow
```

## 資料夾格式

每個人一個資料夾，遮罩是同名加上 `_mask.png` 的黑白圖（白色是傷口）：

```
raw/
  p01/
    a.jpg
    a_mask.png
  p02/
    b.jpg
    b_mask.png
```

> 傷口照片是敏感資料，不要上傳到 GitHub。要放在專案裡的話，只能放 `hera-model/data/`，這個資料夾不進版控。收集前要取得當事人同意。

## 從 App 匯出照片

App 的「我的 → 實測工具 → 匯出傷口照片與範圍」會產生壓縮檔，解壓縮後：

- `raw/` 就是上面的格式，可以直接交給 `prepare_dataset.py`。多支手機的檔案可以合併在一起
- `label/` 是使用者確認過的範圍，`sam/` 與 `color/` 是兩種自動方法的結果，可以直接用 `evaluate_masks.py` 比較
- `prompt/` 與 `capture/` 是框選位置、修正點與拍攝條件

一支手機當成一個人。如果同一個人用過多支手機，請先把資料夾合併。

## 1. 整理訓練資料

```
python tools/prepare_dataset.py raw dataset
```

- 找出重複照片（包含左右鏡像），只留一張
- 依人分成訓練 60%、驗證 20%、測試 20%，同一人不會跨組；不同人之間有重複照片時會併成同一組
- 把遮罩轉成 YOLO 的框，並列出缺遮罩或遮罩是空白的照片

## 2. 訓練傷口定位模型

在訓練用的電腦執行，需要 `pip install ultralytics`（AGPL-3.0）：

```
python tools/train_detector.py dataset
```

完成後把產生的 `wound_detector.onnx` 放進 `assets/models/`，App 就會自動啟用。

> App 本身不含 Ultralytics 的程式。但 Ultralytics 主張用它訓練出來的模型也適用 AGPL-3.0，公開發布含模型的 App 前要先確認授權，或改用其他框架訓練；只要輸出格式相同，App 不用改。

### 照片已經畫好框

資料夾裡有 `images/` 與同名的 `labels/*.txt`（YOLO 格式，類別 0）時，不用先整理，直接執行：

```
python tools/train_from_boxes.py 資料夾 輸出資料夾 --same-photo same_photo.txt
```

- 先做 5 份交叉驗證，列出不同可信度門檻的成績，再用全部照片訓練並匯出 `wound_detector.onnx`
- 重複照片會自動綁在同一份。同一張照片的不同裁切不一定找得到，請用眼睛看過，列在 `--same-photo`：一行一組，檔名不含副檔名、用空格分開
- `--extra-test` 可以指定另一批不參與訓練的照片，只拿來測試

> 照片來源的授權不明時，照片與訓練出的模型都只留在電腦上測試，不要放進這個專案或公開發布。

## 3. 評估邊界準不準

把 App 或模型切出的遮罩，跟人工標註的遮罩放在兩個資料夾，檔名相同：

```
python tools/evaluate_masks.py 預測資料夾 標註資料夾
```

會列出每張的 IoU 與面積誤差，以及整體統計。
