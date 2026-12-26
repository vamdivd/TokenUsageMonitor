#!/usr/bin/env python3
"""
Publish the built Universal TokenUsageMonitor.app to the user's Private Gist Release Channel
so all synced Macs running v1.4.0+ can self-upgrade in 1 click without copying DMG files.

Reads local owner-only credentials from ~/Library/Application Support/TokenUsageMonitor/.gist-credentials.json
and syncGistId from macOS UserDefaults (com.growthos.token-usage-monitor) without ever printing secrets.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import plistlib
import re
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request
from typing import Any, Dict, List, Optional

MANIFEST_FILE = "01-release-manifest.json"
RELEASE_MARKER = "Token Usage Monitor · Private App Release Channel"
CHUNK_PREFIX = "release-part-"
CHUNK_SIZE = 850_000


def load_local_token() -> str:
    env_tok = os.environ.get("TOKEN_USAGE_GIST_TOKEN", "").strip()
    if env_tok:
        return env_tok
    mac_cred = os.path.expanduser("~/Library/Application Support/TokenUsageMonitor/.gist-credentials.json")
    if os.path.exists(mac_cred):
        with open(mac_cred, "r", encoding="utf-8") as f:
            return str((json.load(f) or {}).get("token") or "").strip()
    cli_cred = os.path.expanduser("~/.config/token-usage-monitor/credentials.json")
    if os.path.exists(cli_cred):
        with open(cli_cred, "r", encoding="utf-8") as f:
            return str((json.load(f) or {}).get("token") or "").strip()
    return ""


def load_sync_gist_id() -> str:
    env_gid = os.environ.get("TOKEN_USAGE_GIST_ID", "").strip()
    if env_gid:
        return env_gid
    try:
        out = subprocess.check_output(
            ["defaults", "read", "com.growthos.token-usage-monitor", "syncGistId"],
            stderr=subprocess.DEVNULL,
            text=True,
        ).strip()
        if out:
            return out
    except Exception:
        pass
    return ""


def gh_request(url: str, method: str, token: str, payload: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
    headers = {
        "Accept": "application/vnd.github+json",
        "Authorization": f"Bearer {token}",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "TokenUsageMonitor-Publisher/1.4",
    }
    data = None
    if payload is not None:
        headers["Content-Type"] = "application/json; charset=utf-8"
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=60) as resp:
        return json.loads(resp.read().decode("utf-8"))


def is_private_channel(meta: Dict[str, Any], *, release: bool) -> bool:
    if meta.get("public") is not False:
        return False
    files = meta.get("files") or {}
    is_release = "Private App Release Channel" in (meta.get("description") or "") or "00-RELEASE.md" in files
    has_devices = any(k.startswith("token-usage-device-") for k in files)
    return is_release and not has_devices if release else not is_release


def checked_channel(token: str, gist_id: str, *, release: bool) -> Dict[str, Any]:
    if not re.fullmatch(r"[0-9a-fA-F]+", gist_id):
        raise ValueError("Gist ID 格式无效")
    meta = gh_request(f"https://api.github.com/gists/{gist_id}", "GET", token)
    if not is_private_channel(meta, release=release):
        raise ValueError("目标 Gist 的可见性或通道类型不符，已取消发布")
    return meta


def discover_sync_or_release_gist(token: str, marker: str, file_prefix: str = "") -> str:
    headers = {
        "Accept": "application/vnd.github+json",
        "Authorization": f"Bearer {token}",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "TokenUsageMonitor-Publisher/1.4",
    }
    req = urllib.request.Request("https://api.github.com/gists?per_page=100", headers=headers, method="GET")
    with urllib.request.urlopen(req, timeout=30) as resp:
        items = json.loads(resp.read().decode("utf-8"))
    for it in items if isinstance(items, list) else []:
        if not is_private_channel(it, release=marker == RELEASE_MARKER):
            continue
        desc = str(it.get("description") or "")
        files = it.get("files") or {}
        if marker in desc or (file_prefix and any(k.startswith(file_prefix) for k in files)):
            return str(it.get("id") or "")
    return ""


def main() -> int:
    ap = argparse.ArgumentParser(description="将最新通用版 TokenUsageMonitor.app 发布至私密 Gist 更新通道")
    ap.add_argument(
        "--app",
        default=os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "dist", "TokenUsageMonitor.app"),
        help="待发布的 .app 路径",
    )
    ap.add_argument("--notes", default="支持应用内一键在线升级、周限额配速预测与会话上下文膨胀诊断", help="更新说明")
    args = ap.parse_args()

    app_path = os.path.abspath(args.app)
    info_plist = os.path.join(app_path, "Contents", "Info.plist")
    if not os.path.exists(info_plist):
        print(f"错误: 未找到应用包 {app_path}，请先运行 package_dmg.sh", file=sys.stderr)
        return 1

    with open(info_plist, "rb") as f:
        plist = plistlib.load(f)
    version = str(plist.get("CFBundleShortVersionString") or "1.4.0")
    build_num = int(plist.get("CFBundleVersion") or 1)

    token = load_local_token()
    if not token:
        print("错误: 未找到本机已绑定的 GitHub Gist Token，请先在应用设置中连接 GitHub。", file=sys.stderr)
        return 1

    sync_gist_id = load_sync_gist_id() or discover_sync_or_release_gist(
        token, "Token Usage Monitor · Multi-Device", "token-usage-device-"
    )
    if not sync_gist_id:
        print("错误: 未找到关联的私密同步账本 Gist。", file=sys.stderr)
        return 1

    checked_channel(token, sync_gist_id, release=False)
    with tempfile.TemporaryDirectory() as tmp:
        zip_path = os.path.join(tmp, "TokenUsageMonitor.zip")
        subprocess.check_call(["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", app_path, zip_path])
        with open(zip_path, "rb") as f:
            zip_bytes = f.read()

    if not 0 < len(zip_bytes) <= 60 * 1024 * 1024:
        raise ValueError("更新包大小应在 1 字节至 60 MiB 之间")
    sha256_hex = hashlib.sha256(zip_bytes).hexdigest()
    b64_text = base64.b64encode(zip_bytes).decode("ascii")
    chunks: List[str] = [b64_text[i : i + CHUNK_SIZE] for i in range(0, len(b64_text), CHUNK_SIZE)]

    print(f"==> [1/3] 已打包 v{version} (Build {build_num}) | ZIP={len(zip_bytes)/1024/1024:.2f} MB | 分片={len(chunks)} 个 | SHA-256={sha256_hex[:16]}…")

    release_gist_id = discover_sync_or_release_gist(token, RELEASE_MARKER)
    files_payload: Dict[str, Any] = {
        "00-RELEASE.md": {
            "content": f"# Token Usage Monitor Private Release Channel\nVersion: v{version} (Build {build_num})\nSHA-256: `{sha256_hex}`\nChunks: {len(chunks)}\n"
        }
    }
    for i, c in enumerate(chunks):
        files_payload[f"{CHUNK_PREFIX}{i:02d}.b64"] = {"content": c}

    print("==> [2/3] 正在上传分片至私密更新通道 Gist…")
    if release_gist_id:
        existing = checked_channel(token, release_gist_id, release=True)
        for old_k in (existing.get("files") or {}).keys():
            if old_k.startswith(CHUNK_PREFIX) and old_k not in files_payload:
                files_payload[old_k] = None
        gh_request(f"https://api.github.com/gists/{release_gist_id}", "PATCH", token, {"files": files_payload})
    else:
        created = gh_request(
            "https://api.github.com/gists",
            "POST",
            token,
            {"description": RELEASE_MARKER, "public": False, "files": files_payload},
        )
        release_gist_id = created["id"]

    manifest = {
        "schemaVersion": 1,
        "version": version,
        "build": build_num,
        "releaseGistId": release_gist_id,
        "sha256": sha256_hex,
        "zipSizeBytes": len(zip_bytes),
        "chunkCount": len(chunks),
        "publishedAtEpoch": time.time(),
        "publishedBy": socket.gethostname().replace(".local", ""),
        "notes": args.notes,
    }

    print("==> [3/3] 正在更新同步账本版本清单 01-release-manifest.json…")
    gh_request(
        f"https://api.github.com/gists/{sync_gist_id}",
        "PATCH",
        token,
        {"files": {MANIFEST_FILE: {"content": json.dumps(manifest, ensure_ascii=False, indent=2)}}},
    )
    print(f"发布完成: v{version} (Build {build_num}) 已推送至私密更新通道 ({release_gist_id[:8]}…)，其他 Mac 可一键升级！")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
