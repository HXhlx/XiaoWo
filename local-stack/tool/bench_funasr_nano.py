"""CPU benchmark gate for Fun-ASR-Nano before wiring it into Omi.

Measures real-time factor (RTF), latency, peak RSS and optional CER on Chinese
audio. The Omi local profile is only worth building if this clears RTF <= 0.5.

Examples:
    python tool/bench_funasr_nano.py --audio models/selftest/huihui.wav
    python tool/bench_funasr_nano.py --manifest eval/manifest.jsonl --clips-root eval/clips --limit 50
"""

from __future__ import annotations

import argparse
import ctypes
import json
import os
import re
import sys
import time
from pathlib import Path
from typing import Any

import numpy as np
import soundfile as sf

PUNCT = re.compile(r"[\s，。、！？；：“”‘’（）《》【】,.!?;:\"'()\[\]<>-]+")


def normalize(text: str) -> str:
    return PUNCT.sub("", (text or "").strip().lower())


def levenshtein(a: str, b: str) -> int:
    if a == b:
        return 0
    if not a:
        return len(b)
    if not b:
        return len(a)
    prev = list(range(len(b) + 1))
    for i, ca in enumerate(a):
        cur = [i + 1]
        for j, cb in enumerate(b):
            cur.append(min(cur[j] + 1, prev[j + 1] + 1, prev[j] + (ca != cb)))
        prev = cur
    return prev[len(b)]


def cer(reference: str, hypothesis: str) -> float:
    ref, hyp = normalize(reference), normalize(hypothesis)
    if not ref:
        return 0.0 if not hyp else 1.0
    return levenshtein(ref, hyp) / len(ref)


def peak_rss_mb() -> float:
    """Peak working set on Windows, fallback to current RSS elsewhere."""
    if sys.platform == "win32":

        class PROCESS_MEMORY_COUNTERS(ctypes.Structure):
            _fields_ = [
                ("cb", ctypes.c_ulong),
                ("PageFaultCount", ctypes.c_ulong),
                ("PeakWorkingSetSize", ctypes.c_size_t),
                ("WorkingSetSize", ctypes.c_size_t),
                ("QuotaPeakPagedPoolUsage", ctypes.c_size_t),
                ("QuotaPagedPoolUsage", ctypes.c_size_t),
                ("QuotaPeakNonPagedPoolUsage", ctypes.c_size_t),
                ("QuotaNonPagedPoolUsage", ctypes.c_size_t),
                ("PagefileUsage", ctypes.c_size_t),
                ("PeakPagefileUsage", ctypes.c_size_t),
            ]

        counters = PROCESS_MEMORY_COUNTERS()
        counters.cb = ctypes.sizeof(counters)
        handle = ctypes.windll.kernel32.GetCurrentProcess()
        if ctypes.windll.psapi.GetProcessMemoryInfo(
            handle, ctypes.byref(counters), counters.cb
        ):
            return counters.PeakWorkingSetSize / 1024 / 1024
    try:
        import resource

        return resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1024
    except Exception:
        return 0.0


def load_manifest(
    path: Path, clips_root: Path | None, limit: int | None
) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line:
            continue
        row = json.loads(line)
        rel = row.get("path") or row.get("audio") or row.get("file")
        if not rel:
            continue
        audio = Path(rel)
        if not audio.is_absolute():
            audio = (clips_root or path.parent) / rel
        if not audio.exists():
            continue
        row["_audio"] = str(audio)
        rows.append(row)
        if limit and len(rows) >= limit:
            break
    return rows


