"""Smoke test for the local Speaches OpenAI-compatible TTS service.

Downloads the Chinese Piper voice on first use, synthesizes one sentence, and
checks the returned WAV is non-empty.

Example:
    python tool/check_speaches_tts.py
    python tool/check_speaches_tts.py --base-url http://127.0.0.1:8300
"""

from __future__ import annotations

import argparse
import io
import json
import sys
import urllib.request
import wave

DEFAULT_MODEL = "speaches-ai/piper-zh_CN-huayan-medium"
DEFAULT_VOICE = "huayan"
DEFAULT_TEXT = "这是一段中文语音合成测试。"


def _post(url: str, payload: dict | None, timeout: int) -> tuple[int, bytes, str]:
    data = json.dumps(payload).encode() if payload is not None else b""
    request = urllib.request.Request(
        url, data=data, method="POST", headers={"Content-Type": "application/json"}
    )
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return (
            response.status,
            response.read(),
            response.headers.get("Content-Type", ""),
        )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-url", default="http://127.0.0.1:8300")
    parser.add_argument("--model", default=DEFAULT_MODEL)
    parser.add_argument("--voice", default=DEFAULT_VOICE)
    parser.add_argument("--text", default=DEFAULT_TEXT)
    parser.add_argument("--out", default="speaches-tts-smoke.wav")
    parser.add_argument(
        "--skip-download", action="store_true", help="Assume the model is already local"
    )
    parser.add_argument("--timeout", type=int, default=600)
    args = parser.parse_args()

    base = args.base_url.rstrip("/")
    if not args.skip_download:
        status, _, _ = _post(f"{base}/v1/models/{args.model}", None, args.timeout)
        print(f"model download: HTTP {status}")

    status, audio, content_type = _post(
        f"{base}/v1/audio/speech",
        {
            "model": args.model,
            "voice": args.voice,
            "input": args.text,
            "response_format": "wav",
        },
        args.timeout,
    )
    if status != 200:
        print(f"speech: HTTP {status}")
        return 2

    try:
        with wave.open(io.BytesIO(audio)) as wav:
            duration = wav.getnframes() / wav.getframerate()
    except wave.Error as error:
        print(f"speech: not a WAV ({content_type}): {error}; bytes={len(audio)}")
        return 2

    with open(args.out, "wb") as handle:
        handle.write(audio)
    print(
        f"speech: OK model={args.model} voice={args.voice} bytes={len(audio)} duration={duration:.2f}s -> {args.out}"
    )
    return 0 if duration >= 0.3 else 2


if __name__ == "__main__":
    raise SystemExit(main())
