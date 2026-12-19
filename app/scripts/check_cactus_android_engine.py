#!/usr/bin/env python3
"""Check the offline Android Cactus engine build without a device or APK.

Usage (from the repository root):
  python3 app/scripts/check_cactus_android_engine.py --build-root BUILD_ROOT

BUILD_ROOT contains build-arm64-v8a, build-armeabi-v7a, build-x86 and
build-x86_64 directories produced by CMake/NDK. Exits non-zero on any
mismatch. Only local readelf/nm/strings are used.
"""
from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

EXPECTED_EXPORTS = {"cactus_init", "cactus_complete", "cactus_destroy", "cactus_reset"}
ALLOWED_NEEDED = {"liblog.so", "libandroid.so", "libm.so", "libdl.so", "libc.so"}
FORBIDDEN_NEEDED = {"libcurl.so", "libmbedtls.so", "libmbedcrypto.so", "libmbedx509.so", "libc++_shared.so"}
FORBIDDEN_NETWORK_SYMBOLS = re.compile(
    r"^(socket|connect|getaddrinfo|getnameinfo|sendto|recvfrom|bind|listen|accept|"
    r"curl_.*|mbedtls_.*|SSL_.*)$"
)
FORBIDDEN_EXEC_SYMBOLS = re.compile(r"^(system|popen|fork|execve|execv|execvp|execl|posix_spawn)$")
FORBIDDEN_ENV_SYMBOLS = re.compile(r"^(getenv|secure_getenv|setenv|unsetenv|putenv)$")
FORBIDDEN_STRINGS = [
    "supabase",
    "104.198.76.3",
    "CACTUS_CLOUD_KEY",
    "CACTUS_CLOUD_API_KEY",
    "CACTUS_NO_CLOUD_TELE",
    "CACTUS_KV_WINDOW_SIZE",
    "CACTUS_KV_SINK_SIZE",
    "CACTUS_CAPTURE_",
    "CACTUS_PROFILE",
    "CACTUS_GATED_DELTANET_CHUNK_SIZE",
    "CACTUS_GATED_DELTANET_PREFILL_OLD",
    "CACTUS_DISABLE_SPLIT_PREFILL",
    "mbedtls",
    "libcurl",
]
ABI_MACHINES = {
    "armeabi-v7a": "ARM",
    "arm64-v8a": "AArch64",
    "x86": "Intel 80386",
    "x86_64": "Advanced Micro Devices X86-64",
}
DERIVED_SOURCES = {
    "cactus/engine/engine_model.cpp": [
        ("size_t window_size = context_size;", True),
        ("CACTUS_KV_WINDOW_SIZE", False),
        ("std::min(context_size, size_t(512))", False),
    ],
    "cactus/ffi/cactus_init.cpp": [
        ("cactus_engine_init(const char* model_path, size_t context_size", True),
        ("handle->model->init(model_path, context_size)", True),
        ("DEFAULT_CONTEXT_SIZE", False),
        ("CACTUS_NO_CLOUD_TELE", False),
    ],
    "cactus/ffi/cactus_complete.cpp": [
        ("cactus_engine_complete(", True),
        ("const bool cloud_eligible = false;", True),
        ("prompt.options.auto_handoff", False),
    ],
    "cactus/graph/graph_execute.cpp": [
        ("auto get_env_int = [](const char*, int fallback) -> int {", True),
        ("return fallback;", True),
        ("return std::string();", True),
        ("std::getenv", False),
    ],
    "cactus/kernel/kernel_deltanet.cpp": [
        ("const char* env_chunk = nullptr;", True),
        ("const char* force_old = nullptr;", True),
        ("std::getenv", False),
        ("CACTUS_GATED_DELTANET_", False),
    ],
    "cactus/models/model_gemma3n.cpp": [
        ("&& tokens.size() >= SPLIT_PREFILL_MIN_TOKENS;", True),
        ("std::getenv", False),
        ("CACTUS_DISABLE_SPLIT_PREFILL", False),
    ],
    "cactus/models/gemma4/model_gemma4.cpp": [
        ("&& tokens.size() >= SPLIT_PREFILL_MIN_TOKENS;", True),
        ("std::getenv", False),
        ("CACTUS_DISABLE_SPLIT_PREFILL", False),
    ],
}