def resolve_audio(args: argparse.Namespace) -> list[dict[str, Any]]:
    if args.manifest:
        manifest = Path(args.manifest)
        clips = Path(args.clips_root) if args.clips_root else None
        return load_manifest(manifest, clips, args.limit)
    if not args.audio:
        raise SystemExit("Provide --audio or --manifest")
    rows = []
    for item in args.audio:
        rows.append({"_audio": item, "text": ""})
    return rows


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--audio", nargs="*", help="One or more audio files (RTF only)")
    parser.add_argument("--manifest", help="JSONL manifest with text + path fields")
    parser.add_argument("--clips-root", help="Root for relative paths in the manifest")
    parser.add_argument("--limit", type=int, help="Max files to score")
    parser.add_argument("--model", default="FunAudioLLM/Fun-ASR-Nano-2512")
    parser.add_argument("--device", default="cpu")
    parser.add_argument("--hub", default="ms", choices=["ms", "hf"])
    parser.add_argument(
        "--language", default="中文", help="中文 / 英文 / 日文 / omit for auto"
    )
    parser.add_argument("--ncpu", type=int, default=4, help="CPU inference threads")
    parser.add_argument(
        "--batch-size-s", type=int, default=0, help="0 keeps per-segment decoding"
    )
    parser.add_argument(
        "--repeat", type=int, default=1, help="Repeat each file to lengthen input"
    )
    parser.add_argument("--out", help="Write per-file results to this JSON file")
    args = parser.parse_args()

    rows = resolve_audio(args)
    if not rows:
        raise SystemExit("No readable audio found")

    from funasr import AutoModel

    print(f"loading {args.model} device={args.device} hub={args.hub}", flush=True)
    load_start = time.perf_counter()
    model = AutoModel(
        model=args.model,
        hub=args.hub,
        device=args.device,
        vad_model="fsmn-vad",
        vad_kwargs={"max_single_segment_time": 30000},
        ncpu=args.ncpu,
        trust_remote_code=True,
        disable_update=True,
    )
    load_seconds = time.perf_counter() - load_start
    print(f"model ready in {load_seconds:.1f}s", flush=True)

    results: list[dict[str, Any]] = []
    total_audio = 0.0
    total_wall = 0.0

    for index, row in enumerate(rows):
        audio_path = row["_audio"]
        wav, sr = sf.read(audio_path, dtype="float32", always_2d=True)
        mono = wav.mean(axis=1)
        duration = len(mono) / sr
        if args.repeat > 1:
            mono = np.tile(mono, args.repeat)
            duration *= args.repeat
        # AutoModel accepts a path; write the repeated signal once.
        target = audio_path
        if args.repeat > 1:
            target = f"{audio_path}.repeat{args.repeat}.wav"
            sf.write(target, mono, sr)

        kwargs: dict[str, Any] = {"input": target, "cache": {}, "batch_size": 1}
        if args.language:
            kwargs["language"] = args.language
        if args.batch_size_s:
            kwargs["batch_size_s"] = args.batch_size_s

        start = time.perf_counter()
        output = model.generate(**kwargs)
        wall = time.perf_counter() - start
        text = (output[0].get("text") or "").strip()
        text = re.sub(r"<\|[^|]*\|>", "", text).strip()

        if target != audio_path:
            os.unlink(target)

        reference = row.get("text") or ""
        item = {
            "audio": audio_path,
            "duration_s": round(duration, 3),
            "wall_s": round(wall, 3),
            "rtf": round(wall / duration, 4) if duration else None,
            "text": text,
            "cer": round(cer(reference, text), 4) if reference else None,
        }
        results.append(item)
        total_audio += duration
        total_wall += wall
        progress = f"{index + 1}/{len(rows)} rtf={item['rtf']}"
        if item["cer"] is not None:
            progress += f" cer={item['cer']}"
        print(f"{progress} dur={duration:.1f}s wall={wall:.1f}s", flush=True)

    scored = [item for item in results if item["cer"] is not None]
    summary = {
        "model": args.model,
        "device": args.device,
        "files": len(results),
        "load_seconds": round(load_seconds, 2),
        "total_audio_s": round(total_audio, 2),
        "total_wall_s": round(total_wall, 2),
        "rtf": round(total_wall / total_audio, 4) if total_audio else None,
        "mean_cer": round(float(np.mean([item["cer"] for item in scored])), 4)
        if scored
        else None,
        "peak_rss_mb": round(peak_rss_mb(), 1),
        "gate": "pass" if total_audio and total_wall / total_audio <= 0.5 else "fail",
    }

    print("\n=== summary ===")
    for key, value in summary.items():
        print(f"{key}: {value}")

    if args.out:
        Path(args.out).write_text(
            json.dumps(
                {"summary": summary, "results": results}, ensure_ascii=False, indent=2
            ),
            encoding="utf-8",
        )
    return 0 if summary["gate"] == "pass" else 2


if __name__ == "__main__":
    raise SystemExit(main())
