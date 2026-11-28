"""Local FunASR STT endpoint with Parakeet-compatible responses.

Serves POST /v1/transcribe and /v2/transcribe (multipart file=wav) ->
{"text", "segments", "detected_language"}. The Omi backend's Parakeet
prerecorded provider posts here via HOSTED_PARAKEET_API_URL.

Model: FunAudioLLM/Fun-ASR-Nano-2512 + fsmn-vad, CPU. Runs on :8200.
"""

from __future__ import annotations

import asyncio
import logging
import os
import tempfile
from contextlib import asynccontextmanager

from fastapi import FastAPI, File, Form, HTTPException, Query, UploadFile, WebSocket, WebSocketDisconnect
from fastapi.responses import JSONResponse

logging.basicConfig(level=logging.INFO)
log = logging.getLogger("omi-funasr")

MODEL = os.environ.get("FUNASR_MODEL", "FunAudioLLM/Fun-ASR-Nano-2512")
HUB = os.environ.get("FUNASR_HUB", "ms")
DEVICE = os.environ.get("FUNASR_DEVICE", "cpu")
LANGUAGE = os.environ.get("FUNASR_LANGUAGE", "中文")
NCPU = int(os.environ.get("FUNASR_NCPU", "8"))
MAX_UPLOAD_MB = int(os.environ.get("FUNASR_MAX_UPLOAD_MB", "200"))

SENTENCE_END = "。！？!?；;\n"
LANGUAGE_CODES = {"中文": "zh", "英文": "en", "日文": "ja"}
LANGUAGE_ALIASES = {
    "zh": "中文",
    "zh-cn": "中文",
    "cmn": "中文",
    "chinese": "中文",
    "中文": "中文",
    "en": "英文",
    "english": "英文",
    "英文": "英文",
    "ja": "日文",
    "japanese": "日文",
    "日文": "日文",
}

model = None
_lock = asyncio.Lock()


@asynccontextmanager
async def lifespan(_: FastAPI):
    global model
    # Test hook: contract tests inject a fake model and skip the real load.
    if os.environ.get("FUNASR_SKIP_LOAD") == "1":
        yield
        return
    from funasr import AutoModel

    log.info("loading %s device=%s hub=%s", MODEL, DEVICE, HUB)
    model = AutoModel(
        model=MODEL,
        hub=HUB,
        device=DEVICE,
        vad_model="fsmn-vad",
        vad_kwargs={"max_single_segment_time": 30000},
        ncpu=NCPU,
        trust_remote_code=True,
        disable_update=True,
    )
    log.info("model ready")
    yield


app = FastAPI(lifespan=lifespan)


def resolve_language(requested: str | None) -> tuple[str | None, str]:
    """Return (model language, response language code)."""
    value = (requested or "").strip()
    if not value or value.lower() == "auto":
        value = LANGUAGE
    elif value.lower() in LANGUAGE_ALIASES:
        value = LANGUAGE_ALIASES[value.lower()]
    else:
        value = LANGUAGE
    return value, LANGUAGE_CODES.get(value, "zh")


def _align(text: str, timestamps: list[dict]) -> list[tuple[float, float]] | None:
    """Map each character of text to a time span using token timestamps."""
    chars: list[tuple[str, float, float]] = []
    for item in timestamps or []:
        token = str(item.get("token") or "")
        start = float(item.get("start_time") or 0.0)
        end = float(item.get("end_time") or start)
        chars.extend((ch, start, end) for ch in token)

    spans: list[tuple[float, float]] = []
    cursor = 0
    for ch in text:
        if ch.isspace():
            spans.append(spans[-1] if spans else (0.0, 0.0))
            continue
        match = next(
            (index for index in range(cursor, len(chars)) if chars[index][0] == ch),
            None,
        )
        if match is not None:
            spans.append((chars[match][1], chars[match][2]))
            cursor = match + 1
        elif spans:
            spans.append(spans[-1])
        else:
            return None
    return spans


