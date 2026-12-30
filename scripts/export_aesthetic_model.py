#!/usr/bin/env python3
"""Download HuggingFace LAION Improved Aesthetic Predictor V2 weights
(sac+logos+ava1-l14-linearMSE.pth), algebraically fold its 5 sequential
eval-mode linear layers (768 -> 1024 -> 128 -> 64 -> 16 -> 1) in float64
into an exact single affine head (w_eff[768], b_eff), verify equivalence,
and export Resources/Models/laion_aesthetic_v2_l14.bin (3088 bytes).
"""
from __future__ import annotations

import struct
import tempfile
import urllib.request
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn

ROOT_DIR = Path(__file__).resolve().parent.parent
OUT_PATH = ROOT_DIR / "Resources" / "Models" / "laion_aesthetic_v2_l14.bin"

URLS = [
    "https://huggingface.co/camenduru/improved-aesthetic-predictor/resolve/main/sac%2Blogos%2Bava1-l14-linearMSE.pth",
    "https://github.com/christophschuhmann/improved-aesthetic-predictor/raw/main/sac%2Blogos%2Bava1-l14-linearMSE.pth",
]


class LAIONAestheticMLP(nn.Module):
    def __init__(self, input_size: int = 768):
        super().__init__()
        self.layers = nn.Sequential(
            nn.Linear(input_size, 1024),
            nn.Dropout(0.2),
            nn.Linear(1024, 128),
            nn.Dropout(0.2),
            nn.Linear(128, 64),
            nn.Dropout(0.1),
            nn.Linear(64, 16),
            nn.Linear(16, 1),
        )

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return self.layers(x)


def download_weights(dst: Path) -> None:
    last_err: Exception | None = None
    for url in URLS:
        try:
            print(f"Downloading {url} ...")
            req = urllib.request.Request(url, headers={"User-Agent": "PhotoCat/1.0"})
            with urllib.request.urlopen(req, timeout=60) as resp:
                data = resp.read()
            if len(data) < 100_000:
                raise RuntimeError(f"Downloaded file unexpectedly small: {len(data)} bytes")
            dst.write_bytes(data)
            print(f"Downloaded {len(data)} bytes")
            return
        except Exception as exc:
            print(f"Mirror failed ({url}): {exc}")
            last_err = exc
    raise RuntimeError(f"All mirrors failed: {last_err}")


def main() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        pth_path = Path(tmp) / "sac+logos+ava1-l14-linearMSE.pth"
        download_weights(pth_path)

        state = torch.load(str(pth_path), map_location="cpu", weights_only=True)
        model = LAIONAestheticMLP(768)
        model.load_state_dict(state)
        model.eval()

        # Fold sequential linear layers in float64: y = W_k (... (W_1 x + b_1) ...) + b_k
        w_eff = np.eye(768, dtype=np.float64)
        b_eff = np.zeros(768, dtype=np.float64)
        for layer in model.layers:
            if isinstance(layer, nn.Linear):
                w = layer.weight.detach().to(torch.float64).numpy()
                b = layer.bias.detach().to(torch.float64).numpy()
                w_eff = w @ w_eff
                b_eff = w @ b_eff + b

        assert w_eff.shape == (1, 768), f"Unexpected weight shape: {w_eff.shape}"
        assert b_eff.shape == (1,), f"Unexpected bias shape: {b_eff.shape}"
        w_f32 = w_eff[0].astype(np.float32)
        b_f32 = np.float32(b_eff[0])

        # Verify numerical equivalence against full MLP on 64 random L2-normalized vectors
        rng = np.random.default_rng(42)
        xs = rng.standard_normal((64, 768)).astype(np.float32)
        xs /= np.linalg.norm(xs, axis=1, keepdims=True)
        with torch.no_grad():
            y_mlp = model(torch.from_numpy(xs)).numpy().reshape(-1)
        y_lin = xs @ w_f32 + b_f32
        max_diff = float(np.max(np.abs(y_mlp - y_lin)))
        print(f"Max |MLP(x) - (w_eff.x + b_eff)| = {max_diff:.3e}")
        assert max_diff < 1e-5, f"Folded linear head mismatch: {max_diff}"

        OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
        with open(OUT_PATH, "wb") as fp:
            fp.write(b"LAIONAV2")
            fp.write(struct.pack("<II", 1, 768))
            fp.write(w_f32.tobytes())
            fp.write(struct.pack("<f", float(b_f32)))

        size = OUT_PATH.stat().st_size
        print(f"Wrote {OUT_PATH} ({size} bytes)")
        assert size == 3092, f"Expected 3092 bytes, got {size}"


if __name__ == "__main__":
    main()
