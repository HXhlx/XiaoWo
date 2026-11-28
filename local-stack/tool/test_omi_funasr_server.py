"""Contract tests for omi_funasr_server's Parakeet-compatible surface."""

from __future__ import annotations

import os
import tempfile

import soundfile as sf
from fastapi.testclient import TestClient

import omi_funasr_server as server


class FakeModel:
    def generate(self, **kwargs):
        return [
            {
                "text": "你好。世界！",
                "timestamps": [
                    {"token": "你", "start_time": 0.1, "end_time": 0.2},
                    {"token": "好", "start_time": 0.2, "end_time": 0.3},
                    {"token": "世", "start_time": 0.5, "end_time": 0.6},
                    {"token": "界", "start_time": 0.6, "end_time": 0.7},
                ],
            }
        ]


def _wav_bytes() -> bytes:
    with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as tmp:
        path = tmp.name
    sf.write(path, [0.0] * 8000, 8000)
    try:
        with open(path, "rb") as handle:
            return handle.read()
    finally:
        os.unlink(path)


def test_build_segments_splits_on_punctuation():
    timestamps = [
        {"token": "你", "start_time": 0.1, "end_time": 0.2},
        {"token": "好", "start_time": 0.2, "end_time": 0.3},
        {"token": "世", "start_time": 0.5, "end_time": 0.6},
        {"token": "界", "start_time": 0.6, "end_time": 0.7},
    ]
    segments = server.build_segments("你好。世界！", timestamps)
    assert [item["text"] for item in segments] == ["你好。", "世界！"]
    assert segments[0]["start"] == 0.1 and segments[0]["end"] == 0.3
    assert segments[1]["start"] == 0.5 and segments[1]["end"] == 0.7


def test_build_segments_falls_back_to_whole_line():
    assert server.build_segments("", []) == []
    segments = server.build_segments("没有时间戳", [])
    assert len(segments) == 1
    assert segments[0]["text"] == "没有时间戳"


def test_transcribe_contract():
    os.environ["FUNASR_SKIP_LOAD"] = "1"
    server.model = FakeModel()
    client = TestClient(server.app)
    response = client.post(
        "/v1/transcribe",
        files={"file": ("audio.wav", _wav_bytes(), "audio/wav")},
        data={"language": "中文"},
    )
    assert response.status_code == 200
    payload = response.json()
    assert payload["text"] == "你好。世界！"
    assert payload["detected_language"] == "zh"
    assert payload["segments"][0] == {
        "start": 0.1,
        "end": 0.3,
        "text": "你好。",
        "speaker": "00",
    }


def test_health_reports_loading_when_model_missing():
    os.environ["FUNASR_SKIP_LOAD"] = "1"
    server.model = None
    client = TestClient(server.app)
    assert client.get("/health").status_code == 503
