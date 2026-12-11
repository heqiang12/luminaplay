#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
星幕 (LuminaPlay) 远程规则仓库 index.json 自动构建脚本。
用法：在规则仓库根目录执行 `python scripts/build_index.py`，
将自动扫描 plugins/*.json 并生成最新的 index.json（含 SHA-256 校验值）。
若存在 plugins_adult/ 目录，会额外生成独立的 index_adult.json。
"""

from __future__ import annotations

import datetime
import hashlib
import json
import os
from pathlib import Path
from typing import Any


def build_index(repo_root: Path, plugins_dir: Path) -> dict[str, Any]:
    if not plugins_dir.exists():
        raise FileNotFoundError(f"未找到插件目录: {plugins_dir}")

    entries: list[dict[str, Any]] = []
    for json_file in sorted(plugins_dir.glob("*.json")):
        # 统一按 LF 计算校验值：Windows 工作区是 CRLF，但 Git 远端按 .gitattributes 存 LF，
        # 若直接对本地字节做 sha256，客户端下载后会校验失败
        raw_bytes = json_file.read_bytes().replace(b"\r\n", b"\n")
        data = json.loads(raw_bytes.decode("utf-8"))
        sha256 = hashlib.sha256(raw_bytes).hexdigest()

        required_fields = ("id", "name", "version", "apiLevel", "engine")
        missing = [field for field in required_fields if field not in data]
        if missing:
            raise ValueError(f"{json_file.name} 缺少必填字段: {', '.join(missing)}")

        if data["id"] != json_file.stem:
            raise ValueError(f"{json_file.name} 的 id 与文件名不一致")

        # 引擎专属必填项：缺了客户端会静默搜不到结果
        engine_required = {
            "cms_json": ("config", "searchPath"),
            "xpath": ("config", "searchUrl"),
            "js_rule": ("config", "script"),
        }
        if data["engine"] in engine_required:
            section, field = engine_required[data["engine"]]
            value = (data.get(section) or {}).get(field)
            if not str(value or "").strip():
                raise ValueError(f"{json_file.name} 缺少 {section}.{field}")

        rel_path = os.path.relpath(json_file, repo_root).replace("\\", "/")
        entries.append(
            {
                "id": data["id"],
                "name": data["name"],
                "version": data["version"],
                "apiLevel": int(data["apiLevel"]),
                "engine": data["engine"],
                "categories": data.get("categories", ["movie", "tv", "anime"]),
                "author": data.get("author", ""),
                "description": data.get("description", ""),
                "file": rel_path,
                "sha256": sha256,
            }
        )

    return {
        "schemaVersion": 1,
        "updatedAt": datetime.datetime.now(datetime.timezone.utc)
        .replace(microsecond=0)
        .isoformat()
        .replace("+00:00", "Z"),
        "plugins": entries,
    }


def main() -> None:
    repo_root = Path(__file__).resolve().parent.parent
    targets = [("plugins", "index.json"), ("plugins_adult", "index_adult.json")]
    for dir_name, index_name in targets:
        plugins_dir = repo_root / dir_name
        if not plugins_dir.exists():
            continue
        index_data = build_index(repo_root, plugins_dir)
        output_file = repo_root / index_name
        output_file.write_text(
            json.dumps(index_data, ensure_ascii=False, indent=2) + "\n",
            encoding="utf-8",
        )
        print(f"成功生成 {output_file}，共收录 {len(index_data['plugins'])} 条规则。")


if __name__ == "__main__":
    main()
