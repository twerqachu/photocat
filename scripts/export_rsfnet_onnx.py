#!/usr/bin/env python3
"""Export official Vicky0522/RSFNet PPR10K map checkpoints to self-contained ONNX."""
from __future__ import annotations

import os
import time
from pathlib import Path
from typing import Dict, List

import numpy as np
import onnx
import onnxruntime as ort
import torch
import torch.nn as nn
import torch.nn.functional as F


class ConvModule(nn.Module):
    def __init__(
        self,
        in_ch: int,
        out_ch: int,
        kernel_size: int,
        stride: int = 1,
        padding: int = 0,
        norm_type: str | None = None,
        activation: str | None = None,
        bias: bool = True,
    ):
        super().__init__()
        self.conv = nn.Conv2d(in_ch, out_ch, kernel_size, stride=stride, padding=padding, bias=bias)
        self.gn = nn.GroupNorm(32, out_ch) if norm_type == "GN" else None
        self.activate = nn.ReLU(inplace=True) if activation == "relu" else None

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        x = self.conv(x)
        if self.gn is not None:
            x = self.gn(x)
        if self.activate is not None:
            x = self.activate(x)
        return x


class BasicBlock(nn.Module):
    expansion = 1

    def __init__(self, inplanes: int, planes: int, stride: int = 1, downsample: nn.Module | None = None):
        super().__init__()
        self.conv1 = nn.Conv2d(inplanes, planes, 3, stride=stride, padding=1, bias=False)
        self.bn1 = nn.BatchNorm2d(planes)
        self.conv2 = nn.Conv2d(planes, planes, 3, stride=1, padding=1, bias=False)
        self.bn2 = nn.BatchNorm2d(planes)
        self.relu = nn.ReLU(inplace=True)
        self.downsample = downsample

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        identity = x
        out = self.relu(self.bn1(self.conv1(x)))
        out = self.bn2(self.conv2(out))
        if self.downsample is not None:
            identity = self.downsample(x)
        return self.relu(out + identity)


def make_res_layer(inplanes: int, planes: int, blocks: int, stride: int) -> nn.Sequential:
    downsample = None
    if stride != 1 or inplanes != planes:
        downsample = nn.Sequential(
            nn.Conv2d(inplanes, planes, kernel_size=1, stride=stride, bias=False),
            nn.BatchNorm2d(planes),
        )
    layers = [BasicBlock(inplanes, planes, stride=stride, downsample=downsample)]
    for _ in range(1, blocks):
        layers.append(BasicBlock(planes, planes, stride=1))
    return nn.Sequential(*layers)


class ResNet18(nn.Module):
    def __init__(self):
        super().__init__()
        self.conv1 = nn.Conv2d(3, 64, kernel_size=7, stride=2, padding=3, bias=False)
        self.bn1 = nn.BatchNorm2d(64)
        self.relu = nn.ReLU(inplace=True)
        self.maxpool = nn.MaxPool2d(kernel_size=3, stride=2, padding=1)
        self.layer1 = make_res_layer(64, 64, 2, stride=1)
        self.layer2 = make_res_layer(64, 128, 2, stride=2)
        self.layer3 = make_res_layer(128, 256, 2, stride=2)
        self.layer4 = make_res_layer(256, 512, 2, stride=2)

    def forward(self, x: torch.Tensor) -> List[torch.Tensor]:
        x = self.maxpool(self.relu(self.bn1(self.conv1(x))))
        c2 = self.layer1(x)
        c3 = self.layer2(c2)
        c4 = self.layer3(c3)
        c5 = self.layer4(c4)
        return [c2, c3, c4, c5]


class FPN(nn.Module):
    def __init__(self, in_channels: List[int], out_channels: int):
        super().__init__()
        self.lateral_convs = nn.ModuleList(
            [ConvModule(ch, out_channels, 1, bias=True) for ch in in_channels]
        )
        self.fpn_convs = nn.ModuleList(
            [ConvModule(out_channels, out_channels, 3, padding=1, bias=True) for _ in in_channels]
        )

    def forward(self, inputs: List[torch.Tensor]) -> List[torch.Tensor]:
        laterals = [conv(x) for conv, x in zip(self.lateral_convs, inputs)]
        for i in range(len(laterals) - 1, 0, -1):
            laterals[i - 1] = laterals[i - 1] + F.interpolate(
                laterals[i], size=laterals[i - 1].shape[-2:], mode="nearest"
            )
        return [conv(lat) for conv, lat in zip(self.fpn_convs, laterals)]


