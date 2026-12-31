# AI Models & Licences

PhotoCat keeps all model weights **out of this repository**. The app runs cleanly with zero models installed — any feature whose weight file is missing gracefully turns itself off.

Pass `--open` to `./scripts/build_app.sh` to exclude models whose weights restrict commercial use or have unknown provenance.

| File | Feature | Source | Code / Weight Licence | Included in `--open` |
|---|---|---|---|---|
| `lut_models/adaint_ppr10k_a.onnx` | Portrait AI retouch look | [AdaInt](https://github.com/ImCharlesY/AdaInt) | Apache-2.0 ¹ | Yes |
| `lut_models/adaint_fivek.onnx` | Scenic / general AI retouch look | [AdaInt](https://github.com/ImCharlesY/AdaInt) | Apache-2.0 ¹ | Yes |
| `lut_models/seplut_ppr10k_a.onnx` | Soft portrait AI retouch look | [SepLUT](https://github.com/ImCharlesY/SepLUT) | Apache-2.0 ¹ | Yes |
| `lut_models/seplut_fivek.onnx` | Rich / night AI retouch look | [SepLUT](https://github.com/ImCharlesY/SepLUT) | Apache-2.0 ¹ | Yes |
| `image_adaptive_3dlut_*` | Adaptive 3D LUT enhancement | [Image-Adaptive-3DLUT](https://github.com/HuiZeng/Image-Adaptive-3DLUT) | Apache-2.0 ¹ | Yes |
| `geoclip/*` | Offline geolocation & CLIP ViT-L/14 embeddings | [GeoCLIP](https://github.com/VicenteVivan/geo-clip), [CLIP](https://github.com/openai/CLIP) | MIT | Yes |
| `laion_aesthetic_v2_l14.bin` | Aesthetic scoring (`1–10`) for AI Magic culling | [improved-aesthetic-predictor](https://github.com/christophschuhmann/improved-aesthetic-predictor) | Apache-2.0 | Yes |
| `depth/depth_anything_v2_small_fp16.onnx` | AI Depth Mask & AI Lens Blur / Bokeh | [Depth Anything V2](https://github.com/DepthAnything/Depth-Anything-V2) | Apache-2.0 | Yes |
| `superres/realesr_general_x4v3.onnx` | AI Super Resolution (`2×` / `4×`) | [Real-ESRGAN](https://github.com/xinntao/Real-ESRGAN) | BSD-3-Clause | Yes |
| `~/Library/Application Support/PhotoCat/ai_models/scunet_psnr.onnx` | AI RAW Denoise (tiled `256×256`) | [SCUNet](https://github.com/cszn/SCUNet) | Apache-2.0 | Optional download |
| `~/Library/Application Support/PhotoCat/ai_models/lama.onnx` | GenErase object removal (inpainting) | [LaMa-ONNX](https://huggingface.co/Carve/LaMa-ONNX) | Apache-2.0 | Optional download |
| `~/Library/Application Support/PhotoCat/vlm_models/Qwen3.5-4B-Q4_K_M.gguf` + `mmproj-F16.gguf` | Native C11 VLM Retouch Director (`llama.cpp` + `libmtmd` + Metal, **no Python**) | [Qwen3.5-4B](https://huggingface.co/Qwen) | Apache-2.0 | Optional download (`3.2 GB`) |
| `rsfnet/*.onnx` | Local mask-based retouch looks (RSF A–D) | [RSFNet](https://github.com/Vicky0522/RSFNet) | Academic / non-commercial | **No** |
| `inpaint/migan_pipeline_v2.onnx` | Fallback blemish inpainting | [MI-GAN](https://github.com/Picsart-AI-Research/MI-GAN) | Code MIT, **weights non-commercial** | **No** |
| `adaptive_photo_mobile_int8_qdq.onnx` | Fallback slider predictor | Unknown provenance | **Unknown** | **No** |

¹ Published in Apache-2.0 repositories, trained on [PPR10K](https://github.com/csjliang/PPR10K) or [MIT-Adobe FiveK](https://huggingface.co/datasets/logasja/mit-adobe-fivek/blob/main/LICENSE.md), which carry non-commercial research dataset licences. Seek legal advice before redistributing commercially.

## Runtime Paths

- Bundled models: `PhotoCat.app/Contents/Resources/Models/` (or `Resources/Models/` when running via SwiftPM).
- Downloaded release: the `.dmg` has no models inside. Put them in `~/Library/Application Support/PhotoCat/Models/` with the same subfolders as in the table (`lut_models/`, `geoclip/`, `depth/`, …) and restart the app. The retouch models are converted from the authors' checkpoints with `scripts/export_retouch_models.py`.
- Optional large models (`lama.onnx`, `scunet_psnr.onnx`): `~/Library/Application Support/PhotoCat/ai_models/`.
- Optional native VLM models (`Qwen3.5-4B` GGUF + `mmproj`): `~/Library/Application Support/PhotoCat/vlm_models/`.
