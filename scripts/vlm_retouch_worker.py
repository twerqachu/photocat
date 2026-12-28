#!/usr/bin/env python3
"""Persistent stdin/stdout JSON-lines worker running Qwen2.5-VL-3B-Instruct-4bit via MLX.

Emits protocol lines prefixed with `PHOTOCAT_JSON:` so stray MLX/HF logs never break parsing.
"""

import json
import os
import re
import sys
import tempfile
import time
import warnings

os.environ.setdefault("HF_HUB_DISABLE_PROGRESS_BARS", "1")
os.environ.setdefault("TOKENIZERS_PARALLELISM", "false")
warnings.filterwarnings("ignore")

MODEL_ID = "mlx-community/Qwen2.5-VL-3B-Instruct-4bit"
MARKER = "PHOTOCAT_JSON:"

VALID_BASE_MODELS = {
    "none",
    "rsfnet_ppr10k_a",
    "rsfnet_ppr10k_b",
    "rsfnet_ppr10k_c",
    "rsfnet_fivek",
    "seplut_ppr10k_a",
    "seplut_fivek",
    "adaint_ppr10k_a",
    "adaint_fivek",
}

SYSTEM_PROMPT = """You are an expert photo retoucher & colorist. Look directly at the image pixels and telemetry, identify what the photo actually shows (subject, setting, lighting, color cast, flaws), and return ONLY a single compact JSON object with these keys and real numeric values chosen for THIS specific photo:

Keys:
- "scene": short description of what is in the photo (2-5 words)
- "diagnosis": 1 short sentence describing actual lighting, color cast, highlights/shadows, and subject flaws visible in the image
- "plan": 1 short sentence describing how you will improve it
- "base_model": choose one from ["rsfnet_ppr10k_a","rsfnet_ppr10k_b","rsfnet_ppr10k_c","rsfnet_fivek","seplut_ppr10k_a","seplut_fivek","adaint_ppr10k_a","adaint_fivek","none"]
  - rsfnet_ppr10k_a/b/c, seplut_ppr10k_a, adaint_ppr10k_a -> portraits/people
  - rsfnet_fivek, seplut_fivek, adaint_fivek -> landscapes, snow, forests, mountains, travel, architecture
  - none -> pure white-box sliders
- "base_amount": integer 65..95 when base_model != "none", else 0
- "adjustments": object with integer/float keys chosen for this photo:
  - "exposure" (-1.2 to 1.2; keep subtle -0.3..0.3 when base_model != "none")
  - "contrast" (-30 to 45)
  - "highlights" (-75 to 30; negative to protect snow/sky)
  - "shadows" (-20 to 65; positive to open dark areas)
  - "whites" (-45 to 35)
  - "blacks" (-35 to 35)
  - "temperature" (-40 to 40; +warmer, -cooler)
  - "tint" (-20 to 20; +magenta, -green)
  - "saturation" (-35 to 30; <=10 for portraits)
  - "vibrance" (-15 to 40)
  - "structure" (-15 to 35; low for soft portraits, higher for mountains/architecture)
  - "sharpen" (0 to 35)
  - "dehaze" (0 to 35; useful for misty mountains/landscapes)
  - "golden_hour" (0 to 40)
  - "accent" (0 to 40)
  - "relight_near" (-30 to 45)
  - "relight_far" (-35 to 25)
  - "vignette" (-40 to 0)
  - "sc_midtones" (0 to 30)
  - "portrait_blemishes" (true if is_portrait and blemish_count > 0, else false)
  - "portrait_skin_smooth" (0 to 45 if portrait, else 0)
  - "portrait_eye_enhance" (0 to 50 if portrait, else 0)
  - "portrait_undereye" (0 to 45 if portrait, else 0)
  - "portrait_face_light" (0 to 45 if portrait, else 0)

Include ONLY JSON, no markdown fences, no commentary. Tailor every number to this exact photo."""


