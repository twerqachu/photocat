# Models

Model files live in `Resources/Models` and are not in this repository. PhotoCat runs without any of them;
the feature that needs a missing file is switched off.

| File | Used for | Source | Licence of code and weights | In `--open` build |
|---|---|---|---|---|
| `lut_models/adaint_ppr10k_a.onnx` | "Portrait" look, automatic choice for people | [AdaInt](https://github.com/ImCharlesY/AdaInt) | Apache-2.0 ¹ | yes |
| `lut_models/adaint_fivek.onnx` | "Scenic" look, automatic choice for everything else | [AdaInt](https://github.com/ImCharlesY/AdaInt) | Apache-2.0 ¹ | yes |
| `lut_models/seplut_*.onnx` | "Rich" and "Soft" looks | [SepLUT](https://github.com/ImCharlesY/SepLUT) | Apache-2.0 ¹ | yes |
| `image_adaptive_3dlut_*` | Adaptive 3D LUT | [Image-Adaptive-3DLUT](https://github.com/HuiZeng/Image-Adaptive-3DLUT) | Apache-2.0 ¹ | yes |
| `geoclip/*` | Location guesses, image embeddings | [GeoCLIP](https://github.com/VicenteVivan/geo-clip), [CLIP](https://github.com/openai/CLIP) | MIT | yes |
| `laion_aesthetic_v2_l14.bin` | Photo scoring | [improved-aesthetic-predictor](https://github.com/christophschuhmann/improved-aesthetic-predictor) | Apache-2.0 | yes |
| Qwen3.5-4B, 4-bit MLX (Hugging Face cache) | "Retouch" with a text goal | [mlx-community](https://huggingface.co/mlx-community/Qwen3.5-4B-MLX-4bit) | Apache-2.0 | downloaded on first use, 3 GB |
| `rsfnet/*.onnx` | "Local A-D" looks, only when picked by hand | [RSFNet](https://github.com/Vicky0522/RSFNet) | academic, non-commercial | **no** |
| `inpaint/migan_pipeline_v2.onnx` | Blemish removal | [MI-GAN](https://github.com/Picsart-AI-Research/MI-GAN) | code MIT, **weights non-commercial** | **no** |
| `adaptive_photo_mobile_int8_qdq.onnx` | Slider prediction when no look model is installed | not recorded | **unknown** | **no** |

¹ The authors publish the weights in an Apache-2.0 repository, but trained them on
[PPR10K](https://github.com/csjliang/PPR10K) or
[MIT-Adobe FiveK](https://huggingface.co/datasets/logasja/mit-adobe-fivek/blob/main/LICENSE.md), whose photos are
licensed for non-commercial research. Whether that reaches the weights is not settled. Get legal advice before selling
a product that includes them.

A replacement for MI-GAN with an open licence is [LaMa](https://huggingface.co/Carve/LaMa-ONNX) (Apache-2.0, 208 MB).
It is not wired in yet.
