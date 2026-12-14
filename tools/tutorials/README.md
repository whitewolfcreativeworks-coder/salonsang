# Sang's help videos

Six short how-tos (English voice, southern-Vietnamese captions) shown in the portal (▶ Video on each screen; Settings → Help videos). Output lives in `portal/help/`.

To remake them after the app changes:
1. `npm run build`, serve the repo on port 8765 (`python3 -m http.server 8765`).
2. Make a work folder with `receipt.jpg`, plus a sibling `fonts/` with BeVietnamPro-{Medium,SemiBold,Bold}.ttf and GreatVibes.ttf (google/fonts on GitHub).
3. Voice: `pip install kokoro-onnx`; download `onnx/model_quantized.onnx` and `voices/af_heart.bin` from huggingface.co/onnx-community/Kokoro-82M-v1.0-ONNX into `/tmp/claude-0/voices` (`kokoro.onnx`, `voices.npz` with key `af_heart`, shape (-1,1,256)).
4. `node film.cjs <work>` (films preview mode `?demo&film` on a fixed Tuesday morning), then `python3 render.py <work>`; copy `<work>/out/*` to `portal/help/`.
The narration and captions are in `film.cjs`. The voice says "Sahng" for her name.
