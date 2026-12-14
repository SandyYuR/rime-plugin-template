#!/usr/bin/env python3
"""Package a prebuilt librime.so into the shared engine artifact layout.

The template repository publishes the Evo engine, while the Zhongzhou engine is
built by SandyYuR/librime's own downstream/android scripts. Both sides emit the
same layout, so frontends, mirrors and release tooling can treat them the same
way:

    <output>/librime-<commit8>-<abi>.so
    <output>/engine-manifest.json
    <output>/SHA256SUMS
    <output>/licenses/<component>/<license file>

engine-manifest.json keeps the key set produced by librime's
downstream/android/package_engine.py. Engine-specific build inputs live inside
source_manifest, so a reader can use the same top-level fields for both engines.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess

DEFAULT_SONAME = "librime.so"
ENTRY_SYMBOL = "rime_get_api"
CHECKSUM_FILE = "SHA256SUMS"
MAX_ENGINE_BYTES = 96 * 1024 * 1024
# Android's platform libraries only; anything else would fail to load on device.
ALLOWED_NEEDED = {"libandroid.so", "libc.so", "libdl.so", "liblog.so", "libm.so", "libz.so"}
ALLOWED_LOAD_ALIGNMENT = 16384
ABI_MACHINES = {
    "armeabi-v7a": "ARM",
    "arm64-v8a": "AArch64",
    "x86": "Intel 80386",
    "x86_64": "Advanced Micro Devices X86-64",
}
LICENSE_PREFIXES = ("license", "copying", "notice", "copyright")


def sha256(path):
    with Path(path).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def run(*args, capture=False):
    command = [str(value) for value in args]
    if capture:
        return subprocess.check_output(command, text=True, stderr=subprocess.STDOUT)
    subprocess.run(command, check=True)


def ndk_tools(ndk):
    host = {"Windows": "windows-x86_64", "Linux": "linux-x86_64",
            "Darwin": "darwin-x86_64"}.get(platform.system())
    if host is None:
        raise SystemExit(f"Unsupported build host: {platform.system()}")
    suffix = ".exe" if os.name == "nt" else ""
    root = Path(ndk) / "toolchains/llvm/prebuilt" / host
    if not root.is_dir():
        raise SystemExit(f"Missing NDK LLVM toolchain: {root}")
    return root, suffix


def validate_elf(headers, segments, abi, size):
    if size <= 0 or size > MAX_ENGINE_BYTES:
        raise SystemExit(f"Engine size is outside the 96 MiB limit: {size} bytes")
    if not re.search(r"^\s*Type:\s+DYN(?:\s|$)", headers, re.MULTILINE):
        raise SystemExit("Engine ELF type is not ET_DYN")
    expected_machine = ABI_MACHINES[abi]
    if not re.search(rf"^\s*Machine:\s+{re.escape(expected_machine)}\s*$", headers, re.MULTILINE):
        raise SystemExit(f"Wrong ELF machine for {abi}, expected {expected_machine}")
    program_headers = []
    for line in segments.splitlines():
        fields = line.split()
        if not fields or fields[0] not in ("LOAD", "GNU_STACK"):
            continue
        if len(fields) < 8:
            raise SystemExit(f"Malformed program header: {line}")
        try:
            alignment = int(fields[-1], 16)
        except ValueError as error:
            raise SystemExit(f"Malformed program-header alignment: {line}") from error
        program_headers.append((fields[0], set("".join(fields[6:-1])), alignment))
    loads = [header for header in program_headers if header[0] == "LOAD"]
    if not loads:
        raise SystemExit("Engine has no LOAD segments")
    if any("W" in flags and "E" in flags for _, flags, _ in loads):
        raise SystemExit("Engine contains a writable and executable LOAD segment")
    load_alignments = [alignment for _, _, alignment in loads]
    if min(load_alignments) < ALLOWED_LOAD_ALIGNMENT:
        raise SystemExit(f"Engine is not 16 KiB page aligned: {sorted(set(load_alignments))}")
    stacks = [header for header in program_headers if header[0] == "GNU_STACK"]
    if len(stacks) != 1 or "E" in stacks[0][1]:
        raise SystemExit("Engine has a missing or executable GNU_STACK")
    return load_alignments


def validate_dynamic(dynamic, abi, soname):
    needed = re.findall(r"Shared library: \[([^]]+)]", dynamic)
    if not set(needed) <= ALLOWED_NEEDED:
        raise SystemExit(f"Engine needs libraries outside the Android platform set: {needed}")
    if any(key in dynamic for key in ("RPATH", "RUNPATH", "TEXTREL")):
        raise SystemExit("Engine has RPATH, RUNPATH or TEXTREL entries")
    sonames = re.findall(r"Library soname: \[([^]]+)]", dynamic)
    if sonames != [soname]:
        raise SystemExit(f"Unexpected SONAME: {sonames}, expected {soname}")
    return needed, sonames[0]


def copy_licenses(directories, files, destination):
    """Collect the license texts that ship with an engine artifact."""
    destination.mkdir(parents=True, exist_ok=True)
    copied = 0
    for name, directory in directories:
        source = Path(directory)
        if not source.is_dir():
            raise SystemExit(f"License directory is missing: {source}")
        for path in sorted(source.iterdir()):
            if not path.is_file() or not path.name.lower().startswith(LICENSE_PREFIXES):
                continue
            target = destination / name
            target.mkdir(parents=True, exist_ok=True)
            shutil.copy2(path, target / path.name)
            copied += 1
    for name, file in files:
        path = Path(file)
        if not path.is_file():
            raise SystemExit(f"License file is missing: {path}")
        target = destination / name
        target.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, target / path.name)
        copied += 1
    if not copied:
        raise SystemExit("No license files were collected for the engine artifact")
    return copied


def checksum_files(root, library, manifest, licenses):
    entries = {}
    for path in (library, manifest, *sorted(licenses.rglob("*"))):
        path = Path(path)
        if not path.is_file():
            continue
        relative = path.relative_to(root).as_posix()
        entries[relative] = sha256(path)
    output = root / CHECKSUM_FILE
    output.write_text("".join(f"{entries[name]}  {name}\n" for name in sorted(entries)),
                      encoding="utf-8", newline="\n")
    return output


def packaging_abi(abi):
    if abi not in ABI_MACHINES:
        raise SystemExit(f"Unsupported ABI: {abi}")
    return abi


def parse_pairs(values, label):
    pairs = []
    for value in values or ():
        if "=" not in value:
            raise SystemExit(f"{label} expects name=value, got: {value}")
        name, _, item = value.partition("=")
        if not name or not item:
            raise SystemExit(f"{label} expects name=value, got: {value}")
        pairs.append((name, item))
    return pairs


def package(args):
    library_input = Path(args.library).resolve()
    if not library_input.is_file():
        raise SystemExit(f"Missing engine library: {library_input}")
    abi = packaging_abi(args.abi)
    if not re.fullmatch(r"[0-9a-f]{40}", args.commit):
        raise SystemExit("--commit must be a full lowercase Git object ID")
    output = Path(args.output).resolve()
    output.mkdir(parents=True, exist_ok=True)

    tools, suffix = ndk_tools(os.environ.get("ANDROID_NDK_ROOT") or args.ndk_root)
    library = output / f"librime-{args.commit[:8]}-{abi}.so"
    shutil.copy2(library_input, library)
    run(tools / "bin" / f"llvm-strip{suffix}", "--strip-unneeded", library)

    readelf = tools / "bin" / f"llvm-readelf{suffix}"
    needed, soname = validate_dynamic(run(readelf, "-dW", library, capture=True), abi, args.soname)
    headers = run(readelf, "-hW", library, capture=True)
    segments = run(readelf, "-lW", library, capture=True)
    load_alignments = validate_elf(headers, segments, abi, library.stat().st_size)
    symbols = run(tools / "bin" / f"llvm-nm{suffix}", "-D", "--defined-only", library, capture=True)
    exports = {line.split()[-1].split("@", 1)[0] for line in symbols.splitlines() if line.strip()}
    if ENTRY_SYMBOL not in exports:
        raise SystemExit(f"Engine does not export {ENTRY_SYMBOL}: {sorted(exports)[:8]}")

    components = dict(parse_pairs(args.component, "--component"))
    plugins = [value for value in (args.plugin or ()) if value]
    source_manifest = {
        "engine": args.engine_id,
        "components": components,
        "plugins": plugins,
    }
    record = {
        "schema_version": 1,
        "repository": args.repository,
        "librime_commit": args.commit,
        "librime_version": args.version,
        "source_tree": args.source_tree or args.commit,
        "abi": abi,
        "android_api": args.android_api,
        "ndk": args.ndk,
        "cmake": args.cmake,
        "soname": soname,
        "entry_symbol": ENTRY_SYMBOL,
        "needed_libraries": needed,
        "minimum_load_alignment": min(load_alignments),
        "sha256": sha256(library),
        "bytes": library.stat().st_size,
        "source_manifest": source_manifest,
        # The Evo engine builds its dependencies from submodules, so no pinned
        # archives are linked here. The Zhongzhou engine fills this map instead.
        "input_archives_sha256": dict(parse_pairs(args.input_archive, "--input-archive")),
    }
    manifest = output / "engine-manifest.json"
    manifest.write_text(json.dumps(record, indent=2, ensure_ascii=False) + "\n",
                        encoding="utf-8", newline="\n")
    licenses = output / "licenses"
    if licenses.exists():
        shutil.rmtree(licenses)
    copy_licenses(parse_pairs(args.license_dir, "--license-dir"),
                  parse_pairs(args.license_file, "--license-file"), licenses)
    checksum_files(output, library, manifest, licenses)
    print(json.dumps({"engine": args.engine_id, "library": str(library),
                      "sha256": record["sha256"], "bytes": record["bytes"]}))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--library", required=True, help="Prebuilt librime.so to package")
    parser.add_argument("--output", required=True, help="Artifact directory for this ABI")
    parser.add_argument("--abi", required=True)
    parser.add_argument("--engine-id", required=True, help="evo or zhongzhou")
    parser.add_argument("--repository", required=True, help="Engine source repository")
    parser.add_argument("--commit", required=True, help="Full engine commit object ID")
    parser.add_argument("--version", required=True, help="librime version from the engine sources")
    parser.add_argument("--source-tree", default="", help="Engine source tree object ID")
    parser.add_argument("--soname", default=DEFAULT_SONAME,
                        help="Expected SONAME recorded in the manifest")
    parser.add_argument("--ndk", required=True, help="NDK revision used for the build")
    parser.add_argument("--cmake", required=True, help="CMake version used for the build")
    parser.add_argument("--android-api", type=int, default=23)
    parser.add_argument("--ndk-root", default="", help="NDK root when ANDROID_NDK_ROOT is unset")
    parser.add_argument("--component", action="append", help="name=commit of a source component")
    parser.add_argument("--plugin", action="append", help="RIME_PLUGINS entry built into the engine")
    parser.add_argument("--input-archive", action="append", help="name=sha256 of a linked archive")
    parser.add_argument("--license-dir", action="append", help="name=directory with license files")
    parser.add_argument("--license-file", action="append", help="name=path of an extra license file")
    package(parser.parse_args())
