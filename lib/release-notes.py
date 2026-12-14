#!/usr/bin/env python3
"""Render the release notes for a run that shipped both engines and their APKs.

Usage: release-notes.py <artifacts directory> <version>
"""
import json
from pathlib import Path
import sys

FENCE = chr(96) * 3
TICK = chr(96)


def load_manifests(root):
    records = []
    for path in sorted(Path(root).rglob("engine-manifest.json")):
        records.append(json.loads(path.read_text(encoding="utf-8")))
    return records


def components(record):
    entries = (record.get("source_manifest") or {}).get("components") or {}
    items = []
    for name, commit in sorted(entries.items()):
        if name == "librime":
            continue
        items.append(f"{name} {commit[:8]}")
    return "，".join(items) or "—"


def engine_of(record):
    return (record.get("source_manifest") or {}).get("engine", "?")


def render(records, version):
    lines = [
        f"## v{version}",
        "",
        "一次运行并行产出 2 个引擎 × 2 种架构的插件 APK 与可被前端加载的引擎 "
        + TICK + "librime.so" + TICK + "。所有源码、插件和辅助依赖都在本次运行中从各自上游默认分支重新拉取。",
        "",
        "| 产物 | 说明 |",
        "| --- | --- |",
    ]
    for record in sorted(records, key=lambda item: (engine_of(item), item["abi"])):
        engine = engine_of(record)
        abi = record["abi"]
        commit = record["librime_commit"][:8]
        lines.append(
            f"| " + TICK + f"librime-{engine}-v{version}-{abi}.apk" + TICK
            + f" | {engine} 引擎插件 APK，{abi} |"
        )
        lines.append(
            f"| " + TICK + f"librime-{engine}-{commit}-{abi}.so" + TICK
            + f" | {engine} 引擎，SONAME 为 " + TICK + "librime.so" + TICK + f"，{abi} |"
        )
    lines += [
        "",
        "## 引擎版本",
        "",
        "| 引擎 | 架构 | librime 提交 | 版本 | 其他组件 |",
        "| --- | --- | --- | --- | --- |",
    ]
    for record in records:
        lines.append(
            f"| {engine_of(record)} | {record['abi']} | {record['librime_commit'][:8]} | "
            f"{record['librime_version']} | {components(record)} |"
        )
    lines += [
        "",
        "每个引擎的清单、许可证与校验和随 Actions Artifacts 中的 "
        + TICK + "engine-<引擎>-<架构>" + TICK + " 保留 90 天。",
        "APK 与引擎 " + TICK + ".so" + TICK + " 的加载方式、清单字段和目录结构见仓库 README。",
    ]
    return "\n".join(lines) + "\n"


def main(argv):
    if len(argv) != 3:
        raise SystemExit(__doc__)
    records = load_manifests(argv[1])
    if not records:
        raise SystemExit(f"No engine manifests found under {argv[1]}")
    sys.stdout.write(render(records, argv[2]))


if __name__ == "__main__":
    main(sys.argv)