def emit(obj):
    sys.stdout.write(MARKER + json.dumps(obj, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def clamp(v, lo, hi, default=0.0):
    try:
        x = float(v)
        if x != x:  # NaN
            return default
        return max(lo, min(hi, x))
    except Exception:
        return default


def prepare_image(image_path: str, max_side: int = 512):
    from PIL import Image, ImageOps

    img = Image.open(image_path)
    img = ImageOps.exif_transpose(img).convert("RGB")
    w, h = img.size
    if max(w, h) > max_side:
        scale = max_side / float(max(w, h))
        img = img.resize((max(1, int(round(w * scale))), max(1, int(round(h * scale)))), Image.LANCZOS)
        fd, tmp_path = tempfile.mkstemp(prefix="pc_vlm_", suffix=".jpg")
        os.close(fd)
        img.save(tmp_path, format="JPEG", quality=92)
        return tmp_path, True
    return image_path, False


def extract_json_object(text: str):
    cleaned = text.strip()
    fence = re.search(r"```(?:json)?\s*(\{.*?\})\s*```", cleaned, flags=re.S)
    if fence:
        cleaned = fence.group(1)
    else:
        start = cleaned.find("{")
        end = cleaned.rfind("}")
        if start != -1 and end != -1 and end > start:
            cleaned = cleaned[start : end + 1]
    return json.loads(cleaned)


def sanitize_plan(raw: dict) -> dict:
    base_model = str(raw.get("base_model", "rsfnet_ppr10k_a")).strip().lower()
    if base_model not in VALID_BASE_MODELS:
        base_model = "rsfnet_ppr10k_a"

    adj_raw = raw.get("adjustments") if isinstance(raw.get("adjustments"), dict) else {}
    adj = {
        "exposure": round(clamp(adj_raw.get("exposure", 0), -1.5, 1.5), 3),
        "contrast": round(clamp(adj_raw.get("contrast", 0), -40, 50), 1),
        "highlights": round(clamp(adj_raw.get("highlights", 0), -80, 40), 1),
        "shadows": round(clamp(adj_raw.get("shadows", 0), -30, 70), 1),
        "whites": round(clamp(adj_raw.get("whites", 0), -50, 40), 1),
        "blacks": round(clamp(adj_raw.get("blacks", 0), -40, 40), 1),
        "temperature": round(clamp(adj_raw.get("temperature", 0), -50, 50), 1),
        "tint": round(clamp(adj_raw.get("tint", 0), -30, 30), 1),
        "saturation": round(clamp(adj_raw.get("saturation", 0), -40, 35), 1),
        "vibrance": round(clamp(adj_raw.get("vibrance", 0), -20, 45), 1),
        "structure": round(clamp(adj_raw.get("structure", 0), -20, 40), 1),
        "sharpen": round(clamp(adj_raw.get("sharpen", 0), 0, 40), 1),
        "dehaze": round(clamp(adj_raw.get("dehaze", 0), 0, 40), 1),
        "golden_hour": round(clamp(adj_raw.get("golden_hour", 0), 0, 45), 1),
        "accent": round(clamp(adj_raw.get("accent", 0), 0, 45), 1),
        "relight_near": round(clamp(adj_raw.get("relight_near", 0), -40, 50), 1),
        "relight_far": round(clamp(adj_raw.get("relight_far", 0), -40, 30), 1),
        "vignette": round(clamp(adj_raw.get("vignette", 0), -45, 0), 1),
        "sc_midtones": round(clamp(adj_raw.get("sc_midtones", 0), 0, 35), 1),
        "portrait_blemishes": bool(adj_raw.get("portrait_blemishes", False)),
        "portrait_skin_smooth": round(clamp(adj_raw.get("portrait_skin_smooth", 0), 0, 55), 1),
        "portrait_eye_enhance": round(clamp(adj_raw.get("portrait_eye_enhance", 0), 0, 60), 1),
        "portrait_undereye": round(clamp(adj_raw.get("portrait_undereye", 0), 0, 55), 1),
        "portrait_face_light": round(clamp(adj_raw.get("portrait_face_light", 0), 0, 50), 1),
    }
    return {
        "scene": str(raw.get("scene", "Photo")).strip()[:80],
        "diagnosis": str(raw.get("diagnosis", "")).strip()[:240],
        "plan": str(raw.get("plan", "")).strip()[:240],
        "base_model": base_model,
        "base_amount": round(clamp(raw.get("base_amount", 80), 0, 100, 80.0), 1),
        "adjustments": adj,
    }


def load_vlm():
    from mlx_vlm import load
    from mlx_vlm.utils import load_config

    t0 = time.time()
    model, processor = load(MODEL_ID)
    config = load_config(MODEL_ID)
    return model, processor, config, round((time.time() - t0) * 1000.0, 1)


def analyze_image(model, processor, config, image_path: str, user_prompt: str, telemetry: dict):
    from mlx_vlm import generate
    from mlx_vlm.prompt_utils import apply_chat_template

    prepared_path, is_temp = prepare_image(image_path, max_side=512)
    try:
        tel_json = json.dumps(telemetry or {}, ensure_ascii=False)
        goal_line = f"\nUser goal: {user_prompt.strip()}" if user_prompt and user_prompt.strip() else "\nUser goal: Best natural editorial retouch."
        prompt = f"{SYSTEM_PROMPT}\n\nTelemetry: {tel_json}{goal_line}\n\nReturn JSON only."
        formatted = apply_chat_template(processor, config, prompt, num_images=1)

        t0 = time.time()
        output = generate(
            model,
            processor,
            formatted,
            [prepared_path],
            verbose=False,
            max_tokens=420,
            temp=0.15,
        )
        infer_ms = round((time.time() - t0) * 1000.0, 1)
        text = output.text if hasattr(output, "text") else str(output)
        raw = extract_json_object(text)
        plan = sanitize_plan(raw)
        plan["inference_ms"] = infer_ms
        return plan
    finally:
        if is_temp and os.path.exists(prepared_path):
            try:
                os.remove(prepared_path)
            except OSError:
                pass


def main():
    if len(sys.argv) >= 3 and sys.argv[1] == "--oneshot":
        img_path = sys.argv[2]
        goal = sys.argv[3] if len(sys.argv) >= 4 else ""
        model, processor, config, load_ms = load_vlm()
        plan = analyze_image(model, processor, config, img_path, goal, {})
        plan["load_ms"] = load_ms
        emit({"ok": True, "plan": plan})
        return

    emit({"event": "status", "message": "Loading Qwen2.5-VL-3B..."})
    try:
        model, processor, config, load_ms = load_vlm()
    except Exception as exc:
        emit({"event": "error", "message": f"Failed to load VLM: {exc}"})
        sys.exit(1)

    emit({"event": "ready", "model": MODEL_ID, "load_ms": load_ms})

    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        req_id = None
        try:
            req = json.loads(line)
            if req.get("cmd") == "quit":
                break
            req_id = req.get("id")
            img_path = req.get("image_path", "")
            user_prompt = req.get("user_prompt", "")
            telemetry = req.get("telemetry", {})
            if not img_path or not os.path.exists(img_path):
                emit({"id": req_id, "ok": False, "error": "Image file not found"})
                continue
            plan = analyze_image(model, processor, config, img_path, user_prompt, telemetry)
            emit({"id": req_id, "ok": True, "plan": plan})
        except Exception as exc:
            emit({"id": req_id, "ok": False, "error": str(exc)})


if __name__ == "__main__":
    main()