class CheckFailure(RuntimeError):
    pass


def run(args: list[str]) -> str:
    env = {**os.environ, "LC_ALL": "C"}
    result = subprocess.run(args, check=False, capture_output=True, text=True, env=env)
    if result.returncode != 0:
        raise CheckFailure(f"{' '.join(args)} failed: {result.stderr.strip()}")
    return result.stdout


def readelf(args: list[str], path: Path) -> str:
    return run(["readelf", *args, str(path)])


def parse_machine(path: Path) -> str:
    for line in readelf(["-hW"], path).splitlines():
        if "Machine:" in line:
            return line.split("Machine:", 1)[1].strip()
    raise CheckFailure(f"{path}: no ELF Machine header")


def check_elf_flags(path: Path) -> None:
    dynamic = readelf(["-dW"], path)
    needed = set(re.findall(r"\(NEEDED\).*?\[([^\]]+)\]", dynamic))
    if needed - ALLOWED_NEEDED:
        raise CheckFailure(f"{path}: unexpected NEEDED {sorted(needed - ALLOWED_NEEDED)}")
    if needed & FORBIDDEN_NEEDED:
        raise CheckFailure(f"{path}: forbidden NEEDED {sorted(needed & FORBIDDEN_NEEDED)}")
    if "libcactus.so" not in dynamic:
        raise CheckFailure(f"{path}: missing SONAME libcactus.so")
    if "(RPATH)" in dynamic or "(RUNPATH)" in dynamic or "(TEXTREL)" in dynamic:
        raise CheckFailure(f"{path}: RPATH/RUNPATH/TEXTREL present")
    if "(BIND_NOW)" not in dynamic and not re.search(r"FLAGS_1.*NOW", dynamic):
        raise CheckFailure(f"{path}: BIND_NOW missing")

    relro_found = False
    stack_found = False
    for line in readelf(["-lW"], path).splitlines():
        fields = line.split()
        if not fields:
            continue
        if fields[0] == "LOAD":
            if int(fields[-1], 16) < 0x4000:
                raise CheckFailure(f"{path}: LOAD alignment below 16 KB: {line.strip()}")
        elif fields[0] == "GNU_RELRO":
            relro_found = True
        elif fields[0] == "GNU_STACK":
            stack_found = True
            if len(fields) < 2 or fields[-2] != "RW":
                raise CheckFailure(f"{path}: GNU_STACK missing or not RW: {line.strip()}")
    if not relro_found:
        raise CheckFailure(f"{path}: GNU_RELRO missing")
    if not stack_found:
        raise CheckFailure(f"{path}: GNU_STACK missing")


def check_libcactus(path: Path) -> None:
    if parse_machine(path) != "AArch64":
        raise CheckFailure(f"{path}: not AArch64")
    check_elf_flags(path)

    exports: dict[str, str] = {}
    for line in run(["nm", "-D", "--defined-only", str(path)]).splitlines():
        fields = line.split()
        if len(fields) >= 2:
            name = fields[-1].split("@")[0]
            kind = fields[-2] if len(fields) >= 3 else "?"
            exports[name] = kind
    if set(exports) != EXPECTED_EXPORTS:
        raise CheckFailure(f"{path}: exports {sorted(exports)}, expected {sorted(EXPECTED_EXPORTS)}")
    non_functions = {name: kind for name, kind in exports.items() if kind != "T"}
    if non_functions:
        raise CheckFailure(f"{path}: unexpected non-function visible exports {non_functions}")

    for line in run(["nm", "-D", "--undefined-only", str(path)]).splitlines():
        name = line.split()[-1].split("@")[0]
        if (
            FORBIDDEN_NETWORK_SYMBOLS.match(name)
            or FORBIDDEN_EXEC_SYMBOLS.match(name)
            or FORBIDDEN_ENV_SYMBOLS.match(name)
        ):
            raise CheckFailure(f"{path}: forbidden imported symbol {name}")

    strings = run(["strings", str(path)])
    strings_lower = strings.lower()
    for token in FORBIDDEN_STRINGS:
        if token.startswith("CACTUS_"):
            hit = token in strings
        else:
            hit = token.lower() in strings_lower
        if hit:
            raise CheckFailure(f"{path}: forbidden string {token!r}")

    # Local symbols prove the real patched engine objects are linked, not a
    # four-export stub.
    local_symbols = set()
    for line in run(["nm", "--defined-only", str(path)]).splitlines():
        fields = line.split()
        if len(fields) >= 3:
            local_symbols.add(fields[-1].split("@")[0])
    for required in ("cactus_engine_init", "cactus_engine_complete"):
        if required not in local_symbols:
            raise CheckFailure(f"{path}: missing real engine symbol {required}")
    if not any("cpu_has_i8mm" in name for name in local_symbols):
        raise CheckFailure(f"{path}: missing runtime cpu_has_i8mm symbol")


