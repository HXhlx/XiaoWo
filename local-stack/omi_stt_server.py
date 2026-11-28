"""Local Parakeet-compatible STT endpoint backed by faster-whisper (CPU).

Serves POST /v1/transcribe (multipart file=wav) -> {"text", "segments", "detected_language"}.
The Omi backend's Parakeet prerecorded provider posts here via HOSTED_PARAKEET_API_URL.
Model: small (multilingual, zh included). Runs on :8200.
"""
import io, os, tempfile, logging
from fastapi import FastAPI, File, UploadFile, Form
from faster_whisper import WhisperModel

logging.basicConfig(level=logging.INFO)
log = logging.getLogger("omi-stt")
MODEL_SIZE = os.environ.get("OMI_STT_MODEL", "small")
HF_ENDPOINT = os.environ.setdefault("HF_ENDPOINT", "https://hf-mirror.com")
model = WhisperModel(MODEL_SIZE, device="cpu", compute_type="int8", cpu_threads=8)
app = FastAPI()

@app.post("/v1/transcribe")
@app.post("/v2/transcribe")
async def transcribe(file: UploadFile = File(...), diarize: str = Form("false")):
    data = await file.read()
    with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as tmp:
        tmp.write(data)
        path = tmp.name
    try:
        segments, info = model.transcribe(path, beam_size=5, vad_filter=True, language=None)
        out, texts = [], []
        for i, s in enumerate(segments):
            text = s.text.strip()
            if not text:
                continue
            texts.append(text)
            out.append({"start": round(s.start, 3), "end": round(s.end, 3), "text": text, "speaker": "00"})
        result = {"text": " ".join(texts), "segments": out, "detected_language": info.language}
        log.info("transcribed bytes=%d lang=%s segments=%d", len(data), info.language, len(out))
        return result
    finally:
        os.unlink(path)

@app.get("/health")
def health():
    return {"status": "ok", "model": MODEL_SIZE}