def build_segments(text: str, timestamps: list[dict]) -> list[dict]:
    """Split text at sentence punctuation and attach token-level times."""
    text = (text or "").strip()
    if not text:
        return []
    spans = _align(text, timestamps)
    if spans is None:
        first = float(timestamps[0].get("start_time") or 0.0) if timestamps else 0.0
        last = float(timestamps[-1].get("end_time") or first) if timestamps else 0.0
        return [
            {
                "start": round(first, 3),
                "end": round(last, 3),
                "text": text,
                "speaker": "00",
            }
        ]

    segments: list[dict] = []
    start = 0
    for index, ch in enumerate(text):
        if ch not in SENTENCE_END and index != len(text) - 1:
            continue
        piece = text[start : index + 1].strip()
        if piece:
            segments.append(
                {
                    "start": round(spans[start][0], 3),
                    "end": round(spans[index][1], 3),
                    "text": piece,
                    "speaker": "00",
                }
            )
        start = index + 1
    return segments


def _transcribe_file(path: str, language: str | None) -> dict:
    result = model.generate(
        input=path,
        cache={},
        batch_size=1,
        language=language,
        itn=True,
    )[0]
    text = str(result.get("text") or "").strip()
    return {
        "text": text,
        "segments": build_segments(text, result.get("timestamps") or []),
        "detected_language": LANGUAGE_CODES.get(language or "", "zh"),
    }


async def _handle_upload(file: UploadFile, language: str | None) -> dict:
    data = await file.read()
    if len(data) > MAX_UPLOAD_MB * 1024 * 1024:
        raise HTTPException(status_code=413, detail=f"audio exceeds {MAX_UPLOAD_MB} MB")
    with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as tmp:
        tmp.write(data)
        path = tmp.name
    try:
        async with _lock:
            if model is None:
                raise HTTPException(status_code=503, detail="model not ready")
            return await asyncio.to_thread(
                _transcribe_file, path, resolve_language(language)[0]
            )
    except HTTPException:
        raise
    except Exception as error:  # noqa: BLE001 - report a single HTTP contract
        log.exception("transcription failed: %s", type(error).__name__)
        raise HTTPException(status_code=500, detail="transcription failed") from error
    finally:
        os.unlink(path)


@app.post("/v1/transcribe")
@app.post("/v2/transcribe")
async def transcribe(
    file: UploadFile = File(...),
    diarize: str = Form("false"),
    language: str = Form(""),
):
    del diarize  # Fun-ASR-Nano does not diarize; one speaker is returned.
    result = await _handle_upload(file, language)
    log.info(
        "transcribed lang=%s segments=%d",
        result["detected_language"],
        len(result["segments"]),
    )
    return result


@app.post("/v1/audio/transcriptions")
async def openai_transcribe(
    file: UploadFile = File(...),
    model_: str = Form("", alias="model"),
    language: str = Form(""),
):
    del model_
    result = await _handle_upload(file, language)
    return {"text": result["text"]}


@app.get("/health")
def health():
    ready = model is not None
    body = {
        "status": "ok" if ready else "loading",
        "model": MODEL,
        "device": DEVICE,
        "language": LANGUAGE,
    }
    return body if ready else JSONResponse(body, status_code=503)


# --- /v3/stream: Parakeet live-streaming contract ---------------------------
# The backend's live parakeet provider upgrades {HOSTED_PARAKEET_API_URL as
# ws}/v3/stream and expects the upstream parakeet/main.py server contract:
#   accept -> {"type": "ready"} JSON -> binary PCM16 frames in -> JSON segment
#   dicts out (text/start/end/speaker) -> text "finalize" -> flush -> close 1000.
# Segment shape matches build_segments() so the backend transcript pipeline is
# unchanged. Sessions are windowed at low-energy cut points; silence windows
# skip the model entirely (CPU RTF ~0.5 makes blind per-window calls wasteful).

STREAM_MIN_FEED_SEC = 1.2
STREAM_TAIL_CUT_SEC = 0.3
STREAM_MIN_FLUSH_SEC = 0.15
STREAM_SILENCE_RMS = 150.0


def _pcm_rms(pcm: bytes) -> float:
    import array

    samples = array.array("h", pcm[: len(pcm) - len(pcm) % 2])
    if not samples:
        return 0.0
    return (sum(sample * sample for sample in samples) / len(samples)) ** 0.5


