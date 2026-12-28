#!/usr/bin/env python3
"""Export 5 additional SOTA photo retouching models to self-contained ONNX:
  - Resources/Models/rsfnet/rsfnet_fivek.onnx       (RSFNet map FiveK ZWC, K=7)
  - Resources/Models/lut_models/seplut_ppr10k_a.onnx (SepLUT PPR10K A, Res18, 1D17+3D17)
  - Resources/Models/lut_models/seplut_fivek.onnx    (SepLUT FiveK, M8, 1D33+3D33)
  - Resources/Models/lut_models/adaint_ppr10k_a.onnx (AdaInt AiLUT PPR10K A, Res18, 3D33)
  - Resources/Models/lut_models/adaint_fivek.onnx    (AdaInt AiLUT FiveK, TPAMI, 3D33)
"""
from __future__ import annotations

import sys
import time
from pathlib import Path

import numpy as np
import onnx
import onnxruntime as ort
import torch
import torch.nn as nn
import torch.nn.functional as F
import torchvision

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))
from export_rsfnet_onnx import RSFNetMapPredictor, load_rsfnet_state_dict  # noqa: E402


# ---------------------------------------------------------------------------
# Shared LUT modules (matching ImCharlesY/SepLUT and ImCharlesY/AdaInt verbatim)
# ---------------------------------------------------------------------------

class BasicBlock(nn.Sequential):
    def __init__(self, in_channels: int, out_channels: int, kernel_size: int = 3, stride: int = 1, norm: bool = False):
        body = [
            nn.Conv2d(in_channels, out_channels, kernel_size, stride=stride, padding=1),
            nn.LeakyReLU(0.2),
        ]
        if norm:
            body.append(nn.InstanceNorm2d(out_channels, affine=True))
        super().__init__(*body)


