"""匯出 MobileSAM（Apache-2.0）給 App 使用。

準備：git clone https://github.com/ChaoningZhang/MobileSAM.git
      pip install torch torchvision timm onnx onnxruntime opencv-python-headless
執行：python tools/export_mobile_sam.py <MobileSAM 資料夾> assets/models
"""
import os
import sys
import tempfile

import torch
from onnxruntime.quantization import QuantType, quantize_dynamic

REPO, OUT = sys.argv[1], sys.argv[2]
sys.path.insert(0, REPO)
from mobile_sam import sam_model_registry  # noqa: E402

sam = sam_model_registry["vit_t"](checkpoint=None)
sam.load_state_dict(
    torch.load(REPO + "/weights/mobile_sam.pt", map_location="cpu", weights_only=True)
)
sam.eval()


class Encoder(torch.nn.Module):
    """輸入 1x3x1024x1024、0~255 的 RGB；影像靠左上，其餘補零。"""

    def __init__(self):
        super().__init__()
        self.encoder = sam.image_encoder
        self.register_buffer("mean", sam.pixel_mean[None])
        self.register_buffer("std", sam.pixel_std[None])

    def forward(self, image):
        return self.encoder((image - self.mean) / self.std)


class Decoder(torch.nn.Module):
    """座標以 1024 影像為準。標籤：1 傷口、0 不是傷口、2/3 框的左上/右下。"""

    def __init__(self):
        super().__init__()
        self.prompt = sam.prompt_encoder
        self.decoder = sam.mask_decoder

    def forward(self, embedding, points, labels):
        p = self.prompt
        prompt = p.pe_layer._pe_encoding((points + 0.5) / 1024)
        label = labels.unsqueeze(-1)
        for i in range(4):
            prompt = prompt + p.point_embeddings[i].weight * (label == i)
        dense = p.no_mask_embed.weight.reshape(1, -1, 1, 1).expand(1, -1, 64, 64)
        masks, _ = self.decoder.predict_masks(
            image_embeddings=embedding,
            image_pe=p.get_dense_pe(),
            sparse_prompt_embeddings=prompt,
            dense_prompt_embeddings=dense,
        )
        return masks[:, :1]


encoder, decoder = Encoder(), Decoder()
image = torch.rand(1, 3, 1024, 1024) * 255
points = torch.tensor([[[100.0, 100.0], [500.0, 500.0]]])
labels = torch.tensor([[2.0, 3.0]])
with torch.no_grad(), tempfile.TemporaryDirectory() as tmp:
    embedding = encoder(image)
    torch.onnx.export(
        encoder, (image,), tmp + "/encoder.onnx",
        input_names=["image"], output_names=["embedding"],
        opset_version=17, dynamo=False,
    )
    torch.onnx.export(
        decoder, (embedding, points, labels), tmp + "/decoder.onnx",
        input_names=["embedding", "points", "labels"], output_names=["mask"],
        dynamic_axes={"points": {1: "n"}, "labels": {1: "n"}},
        opset_version=17, dynamo=False,
    )
    for name in ("encoder", "decoder"):
        quantize_dynamic(
            f"{tmp}/{name}.onnx",
            os.path.join(OUT, f"mobile_sam_{name}.onnx"),
            weight_type=QuantType.QUInt8,
            op_types_to_quantize=["MatMul", "Gemm"],
        )