def _pcm_to_wav_bytes(pcm: bytes, sample_rate: int) -> bytes:
    import io
    import wave

    buf = io.BytesIO()
    with wave.open(buf, "wb") as writer:
        writer.setnchannels(1)
        writer.setsampwidth(2)
        writer.setframerate(sample_rate)
        writer.writeframes(pcm)
    return buf.getvalue()


class StreamSession:
    """Accumulates PCM16 mono audio, transcribing at low-energy cut points."""

    def __init__(self, sample_rate: int):
        self.sample_rate = sample_rate
        self.buffer = bytearray()
        self.offset_sec = 0.0

    def _seconds(self) -> float:
        return len(self.buffer) / 2 / self.sample_rate

    def _cut_index(self) -> int:
        """Cut just before the quietest 80 ms window near the buffer tail."""
        tail = int(STREAM_TAIL_CUT_SEC * self.sample_rate) * 2
        win = int(0.08 * self.sample_rate) * 2
        end = len(self.buffer)
        start = max(0, end - tail)
        best, best_rms = end, None
        pos = start
        while pos + win <= end:
            rms = _pcm_rms(bytes(self.buffer[pos : pos + win]))
            if best_rms is None or rms < best_rms:
                best_rms, best = rms, pos + win
            pos += win // 2
        return best

    def _transcribe_take(self, pcm: bytes) -> list[dict]:
        if _pcm_rms(pcm) < STREAM_SILENCE_RMS:
            return []
        with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as tmp:
            tmp.write(_pcm_to_wav_bytes(pcm, self.sample_rate))
            path = tmp.name
        try:
            result = _transcribe_file(path, resolve_language("zh")[0])
        finally:
            os.unlink(path)
        shifted = []
        for seg in result.get("segments") or []:
            item = dict(seg)
            item["start"] = round(float(item.get("start", 0.0)) + self.offset_sec, 3)
            item["end"] = round(float(item.get("end", 0.0)) + self.offset_sec, 3)
            shifted.append(item)
        return shifted

    async def _take_locked(self, pcm: bytes) -> list[dict]:
        async with _lock:
            if model is None:
                return []
            return await asyncio.to_thread(self._transcribe_take, pcm)

    async def feed(self, pcm: bytes) -> list[dict]:
        self.buffer.extend(pcm)
        if self._seconds() < STREAM_MIN_FEED_SEC:
            return []
        cut = self._cut_index()
        take = bytes(self.buffer[:cut])
        self.buffer = bytearray(self.buffer[cut:])
        segments = await self._take_locked(take)
        self.offset_sec += len(take) / 2 / self.sample_rate
        return segments

    async def flush(self) -> list[dict]:
        take = bytes(self.buffer)
        self.buffer = bytearray()
        segments = await self._take_locked(take)
        self.offset_sec += len(take) / 2 / self.sample_rate
        return segments


@app.websocket("/v3/stream")
async def stream_transcribe(
    websocket: WebSocket,
    sample_rate: int = Query(16000),
):
    await websocket.accept()
    if model is None:
        await websocket.close(code=1013, reason="service_not_ready")
        return
    if sample_rate != 16000:
        await websocket.close(code=1008, reason="only 16000 Hz PCM16 mono is supported")
        return
    await websocket.send_json({"type": "ready"})
    session = StreamSession(sample_rate)
    finalize_requested = False
    try:
        while True:
            message = await websocket.receive()
            if message.get("type") == "websocket.disconnect":
                break
            if "bytes" in message:
                for seg in await session.feed(message["bytes"]):
                    await websocket.send_json({**seg, "is_user": True})
            elif "text" in message and message["text"] == "finalize":
                finalize_requested = True
                break
    except WebSocketDisconnect:
        pass
    except Exception as error:  # noqa: BLE001 - mirror upstream close contract
        log.exception("v3/stream error: %s", type(error).__name__)
        try:
            await websocket.close(code=1011, reason="stream_initialization_failed")
        except Exception:
            pass
        return
    try:
        for seg in await session.flush():
            try:
                await websocket.send_json({**seg, "is_user": True})
            except Exception:
                break
        else:
            # Finish only after every tail segment was delivered.
            if finalize_requested:
                await websocket.close(code=1000)
    except Exception as error:  # noqa: BLE001
        log.exception("v3/stream flush error: %s", type(error).__name__)