class LightBackbone(nn.Sequential):
    def __init__(self, input_resolution: int = 256, extra_pooling: bool = True, n_base_feats: int = 8):
        body = [BasicBlock(3, n_base_feats, stride=2, norm=True)]
        n_feats = n_base_feats
        for _ in range(3):
            body.append(BasicBlock(n_feats, n_feats * 2, stride=2, norm=True))
            n_feats *= 2
        body.append(BasicBlock(n_feats, n_feats, stride=2))
        body.append(nn.Dropout(p=0.5))
        if extra_pooling:
            body.append(nn.AdaptiveAvgPool2d(2))
        super().__init__(*body)
        self.input_resolution = input_resolution
        self.out_channels = n_feats * (4 if extra_pooling else (input_resolution // 32) ** 2)

    def forward(self, imgs: torch.Tensor) -> torch.Tensor:
        imgs = F.interpolate(imgs, size=(self.input_resolution, self.input_resolution), mode="bilinear", align_corners=False)
        return super().forward(imgs).view(imgs.shape[0], -1)


class Res18Backbone(nn.Module):
    def __init__(self, input_resolution: int = 224):
        super().__init__()
        net = torchvision.models.resnet18(weights=None)
        net.fc = nn.Identity()
        self.net = net
        self.input_resolution = input_resolution
        self.out_channels = 512

    def forward(self, imgs: torch.Tensor) -> torch.Tensor:
        imgs = F.interpolate(imgs, size=(self.input_resolution, self.input_resolution), mode="bilinear", align_corners=False)
        return self.net(imgs).view(imgs.shape[0], -1)


class LUT1DGenerator(nn.Module):
    def __init__(self, n_colors: int, n_vertices: int, n_feats: int, color_share: bool = False):
        super().__init__()
        repeat = n_colors if not color_share else 1
        self.lut1d_generator = nn.Linear(n_feats, n_vertices * repeat)
        self.n_colors = n_colors
        self.n_vertices = n_vertices
        self.color_share = color_share

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        lut1d = self.lut1d_generator(x.view(x.shape[0], -1)).view(x.shape[0], -1, self.n_vertices)
        if self.color_share:
            lut1d = lut1d.repeat_interleave(self.n_colors, dim=1)
        return lut1d.sigmoid()


class LUT3DGenerator(nn.Module):
    def __init__(self, n_colors: int, n_vertices: int, n_feats: int, n_ranks: int):
        super().__init__()
        self.weights_generator = nn.Linear(n_feats, n_ranks)
        self.basis_luts_bank = nn.Linear(n_ranks, n_colors * (n_vertices ** n_colors), bias=False)
        self.n_colors = n_colors
        self.n_vertices = n_vertices
        self.n_ranks = n_ranks

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        weights = self.weights_generator(x)
        luts = self.basis_luts_bank(weights)
        return luts.view(x.shape[0], self.n_colors, self.n_vertices, self.n_vertices, self.n_vertices)


class AdaIntModule(nn.Module):
    def __init__(self, n_colors: int, n_vertices: int, n_feats: int, adaint_share: bool = False):
        super().__init__()
        repeat = n_colors if not adaint_share else 1
        self.intervals_generator = nn.Linear(n_feats, (n_vertices - 1) * repeat)
        self.n_colors = n_colors
        self.n_vertices = n_vertices
        self.adaint_share = adaint_share

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        intervals = self.intervals_generator(x.view(x.shape[0], -1)).view(x.shape[0], -1, self.n_vertices - 1)
        if self.adaint_share:
            intervals = intervals.repeat_interleave(self.n_colors, dim=1)
        intervals = intervals.softmax(-1)
        return F.pad(intervals.cumsum(-1), (1, 0), "constant", 0.0)


class SepLUTExporter(nn.Module):
    def __init__(self, backbone: nn.Module, n_ranks: int, n_v3d: int, n_v1d: int):
        super().__init__()
        self.backbone = backbone
        self.lut3d_generator = LUT3DGenerator(3, n_v3d, backbone.out_channels, n_ranks)
        self.lut1d_generator = LUT1DGenerator(3, n_v1d, backbone.out_channels, color_share=False)

    def forward(self, img: torch.Tensor):
        codes = self.backbone(img)
        lut1d = self.lut1d_generator(codes)
        lut3d = self.lut3d_generator(codes)
        return lut1d, lut3d


class AdaIntExporter(nn.Module):
    def __init__(self, backbone: nn.Module, n_ranks: int, n_vertices: int, adaint_share: bool):
        super().__init__()
        self.backbone = backbone
        self.lut_generator = LUT3DGenerator(3, n_vertices, backbone.out_channels, n_ranks)
        self.adaint = AdaIntModule(3, n_vertices, backbone.out_channels, adaint_share=adaint_share)

    def forward(self, img: torch.Tensor):
        codes = self.backbone(img)
        lut3d = self.lut_generator(codes)
        vertices = self.adaint(codes)
        return vertices, lut3d


# ---------------------------------------------------------------------------
# Reference numpy evaluators mirroring C11 pc_ai.c exactly
# ---------------------------------------------------------------------------

def np_trilinear_3dlut(img_hwc: np.ndarray, lut_cbgr: np.ndarray) -> np.ndarray:
    """lut_cbgr shape: [3, D, D, D] with axes [channel, B, G, R]."""
    d = lut_cbgr.shape[1]
    scale = float(d - 1)
    r = np.clip(img_hwc[..., 0], 0.0, 1.0) * scale
    g = np.clip(img_hwc[..., 1], 0.0, 1.0) * scale
    b = np.clip(img_hwc[..., 2], 0.0, 1.0) * scale

    r0 = np.clip(np.floor(r).astype(np.int32), 0, d - 1)
    g0 = np.clip(np.floor(g).astype(np.int32), 0, d - 1)
    b0 = np.clip(np.floor(b).astype(np.int32), 0, d - 1)
    r1 = np.minimum(r0 + 1, d - 1)
    g1 = np.minimum(g0 + 1, d - 1)
    b1 = np.minimum(b0 + 1, d - 1)

    fr = (r - r0)[..., None]
    fg = (g - g0)[..., None]
    fb = (b - b0)[..., None]

    # lut_t shape: [B, G, R, C]
    lt = np.transpose(lut_cbgr, (1, 2, 3, 0))
    c000 = lt[b0, g0, r0]
    c001 = lt[b0, g0, r1]
    c010 = lt[b0, g1, r0]
    c011 = lt[b0, g1, r1]
    c100 = lt[b1, g0, r0]
    c101 = lt[b1, g0, r1]
    c110 = lt[b1, g1, r0]
    c111 = lt[b1, g1, r1]

    c00 = c000 + (c001 - c000) * fr
    c01 = c010 + (c011 - c010) * fr
    c10 = c100 + (c101 - c100) * fr
    c11 = c110 + (c111 - c110) * fr
    c0 = c00 + (c01 - c00) * fg
    c1 = c10 + (c11 - c10) * fg
    return c0 + (c1 - c0) * fb


def ref_seplut_apply(img_nchw: torch.Tensor, lut1d: torch.Tensor, lut3d: torch.Tensor) -> np.ndarray:
    """Exact PyTorch grid_sample formula from SepLUT.forward_dummy."""
    ilut = torch.stack(torch.meshgrid(*(lut1d[0].unbind(0)[::-1]), indexing="ij"), dim=0).flip(0).unsqueeze(0)
    grids1 = (img_nchw - 0.5) * 2.0
    mid = F.grid_sample(ilut, grids1.permute(0, 2, 3, 1).unsqueeze(1), mode="bilinear", padding_mode="border", align_corners=True).squeeze(2)
    grids2 = (mid - 0.5) * 2.0
    out = F.grid_sample(lut3d, grids2.permute(0, 2, 3, 1).unsqueeze(1), mode="bilinear", padding_mode="border", align_corners=True).squeeze(2)
    return out[0].permute(1, 2, 0).detach().numpy()


def np_seplut_apply(img_hwc: np.ndarray, lut1d: np.ndarray, lut3d: np.ndarray) -> np.ndarray:
    d1 = lut1d.shape[1]
    mid = np.empty_like(img_hwc)
    for c in range(3):
        x = np.clip(img_hwc[..., c], 0.0, 1.0) * (d1 - 1)
        i0 = np.clip(np.floor(x).astype(np.int32), 0, d1 - 1)
        i1 = np.minimum(i0 + 1, d1 - 1)
        t = x - i0
        mid[..., c] = lut1d[c, i0] + (lut1d[c, i1] - lut1d[c, i0]) * t
    return np_trilinear_3dlut(mid, lut3d)


def np_adaint_apply(img_hwc: np.ndarray, vertices: np.ndarray, lut3d: np.ndarray) -> np.ndarray:
    d = vertices.shape[1]
    remapped = np.empty_like(img_hwc)
    for c in range(3):
        v = vertices[c]
        x = np.clip(img_hwc[..., c], 0.0, 1.0)
        idx = np.clip(np.searchsorted(v, x, side="right") - 1, 0, d - 2)
        v0 = v[idx]
        v1 = v[idx + 1]
        frac = (x - v0) / np.maximum(v1 - v0, 1e-6)
        remapped[..., c] = np.clip((idx + np.clip(frac, 0.0, 1.0)) / float(d - 1), 0.0, 1.0)
    return np_trilinear_3dlut(remapped, lut3d)


def save_single_onnx(onnx_path: Path) -> float:
    m = onnx.load(str(onnx_path), load_external_data=True)
    onnx.save_model(m, str(onnx_path), save_as_external_data=False)
    return onnx_path.stat().st_size / (1024 * 1024)


def export_rsfnet_fivek(pth_dir: Path, out_dir: Path) -> None:
    pth_path = pth_dir / "RSFNet_map_fivek_zwc.pth"
    onnx_path = out_dir / "rsfnet_fivek.onnx"
    print(f"\n=== Exporting {pth_path.name} -> {onnx_path.name} ===")
    model = RSFNetMapPredictor(num_segs=7, param_channels=10, cate_down_scale=1, use_feature_mean=False).eval()
    load_rsfnet_state_dict(model, pth_path)

    dummy = torch.rand(1, 3, 512, 352, dtype=torch.float32) * 2.0 - 1.0
    with torch.no_grad():
        pt_m, pt_s = model(dummy)

    torch.onnx.export(
        model, dummy, str(onnx_path),
        input_names=["image"],
        output_names=["pix_masks", "shift"],
        dynamic_axes={"image": {2: "height", 3: "width"}, "pix_masks": {2: "mask_h", 3: "mask_w"}},
        opset_version=17, do_constant_folding=True, dynamo=False,
    )
    sz = save_single_onnx(onnx_path)
    so = ort.SessionOptions()
    so.intra_op_num_threads = 4
    so.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_BASIC
    sess = ort.InferenceSession(str(onnx_path), sess_options=so, providers=["CPUExecutionProvider"])
    om, os_ = sess.run(None, {"image": dummy.numpy()})
    dm = float(np.max(np.abs(pt_m.numpy() - om)))
    ds = float(np.max(np.abs(pt_s.numpy() - os_)))
    print(f"  {sz:.2f} MB | parity masks={dm:.3e} shift={ds:.3e}")
    assert dm < 1e-4 and ds < 1e-4
    # Landscape dynamic check
    land = np.random.rand(1, 3, 352, 512).astype(np.float32) * 2.0 - 1.0
    lm, ls = sess.run(None, {"image": land})
    print(f"  landscape OK: {lm.shape} {ls.shape}")


def export_seplut(pth_path: Path, onnx_path: Path, is_res18: bool) -> None:
    print(f"\n=== Exporting {pth_path.name} -> {onnx_path.name} ===")
    ckpt = torch.load(str(pth_path), map_location="cpu", weights_only=False)
    sd = ckpt.get("state_dict", ckpt)
    n_ranks = int(sd["lut3d_generator.weights_generator.weight"].shape[0])
    n_v1d = int(sd["lut1d_generator.lut1d_generator.weight"].shape[0] // 3)
    n_v3d = round((sd["lut3d_generator.basis_luts_bank.weight"].shape[0] // 3) ** (1.0 / 3.0))
    print(f"  detected: n_ranks={n_ranks} n_v1d={n_v1d} n_v3d={n_v3d}")

    backbone = Res18Backbone(input_resolution=224) if is_res18 else LightBackbone(input_resolution=256, extra_pooling=True, n_base_feats=8)
    model = SepLUTExporter(backbone, n_ranks=n_ranks, n_v3d=n_v3d, n_v1d=n_v1d).eval()
    missing, unexpected = model.load_state_dict(sd, strict=True)
    assert not missing and not unexpected

    rng = np.random.default_rng(42)
    dummy_np = rng.random((1, 3, 256, 256), dtype=np.float32)
    dummy = torch.from_numpy(dummy_np)
    with torch.no_grad():
        pt_1d, pt_3d = model(dummy)
        ref_out = ref_seplut_apply(dummy, pt_1d, pt_3d)

    torch.onnx.export(
        model, dummy, str(onnx_path),
        input_names=["image"],
        output_names=["lut1d", "lut3d"],
        opset_version=17, do_constant_folding=True, dynamo=False,
    )
    sz = save_single_onnx(onnx_path)
    so = ort.SessionOptions()
    so.intra_op_num_threads = 4
    so.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_BASIC
    sess = ort.InferenceSession(str(onnx_path), sess_options=so, providers=["CPUExecutionProvider"])
    o1, o3 = sess.run(None, {"image": dummy_np})
    d1 = float(np.max(np.abs(pt_1d.numpy() - o1)))
    d3 = float(np.max(np.abs(pt_3d.numpy() - o3)))
    c_out = np_seplut_apply(dummy_np[0].transpose(1, 2, 0), o1[0], o3[0])
    d_lut = float(np.max(np.abs(ref_out - c_out)))
    print(f"  {sz:.2f} MB | parity 1d={d1:.3e} 3d={d3:.3e} | grid_sample_vs_C={d_lut:.3e}")
    assert d1 < 1e-4 and d3 < 1e-4 and d_lut < 1e-4


def export_adaint(pth_path: Path, onnx_path: Path, is_res18: bool) -> None:
    print(f"\n=== Exporting {pth_path.name} -> {onnx_path.name} ===")
    ckpt = torch.load(str(pth_path), map_location="cpu", weights_only=False)
    sd = ckpt.get("state_dict", ckpt)
    n_ranks = int(sd["lut_generator.weights_generator.weight"].shape[0])
    n_vertices = round((sd["lut_generator.basis_luts_bank.weight"].shape[0] // 3) ** (1.0 / 3.0))
    int_out = int(sd["adaint.intervals_generator.weight"].shape[0])
    adaint_share = (int_out == n_vertices - 1)
    print(f"  detected: n_ranks={n_ranks} n_vertices={n_vertices} adaint_share={adaint_share}")

    if is_res18:
        backbone = Res18Backbone(input_resolution=224)
    else:
        backbone = LightBackbone(input_resolution=256, extra_pooling=True, n_base_feats=16)
    model = AdaIntExporter(backbone, n_ranks=n_ranks, n_vertices=n_vertices, adaint_share=adaint_share).eval()
    missing, unexpected = model.load_state_dict(sd, strict=True)
    assert not missing and not unexpected

    rng = np.random.default_rng(42)
    dummy_np = rng.random((1, 3, 256, 256), dtype=np.float32)
    dummy = torch.from_numpy(dummy_np)
    with torch.no_grad():
        pt_v, pt_3d = model(dummy)

    torch.onnx.export(
        model, dummy, str(onnx_path),
        input_names=["image"],
        output_names=["vertices", "lut3d"],
        opset_version=17, do_constant_folding=True, dynamo=False,
    )
    sz = save_single_onnx(onnx_path)
    so = ort.SessionOptions()
    so.intra_op_num_threads = 4
    so.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_BASIC
    sess = ort.InferenceSession(str(onnx_path), sess_options=so, providers=["CPUExecutionProvider"])
    ov, o3 = sess.run(None, {"image": dummy_np})
    dv = float(np.max(np.abs(pt_v.numpy() - ov)))
    d3 = float(np.max(np.abs(pt_3d.numpy() - o3)))
    # Verify monotonicity of vertices and test AdaInt lookup sanity
    assert np.all(np.diff(ov[0], axis=1) >= -1e-6)
    assert np.allclose(ov[0, :, 0], 0.0, atol=1e-5) and np.allclose(ov[0, :, -1], 1.0, atol=1e-5)
    c_out = np_adaint_apply(dummy_np[0].transpose(1, 2, 0), ov[0], o3[0])
    # Quick benchmark
    t0 = time.perf_counter()
    for _ in range(5):
        sess.run(None, {"image": dummy_np})
    ms = (time.perf_counter() - t0) * 1000.0 / 5
    print(f"  {sz:.2f} MB | parity v={dv:.3e} 3d={d3:.3e} | out range=[{c_out.min():.3f},{c_out.max():.3f}] | ORT={ms:.1f}ms")
    assert dv < 1e-4 and d3 < 1e-4


def main() -> None:
    pth_dir = Path("/Users/dp/.gemini/antigravity/brain/dcc69265-c5a0-4a05-8434-c1388a1ea4f6/scratch/retouch_pth")
    rsf_out = Path("/Users/dp/Documents/photocat/Resources/Models/rsfnet")
    lut_out = Path("/Users/dp/Documents/photocat/Resources/Models/lut_models")
    rsf_out.mkdir(parents=True, exist_ok=True)
    lut_out.mkdir(parents=True, exist_ok=True)

    export_rsfnet_fivek(pth_dir, rsf_out)
    export_seplut(pth_dir / "SepLUT-PPR10KA-sRGB-Res18.pth", lut_out / "seplut_ppr10k_a.onnx", is_res18=True)
    export_seplut(pth_dir / "SepLUT-FiveK-sRGB-M8.pth", lut_out / "seplut_fivek.onnx", is_res18=False)
    export_adaint(pth_dir / "AiLUT-PPR10KA-sRGB.pth", lut_out / "adaint_ppr10k_a.onnx", is_res18=True)
    export_adaint(pth_dir / "AiLUT-FiveK-sRGB.pth", lut_out / "adaint_fivek.onnx", is_res18=False)
    print("\nALL 5 MODELS EXPORTED AND VERIFIED SUCCESSFULLY.")


if __name__ == "__main__":
    main()