def check_generated_sources(build_root: Path) -> None:
    arm64 = build_root / "build-arm64-v8a" / "cactus"
    derived_root = arm64 / "derived"
    source_dirs = sorted((arm64 / "source").glob("jacobi-*"))
    if len(source_dirs) != 1:
        raise CheckFailure(f"expected one extracted jacobi source tree, found {len(source_dirs)}")
    source_root = source_dirs[0]
    obj_dir = arm64 / "CMakeFiles" / "cactus.dir"
    ninja_path = build_root / "build-arm64-v8a" / "build.ninja"
    if not ninja_path.is_file():
        raise CheckFailure(f"missing build manifest {ninja_path}")
    ninja = ninja_path.read_text(encoding="utf-8")
    if "cactus/libcactus.so" not in ninja:
        raise CheckFailure(f"{ninja_path}: missing cactus/libcactus.so link target")

    for rel, rules in DERIVED_SOURCES.items():
        path = derived_root / rel
        if not path.is_file():
            raise CheckFailure(f"missing generated source {path}")
        text = path.read_text(encoding="utf-8")
        for needle, expected in rules:
            present = needle in text
            if present != expected:
                state = "missing" if expected else "still present"
                raise CheckFailure(f"{path}: {state}: {needle!r}")
        obj = obj_dir / "derived" / f"{rel}.o"
        if not obj.is_file():
            raise CheckFailure(f"missing derived object {obj}")
        if f"derived/{rel}" not in ninja:
            raise CheckFailure(f"{ninja_path}: missing derived source reference derived/{rel}")
        original_obj = obj_dir / "source" / source_root.name / f"{rel}.o"
        if original_obj.exists():
            raise CheckFailure(f"unexpected original object {original_obj} (derived copy not compiled)")

    libcactus = arm64 / "libcactus.so"
    if not libcactus.is_file():
        raise CheckFailure(f"missing {libcactus}")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--build-root", required=True, type=Path)
    args = parser.parse_args()
    build_root = args.build_root.resolve()
    if not build_root.is_dir():
        raise CheckFailure(f"build root not found: {build_root}")
    for tool in ("readelf", "nm", "strings"):
        if shutil.which(tool) is None:
            raise CheckFailure(f"required tool not found: {tool}")

    for abi, machine in ABI_MACHINES.items():
        abi_dir = build_root / f"build-{abi}"
        omittsmp3 = abi_dir / "libomittsmp3.so"
        if not omittsmp3.is_file():
            raise CheckFailure(f"missing {omittsmp3}")
        actual_machine = parse_machine(omittsmp3)
        if actual_machine != machine:
            raise CheckFailure(f"{omittsmp3}: expected machine {machine}, got {actual_machine}")
        expected_cactus = abi_dir / "cactus" / "libcactus.so"
        if abi == "arm64-v8a":
            if not expected_cactus.is_file():
                raise CheckFailure(f"missing {expected_cactus}")
        elif expected_cactus.exists():
            raise CheckFailure(f"unexpected {expected_cactus}: Cactus must be arm64-only")

    cactus_copies = sorted(build_root.rglob("libcactus.so"))
    if cactus_copies != [build_root / "build-arm64-v8a" / "cactus" / "libcactus.so"]:
        raise CheckFailure(f"expected exactly one libcactus.so, found {cactus_copies}")
    if list(build_root.rglob("libcactus_util.so")):
        raise CheckFailure("unexpected libcactus_util.so (old engine artifact)")

    check_libcactus(cactus_copies[0])
    check_generated_sources(build_root)
    print("cactus android engine check: ok")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except CheckFailure as exc:
        print(f"cactus android engine check: FAIL: {exc}", file=sys.stderr)
        sys.exit(1)
