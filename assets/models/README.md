| 檔案 | 用途 | 來源 |
| --- | --- | --- |
| `mobile_sam_encoder.onnx`、`mobile_sam_decoder.onnx` | 切出傷口邊界 | [MobileSAM](https://github.com/ChaoningZhang/MobileSAM)，Apache-2.0，由 `tools/export_mobile_sam.py` 匯出並量化 |
| `wound_det_int8.tflite` | 找出傷口位置 | 尚未訓練。放進這個資料夾就會自動啟用 |