class SegRecolorHead(nn.Module):
    def __init__(
        self,
        num_segs: int,
        param_channels: int,
        in_channels: int = 256,
        seg_feat_channels: int = 256,
        stacked_convs: int = 4,
        cate_down_scale: int = 1,
        use_feature_mean: bool = False,
    ):
        super().__init__()
        self.num_segs = num_segs
        self.param_channels = param_channels
        self.cate_down_scale = cate_down_scale
        self.use_feature_mean = use_feature_mean

        self.mask_convs = nn.ModuleList()
        self.param_convs = nn.ModuleList()
        pool_sizes = [4, 2] + [2] * (stacked_convs - 2)
        up_size = 1
        for ps in pool_sizes:
            up_size *= ps

        for i in range(stacked_convs):
            chn = in_channels if i == 0 else seg_feat_channels
            self.mask_convs.append(
                ConvModule(chn, seg_feat_channels, 3, stride=1, padding=1, norm_type="GN", activation="relu", bias=False)
            )
            if not use_feature_mean:
                if i == 0:
                    self.param_convs.append(nn.Upsample(size=up_size, mode="bilinear", align_corners=True))
                self.param_convs.append(
                    ConvModule(chn, seg_feat_channels, 3, stride=1, padding=1, norm_type="GN", activation="relu", bias=False)
                )
                self.param_convs.append(nn.AvgPool2d(pool_sizes[i], pool_sizes[i]))
            else:
                self.param_convs.append(
                    ConvModule(chn, seg_feat_channels, 1, stride=1, padding=0, norm_type="GN", activation="relu", bias=False)
                )

        self.recolor_mask = nn.Sequential(
            nn.Conv2d(seg_feat_channels, num_segs, 1),
            nn.Sigmoid(),
        )
        self.recolor_param = nn.Conv2d(seg_feat_channels, param_channels, 1)

    def forward(self, feats: List[torch.Tensor]):
        h0, w0 = feats[0].shape[-2:]
        if self.cate_down_scale == 1:
            new_size = (h0, w0)
            feat_list = [feats[0]]
        else:
            new_size = (h0 // self.cate_down_scale, w0 // self.cate_down_scale)
            feat_list = [F.interpolate(feats[0], size=new_size, mode="bilinear", align_corners=False)]
        for f in feats[1:]:
            feat_list.append(F.interpolate(f, size=new_size, mode="bilinear", align_corners=False))
        ins_feat = torch.cat(feat_list, dim=1)

        if self.use_feature_mean:
            param_feat = torch.cat([torch.mean(f, dim=(2, 3), keepdim=True) for f in feats], dim=1)
        else:
            param_feat = ins_feat

        for layer in self.mask_convs:
            ins_feat = layer(ins_feat)

        if self.cate_down_scale != 1:
            mask_feat = F.interpolate(ins_feat, size=(h0, w0), mode="bilinear", align_corners=False)
        else:
            mask_feat = ins_feat
        masks = self.recolor_mask(mask_feat)

        for layer in self.param_convs:
            param_feat = layer(param_feat)
        params = self.recolor_param(param_feat)  # [B, param_channels, 1, 1]

        pix_masks = masks * params[:, :-3, :, :]
        shift = params[:, -3:, 0, 0]
        return pix_masks, shift


class RSFNetMapPredictor(nn.Module):
    def __init__(self, num_segs: int, param_channels: int, cate_down_scale: int, use_feature_mean: bool):
        super().__init__()
        self.backbone = ResNet18()
        self.neck = FPN([64, 128, 256, 512], 64)
        self.head = SegRecolorHead(
            num_segs=num_segs,
            param_channels=param_channels,
            cate_down_scale=cate_down_scale,
            use_feature_mean=use_feature_mean,
        )

    def forward(self, img: torch.Tensor):
        feats = self.neck(self.backbone(img))
        return self.head(feats)


def load_rsfnet_state_dict(model: nn.Module, pth_path: Path) -> None:
    ckpt = torch.load(str(pth_path), map_location="cpu", weights_only=False)
    if isinstance(ckpt, dict):
        if "params" in ckpt and isinstance(ckpt["params"], dict):
            sd = ckpt["params"]
        elif "state_dict" in ckpt and isinstance(ckpt["state_dict"], dict):
            sd = ckpt["state_dict"]
        else:
            sd = ckpt
    else:
        raise ValueError(f"Unexpected checkpoint type: {type(ckpt)}")

    # Strip graph.* buffers (unused Renderer gaussian kernels)
    filtered: Dict[str, torch.Tensor] = {}
    for k, v in sd.items():
        if k.startswith("graph."):
            continue
        filtered[k] = v

    missing, unexpected = model.load_state_dict(filtered, strict=False)
    if missing or unexpected:
        print(f"Checkpoint {pth_path.name} missing={missing[:10]} unexpected={unexpected[:10]}")
        raise RuntimeError("State dict mismatch")


def export_one(name: str, cfg: dict, pth_dir: Path, out_dir: Path) -> None:
    pth_path = pth_dir / f"RSFNet_map_ppr10k_{name}.pth"
    onnx_path = out_dir / f"rsfnet_ppr10k_{name}.onnx"
    print(f"\n=== Exporting {pth_path.name} -> {onnx_path.name} ===")

    model = RSFNetMapPredictor(**cfg).eval()
    load_rsfnet_state_dict(model, pth_path)

    # Use realistic portrait multiple-of-32 dummy input
    dummy = torch.rand(1, 3, 512, 352, dtype=torch.float32) * 2.0 - 1.0
    with torch.no_grad():
        pt_masks, pt_shift = model(dummy)

    torch.onnx.export(
        model,
        dummy,
        str(onnx_path),
        input_names=["image"],
        output_names=["pix_masks", "shift"],
        dynamic_axes={
            "image": {2: "height", 3: "width"},
            "pix_masks": {2: "mask_h", 3: "mask_w"},
        },
        opset_version=17,
        do_constant_folding=True,
        dynamo=False,
    )

    # Ensure single self-contained ONNX file (no external data files)
    m = onnx.load(str(onnx_path), load_external_data=True)
    onnx.save_model(m, str(onnx_path), save_as_external_data=False)
    size_mb = onnx_path.stat().st_size / (1024 * 1024)
    print(f"Saved {onnx_path.name}: {size_mb:.2f} MB  pix_masks={tuple(pt_masks.shape)}  shift={tuple(pt_shift.shape)}")

    # Verify with ONNX Runtime CPU & benchmark
    so = ort.SessionOptions()
    so.intra_op_num_threads = 4
    so.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_BASIC
    sess = ort.InferenceSession(str(onnx_path), sess_options=so, providers=["CPUExecutionProvider"])
    np_in = dummy.numpy()
    ort_masks, ort_shift = sess.run(None, {"image": np_in})

    diff_m = float(np.max(np.abs(pt_masks.numpy() - ort_masks)))
    diff_s = float(np.max(np.abs(pt_shift.numpy() - ort_shift)))
    print(f"Max abs diff: pix_masks={diff_m:.3e}  shift={diff_s:.3e}")
    assert diff_m < 1e-4 and diff_s < 1e-4, f"ONNX parity failed for {name}: {diff_m}, {diff_s}"

    # Check dynamic shape (landscape 352x512)
    dummy_land = (np.random.rand(1, 3, 352, 512).astype(np.float32) * 2.0 - 1.0)
    lm, ls = sess.run(None, {"image": dummy_land})
    print(f"Dynamic landscape check: pix_masks={lm.shape} shift={ls.shape}")

    # Benchmark 512x352 CPU latency
    for _ in range(2):
        sess.run(None, {"image": np_in})
    t0 = time.perf_counter()
    iters = 5
    for _ in range(iters):
        sess.run(None, {"image": np_in})
    ms = (time.perf_counter() - t0) * 1000.0 / iters
    print(f"ORT CPU latency (512x352, 4 threads): {ms:.1f} ms")


def main() -> None:
    pth_dir = Path("/Users/dp/.gemini/antigravity/brain/dcc69265-c5a0-4a05-8434-c1388a1ea4f6/scratch/rsfnet_pth")
    out_dir = Path("/Users/dp/Documents/photocat/Resources/Models/rsfnet")
    out_dir.mkdir(parents=True, exist_ok=True)

    configs = {
        "a": dict(num_segs=13, param_channels=16, cate_down_scale=1, use_feature_mean=False),
        "b": dict(num_segs=7, param_channels=10, cate_down_scale=2, use_feature_mean=True),
        "c": dict(num_segs=13, param_channels=16, cate_down_scale=1, use_feature_mean=False),
    }
    for name, cfg in configs.items():
        export_one(name, cfg, pth_dir, out_dir)


if __name__ == "__main__":
    main()
