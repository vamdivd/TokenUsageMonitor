#!/usr/bin/env python3
"""
Standalone zero-dependency multi-device Gist sync agent for TokenUsageMonitor.
Works on Linux, Windows, and macOS (Python 3.8+ standard library only).

Usage on any machine (Linux dev box / Windows / headless Mac):
  export TOKEN_USAGE_GIST_TOKEN="ghp_xxx..."   # only `gist` scope needed
  python3 sync_agent.py --gist-id <GIST_ID> --device-name "Office-Linux"
"""

from __future__ import annotations

import argparse
import datetime as dt
import getpass
import glob
import hashlib
import json
import os
import platform
import re
import select
import shutil
import socket
import sqlite3
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from collections import defaultdict
from typing import Any, Dict, List, Optional, Tuple

FILE_PREFIX = "token-usage-device-"
PARTNER_PREFERENCE_FILE = "03-antigravity-partner-quota.json"
GIST_MARKER = "Token Usage Monitor"
TOKEN_NEW_URL = "https://github.com/settings/tokens/new?description=TokenUsageMonitor%20Sync&scopes=gist"
SCHEMA_VERSION = 1
UUID_RE = re.compile(r"([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})", re.I)
SECRET_RE = re.compile(
    r"(sk-[A-Za-z0-9_-]{12,}|gh[pousr]_[A-Za-z0-9]{12,}|github_pat_[A-Za-z0-9_]{16,}"
    r"|eyJ[A-Za-z0-9_-]{8,}(?:\.[A-Za-z0-9_-]*)*"
    r"|(?:token|secret|password|apikey|api_key)\s*[:=]\s*[A-Za-z0-9._-]{12,})",
    re.I,
)


def parse_ts_epoch(val: Any, fallback: float) -> float:
    if isinstance(val, (int, float)) and val > 0:
        return val / 1000.0 if val > 1e11 else float(val)
    if isinstance(val, str) and val.strip():
        s = val.strip()
        if s.endswith("Z"):
            s = s[:-1] + "+00:00"
        try:
            d = dt.datetime.fromisoformat(s)
            if d.tzinfo is None:
                d = d.replace(tzinfo=dt.timezone.utc)
            return d.timestamp()
        except ValueError:
            pass
    return fallback


def clean_and_redact_title(title: str) -> str:
    t = (title or "").strip()
    if "%" in t:
        try:
            t = urllib.parse.unquote(t)
        except Exception:
            pass
    if t.startswith("file://"):
        t = t[7:]
    home = os.path.expanduser("~").rstrip("/\\")
    if home and t.startswith(home):
        t = "~" + t[len(home):]
    t = t.replace("\n", " ").replace("\\#", "#").replace("\\*", "*").replace("\\[", "[").replace("\\_", "_")
    t = t.lstrip("# ").strip()
    s = SECRET_RE.sub("***", t)
    s = re.sub(r"\?[^\s#]+", "", s).strip()
    return s[:64]


def redact_title(title: str) -> str:
    return clean_and_redact_title(title)


def normalize_project(raw_path: str) -> Tuple[str, str]:
    p = (raw_path or "").strip()
    if p.startswith("["):
        try:
            arr = json.loads(p)
            p = arr[0] if isinstance(arr, list) and arr else ""
        except Exception:
            pass
    if p.startswith("file://"):
        p = urllib.parse.unquote(urllib.parse.urlparse(p).path or "")
    else:
        p = urllib.parse.unquote(p)
    p = p.rstrip("/\\")
    if not p:
        return ("未关联项目", "")
    if re.match(r"^(/private)?/tmp/gr-[A-Za-z0-9_-]+$", p):
        return ("Gemini 代码评审", "/tmp/gr-*")
    if re.search(r"/Documents/Codex/\d{4}-\d{2}-\d{2}(/|$)", p):
        return ("Codex 临时对话", "~/Documents/Codex/<日期>/*")
    if "/.gemini/antigravity/brain/" in p and p.endswith("/scratch"):
        return ("未关联项目", "")
    if p.endswith("/.gemini/antigravity/scratch"):
        return ("Antigravity Scratch", "~/.gemini/antigravity/scratch")

    home = os.path.expanduser("~").rstrip("/\\")
    if home and p == home:
        return ("主目录", "~")
    disp = "~" + p[len(home):] if home and p.startswith(home) else p
    disp = re.sub(r"^/(Users|home)/[^/]+", "~", disp)
    parts = [x for x in re.split(r"[/\\]", p) if x]
    if not parts:
        return ("根目录", disp)
    generic = {"work", "src", "main", "master", "app", "repo", "trunk"}
    if len(parts) >= 2 and parts[-1].lower() in generic:
        short = f"{parts[-2]}/{parts[-1]}"
    elif len(parts) >= 3 and parts[-2].lower() == "work":
        short = f"{parts[-3]}/{parts[-1]}"
    else:
        short = parts[-1]
    return (short, disp)


def default_device_identity(custom_id: str = "", custom_name: str = "", *, persist: bool = True) -> Tuple[str, str]:
    cfg_dir = os.path.expanduser("~/.config/token-usage-monitor")
    id_file = os.path.join(cfg_dir, "device.json")
    saved: Dict[str, str] = {}
    if os.path.exists(id_file):
        try:
            with open(id_file, "r", encoding="utf-8") as f:
                saved = json.load(f)
        except Exception:
            pass

    host = socket.gethostname().replace(".local", "") or "device"
    dev_id = custom_id or saved.get("device_id") or hashlib.sha256(f"{host}:{os.path.expanduser('~')}".encode()).hexdigest()[:8]
    dev_id = "".join(c for c in dev_id.lower() if c.isalnum() or c == "-")[:24] or "dev"
    dev_name = custom_name or saved.get("device_name") or host

    if persist and (dev_id != saved.get("device_id") or dev_name != saved.get("device_name")):
        try:
            os.makedirs(cfg_dir, exist_ok=True)
            with open(id_file, "w", encoding="utf-8") as f:
                json.dump({"device_id": dev_id, "device_name": dev_name}, f, ensure_ascii=False)
        except Exception:
            pass
    return (dev_id, dev_name)


def _parse_agy_groups(groups: List[Dict[str, Any]], plan: str, now_ep: float) -> Tuple[Optional[Dict[str, Any]], Optional[Dict[str, Any]]]:
    gem_5h, gem_wk = None, None
    p3p_5h, p3p_wk = None, None
    for g in groups:
        gname = str(g.get("displayName") or g.get("name") or "").lower()
        for b in g.get("buckets") or []:
            bid = str(b.get("bucketId") or b.get("id") or "").lower()
            wstr = str(b.get("window") or "").lower()
            rem_raw = b.get("remainingFraction")
            if rem_raw is None:
                rem_raw = b.get("remaining_fraction", 1.0)
            used = max(0.0, min(100.0, (1.0 - float(rem_raw)) * 100.0))
            is_wk = wstr == "weekly" or bid.endswith("-weekly")
            wmin = 10080 if is_wk else 300
            rst = parse_ts_epoch(b.get("resetTime") or b.get("reset_time"), 0.0) or None
            win = (used, wmin, rst)
            is_3p = bid.startswith("3p-") or "claude" in gname or "gpt" in gname
            if is_3p:
                if is_wk:
                    p3p_wk = win
                else:
                    p3p_5h = win
            else:
                if is_wk:
                    gem_wk = win
                else:
                    gem_5h = win

    def pack(p: Optional[Tuple[float, int, Optional[float]]], s: Optional[Tuple[float, int, Optional[float]]]) -> Optional[Dict[str, Any]]:
        main = p or s
        if not main:
            return None
        out: Dict[str, Any] = {
            "observedAtEpoch": now_ep,
            "planType": plan,
            "usedPercent": main[0],
            "windowMinutes": main[1],
            "resetsAtEpoch": main[2],
        }
        if p and s:
            out["secondaryUsedPercent"] = s[0]
            out["secondaryWindowMinutes"] = s[1]
            out["secondaryResetsAtEpoch"] = s[2]
        return out

    return (pack(gem_5h, gem_wk), pack(p3p_5h, p3p_wk))


def query_local_agy_quotas() -> Tuple[Optional[Dict[str, Any]], Optional[Dict[str, Any]]]:
    candidates = []
    for ddir in ("~/.gemini/antigravity/daemon", "~/.gemini/antigravity-cli/daemon"):
        for fp in glob.glob(os.path.join(os.path.expanduser(ddir), "*.json")):
            try:
                candidates.append((os.path.getmtime(fp), fp))
            except OSError:
                pass
    for _, fp in sorted(candidates, reverse=True):
        try:
            with open(fp, "r", encoding="utf-8") as f:
                info = json.load(f)
            port = int(info.get("httpPort") or 0)
            csrf = str(info.get("csrfToken") or "")
            if port <= 0 or not csrf:
                continue
            headers = {"Content-Type": "application/json", "x-codeium-csrf-token": csrf}
            plan = "Pro"
            try:
                req_st = urllib.request.Request(
                    f"http://127.0.0.1:{port}/exa.language_server_pb.LanguageServerService/GetUserStatus",
                    data=b"{}",
                    headers=headers,
                    method="POST",
                )
                with urllib.request.urlopen(req_st, timeout=1.2) as resp:
                    us = (json.loads(resp.read().decode("utf-8")) or {}).get("userStatus") or {}
                tname = str((us.get("userTier") or {}).get("name") or "").lower()
                if "ultra" in tname:
                    plan = "Ultra"
                elif "enterprise" in tname:
                    plan = "Enterprise"
                elif "team" in tname:
                    plan = "Team"
                else:
                    plan = str(((us.get("planStatus") or {}).get("planInfo") or {}).get("planName") or "Pro")
            except Exception:
                pass

            req_q = urllib.request.Request(
                f"http://127.0.0.1:{port}/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary",
                data=b"{}",
                headers=headers,
                method="POST",
            )
            with urllib.request.urlopen(req_q, timeout=1.5) as resp:
                qroot = json.loads(resp.read().decode("utf-8")) or {}
            groups = ((qroot.get("response") or qroot).get("groups")) or []
            if groups:
                gem, p3p = _parse_agy_groups(groups, plan, time.time())
                if gem or p3p:
                    return (gem, p3p)
        except Exception:
            continue

    # Fallback to local `agy usage --json` CLI if no local daemon is running
    agy_bin = None
    for cand in (
        os.path.expanduser("~/.local/bin/agy"),
        "/opt/homebrew/bin/agy",
        "/usr/local/bin/agy",
        shutil.which("agy") or "",
    ):
        if cand and os.path.isfile(cand) and os.access(cand, os.X_OK):
            agy_bin = cand
            break
    if agy_bin:
        try:
            completed = subprocess.run(
                [agy_bin, "usage", "--json"],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                timeout=6.0,
                check=False,
            )
            if completed.returncode == 0 and completed.stdout:
                root = json.loads(completed.stdout.decode("utf-8", errors="ignore")) or {}
                groups = (((root.get("command") or {}).get("data") or {}).get("groups")) or []
                if groups:
                    return _parse_agy_groups(groups, "Pro", time.time())
        except Exception:
            pass
    return (None, None)


def is_codex_pro(plan_type: str) -> bool:
    clean = "".join(c for c in (plan_type or "").lower() if c.isalnum())
    return clean in {"pro", "prolite", "pro100", "pro200", "pro500"}


def normalize_codex_quota(rl: Optional[Dict[str, Any]]) -> Optional[Dict[str, Any]]:
    if not rl or not is_codex_pro(str(rl.get("planType") or "")):
        return rl
    if rl.get("windowMinutes") == 10080:
        return {
            "observedAtEpoch": rl.get("primaryObservedAtEpoch") or rl["observedAtEpoch"],
            "planType": rl["planType"],
            "usedPercent": rl["usedPercent"],
            "windowMinutes": 10080,
            "resetsAtEpoch": rl.get("resetsAtEpoch"),
        }
    if rl.get("secondaryWindowMinutes") == 10080 and rl.get("secondaryUsedPercent") is not None:
        return {
            "observedAtEpoch": rl.get("secondaryObservedAtEpoch") or rl["observedAtEpoch"],
            "planType": rl["planType"],
            "usedPercent": float(rl["secondaryUsedPercent"]),
            "windowMinutes": 10080,
            "resetsAtEpoch": rl.get("secondaryResetsAtEpoch"),
        }
    return None


def decode_codex_rpc_quota(result: Dict[str, Any], now_ep: Optional[float] = None) -> Optional[Dict[str, Any]]:
    now_val = time.time() if now_ep is None else now_ep
    by_id = result.get("rateLimitsByLimitId")
    bucket = (by_id.get("codex") if isinstance(by_id, dict) else None) or result.get("rateLimits")
    if not isinstance(bucket, dict):
        return None
    limit_id = str(bucket.get("limitId") or "").lower()
    if limit_id not in {"", "codex"}:
        return None
    windows: List[Tuple[float, int, Optional[float]]] = []
    seen_mins = set()
    for w in (bucket.get("primary"), bucket.get("secondary")):
        if not isinstance(w, dict):
            continue
        mins = w.get("windowDurationMins")
        pct = w.get("usedPercent")
        if mins not in (300, 10080) or mins in seen_mins:
            continue
        if not isinstance(pct, (int, float)) or not (0.0 <= float(pct) <= 100.0):
            continue
        rst_raw = w.get("resetsAt")
        rst = float(rst_raw) if isinstance(rst_raw, (int, float)) and rst_raw > 0 else None
        dur_sec = mins * 60.0
        if rst is not None and (rst <= now_val or (rst - now_val) > dur_sec + 60.0):
            continue
        seen_mins.add(mins)
        windows.append((float(pct), int(mins), rst))
    if not windows:
        return None
    first = windows[0]
    raw: Dict[str, Any] = {
        "observedAtEpoch": now_val,
        "planType": str(bucket.get("planType") or "unknown"),
        "usedPercent": first[0],
        "windowMinutes": first[1],
        "resetsAtEpoch": first[2],
    }
    if len(windows) > 1:
        sec = windows[1]
        raw.update({
            "secondaryUsedPercent": sec[0],
            "secondaryWindowMinutes": sec[1],
            "secondaryResetsAtEpoch": sec[2],
        })
    return normalize_codex_quota(raw)


def merge_codex_quotas(
    log_rl: Optional[Dict[str, Any]],
    poll_rl: Optional[Dict[str, Any]],
    now_ep: Optional[float] = None,
) -> Optional[Dict[str, Any]]:
    now_val = time.time() if now_ep is None else now_ep
    if not poll_rl:
        return normalize_codex_quota(log_rl) if log_rl and is_codex_pro(str(log_rl.get("planType") or "")) else log_rl
    if not log_rl:
        return normalize_codex_quota(poll_rl)
    new_rl, old_rl = (log_rl, poll_rl) if log_rl["observedAtEpoch"] > poll_rl["observedAtEpoch"] else (poll_rl, log_rl)
    new_plan = str(new_rl.get("planType") or "")
    old_plan = str(old_rl.get("planType") or "")
    plan = old_plan if new_plan.lower() in {"", "unknown"} else new_plan
    merged = dict(new_rl, planType=plan)
    if (
        plan.lower() == old_plan.lower()
        and merged.get("windowMinutes") in (300, 10080)
        and merged.get("secondaryWindowMinutes") is None
    ):
        wanted = 300 if merged["windowMinutes"] == 10080 else 10080
        cand: Optional[Tuple[float, int, Optional[float], float]] = None
        if old_rl.get("windowMinutes") == wanted:
            cand = (
                float(old_rl["usedPercent"]),
                wanted,
                old_rl.get("resetsAtEpoch"),
                float(old_rl.get("primaryObservedAtEpoch") or old_rl["observedAtEpoch"]),
            )
        elif old_rl.get("secondaryWindowMinutes") == wanted and old_rl.get("secondaryUsedPercent") is not None:
            cand = (
                float(old_rl["secondaryUsedPercent"]),
                wanted,
                old_rl.get("secondaryResetsAtEpoch"),
                float(old_rl.get("secondaryObservedAtEpoch") or old_rl["observedAtEpoch"]),
            )
        if cand and cand[2] and cand[2] > now_val:
            merged.update({
                "secondaryUsedPercent": cand[0],
                "secondaryWindowMinutes": cand[1],
                "secondaryResetsAtEpoch": cand[2],
                "secondaryObservedAtEpoch": cand[3],
            })
    return normalize_codex_quota(merged)


def find_codex_executable() -> Optional[str]:
    home = os.path.expanduser("~")
    candidates = [
        shutil.which("codex") or "",
        "/opt/homebrew/bin/codex",
        "/usr/local/bin/codex",
        "/usr/bin/codex",
        os.path.join(home, ".local/bin/codex"),
        os.path.join(home, ".npm-global/bin/codex"),
        "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
        "/Applications/Codex.app/Contents/Resources/codex",
    ]
    for cand in candidates:
        if cand and os.path.isfile(cand) and os.access(cand, os.X_OK):
            return cand
    return None


def query_local_codex_quota(executable: Optional[str] = None, timeout: float = 8.0) -> Optional[Dict[str, Any]]:
    exe = executable or find_codex_executable()
    if not exe:
        return None
    deadline = time.monotonic() + timeout
    proc: Optional[subprocess.Popen] = None
    try:
        env = dict(os.environ)
        env["PATH"] = ":".join([os.path.dirname(exe), "/opt/homebrew/bin", "/usr/local/bin", env.get("PATH", "/usr/bin:/bin")])
        proc = subprocess.Popen(
            [exe, "app-server", "--listen", "stdio://"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            env=env,
        )
        assert proc.stdin is not None and proc.stdout is not None
        fd = proc.stdout.fileno()
        buf = bytearray()

        def send(msg: Dict[str, Any]) -> None:
            raw = (json.dumps(msg, separators=(",", ":")) + "\n").encode("utf-8")
            proc.stdin.write(raw)  # type: ignore[union-attr]
            proc.stdin.flush()  # type: ignore[union-attr]

        def recv(req_id: int) -> Optional[Dict[str, Any]]:
            while True:
                rem = deadline - time.monotonic()
                if rem <= 0:
                    return None
                nl = buf.find(b"\n")
                if nl >= 0:
                    line = bytes(buf[:nl])
                    del buf[: nl + 1]
                    try:
                        obj = json.loads(line.decode("utf-8", errors="ignore"))
                    except Exception:
                        continue
                    if isinstance(obj, dict) and obj.get("method") is None and obj.get("id") == req_id:
                        res = obj.get("result")
                        return res if isinstance(res, dict) else None
                    continue
                ready, _, _ = select.select([fd], [], [], rem)
                if not ready:
                    return None
                chunk = os.read(fd, 8192)
                if not chunk or len(buf) + len(chunk) > 1_048_576:
                    return None
                buf.extend(chunk)

        send({"id": 1, "method": "initialize", "params": {"clientInfo": {
            "name": "token_usage_monitor_sync", "title": "Token Usage Monitor Sync", "version": "1.17.0"}}})
        if recv(1) is None:
            return None
        send({"method": "initialized"})
        send({"id": 2, "method": "account/rateLimits/read", "params": {"excludeResetCreditDetails": True}})
        result = recv(2)
        return decode_codex_rpc_quota(result) if result else None
    except Exception:
        return None
    finally:
        if proc is not None:
            try:
                if proc.stdin:
                    proc.stdin.close()
            except Exception:
                pass
            try:
                if proc.stdout:
                    proc.stdout.close()
            except Exception:
                pass
            if proc.poll() is None:
                try:
                    proc.terminate()
                    proc.wait(timeout=0.5)
                except Exception:
                    try:
                        proc.kill()
                    except Exception:
                        pass


def _extract_codex_prompt(raw: str) -> str:
    t = (raw or "").strip()
    if not t:
        return ""
    for pref in (
        "# AGENTS.md",
        "<INSTRUCTIONS",
        "<environment_context",
        "<permissions",
        "<user_instructions",
        "<subagent_notification",
        "<system",
        "<collaboration_mode",
        "<command-message",
        "<local-command",
        "<command-name",
        "<caveat",
    ):
        if t.startswith(pref):
            return ""
    for ln in t.splitlines():
        c = ln.strip()
        if c and not c.startswith("<") and not c.startswith("```"):
            return c[:60]
    return ""


def collect_device_snapshot(
    device_id: str,
    device_name: str,
    *,
    query_daemon: bool = True,
    poll_codex: bool = True,
    include_extra_sources: bool = True,
) -> Dict[str, Any]:
    codex_home = os.path.expanduser(os.environ.get("CODEX_HOME", "~/.codex"))
    ducx_home = os.path.expanduser("~/.ducxMax")

    # 1. SQLite metadata (read-only)
    codex_meta: Dict[str, Dict[str, str]] = {}
    for home in (codex_home, ducx_home):
        for db_p in sorted(glob.glob(os.path.join(home, "state_*.sqlite"))):
            try:
                conn = sqlite3.connect(f"file:{db_p}?mode=ro", uri=True, timeout=1.5)
                for tid, title, cwd, br in conn.execute("SELECT id, title, cwd, git_branch FROM threads"):
                    if tid:
                        codex_meta[tid] = {"title": title or "", "cwd": cwd or "", "branch": br or ""}
                conn.close()
            except Exception:
                pass

    agy_homes = [
        (os.path.expanduser("~/.gemini/antigravity"), "agy-desktop"),
        (os.path.expanduser("~/.gemini/antigravity-cli"), "agy-cli"),
    ]
    agy_meta: Dict[str, Dict[str, Any]] = {}
    for home, tag in agy_homes:
        db_p = os.path.join(home, "conversation_summaries.db")
        if not os.path.exists(db_p):
            continue
        try:
            conn = sqlite3.connect(f"file:{db_p}?mode=ro", uri=True, timeout=1.5)
            for cid, title, ws, src, pid, depth in conn.execute(
                "SELECT conversation_id, title, workspace_uris, source, parent_conversation_id, nesting_depth FROM conversation_summaries"
            ):
                if cid:
                    agy_meta[cid] = {
                        "title": title or "",
                        "ws": ws or "",
                        "src": src or tag,
                        "is_sub": bool(pid or (depth or 0) > 0),
                    }
            conn.close()
        except Exception:
            pass

    by_session: Dict[Tuple[str, str], Tuple[int, float, Dict[str, Any]]] = {}

    def keep_session(record: Dict[str, Any], count: int, modified: float) -> None:
        key = record["provider"], record["sessionId"]
        previous = by_session.get(key)
        if previous is None or (count, modified) > previous[:2]:
            by_session[key] = count, modified, record

    latest_rl: Optional[Dict[str, Any]] = None

    # 2. Scan Codex JSONLs
    codex_patterns = [
        (os.path.join(codex_home, "sessions", "**", "*.jsonl"), "codex"),
        (os.path.join(codex_home, "archived_sessions", "**", "*.jsonl"), "codex-archived"),
        (os.path.join(codex_home, "ducxMax_history_archive", "**", "*.jsonl"), "ducxMax-archive"),
    ]
    if os.path.isdir(ducx_home) and os.path.realpath(ducx_home) != os.path.realpath(codex_home):
        codex_patterns.append((os.path.join(ducx_home, "sessions", "**", "*.jsonl"), "ducxMax"))

    for pat, tag in codex_patterns:
        for fp in sorted(glob.glob(pat, recursive=True)):
            try:
                mtime = os.path.getmtime(fp)
            except OSError:
                continue
            m = UUID_RE.search(os.path.basename(fp))
            sid = m.group(1) if m else os.path.splitext(os.path.basename(fp))[0]
            cwd, branch, cur_mod = "", "", "codex-unknown"
            first_snippet = ""
            ctx_win, peak_ctx, last_ep = 0, 0, mtime
            tur_evs, tc_evs = [], []
            prev_tc = 0
            settings: Dict[str, Tuple[float, str, str]] = {}

            def event_speed(payload, usage, model, timestamp):
                if "service_tier" in usage or "service_tier" in payload:
                    return _speed(usage.get("service_tier", payload.get("service_tier")))
                current = settings.get(str(payload.get("thread_id") or sid))
                if not current or current[0] > timestamp or (current[1] and current[1] != model):
                    return ""
                return current[2]

            with open(fp, "r", encoding="utf-8", errors="ignore") as f:
                for line in f:
                    need_prompt = (not first_snippet) and ("response_item" in line or "user_message" in line)
                    if not need_prompt and not any(
                        k in line for k in ("token_usage_record", "token_count", "turn_context", "session_meta", "thread_settings_applied")
                    ):
                        continue
                    try:
                        obj = json.loads(line)
                    except Exception:
                        continue
                    ep = parse_ts_epoch(obj.get("timestamp"), mtime)
                    if ep > last_ep:
                        last_ep = ep
                    ot, p = obj.get("type"), obj.get("payload") or {}
                    if not first_snippet and isinstance(p, dict):
                        if ot == "event_msg" and p.get("type") == "user_message":
                            first_snippet = _extract_codex_prompt(str(p.get("message") or ""))
                        elif ot == "response_item" and p.get("role") == "user":
                            for it in p.get("content") or []:
                                if isinstance(it, dict):
                                    cand = _extract_codex_prompt(str(it.get("text") or ""))
                                    if cand:
                                        first_snippet = cand
                                        break
                    if ot == "session_meta" and isinstance(p, dict):
                        sid = str(p.get("id") or sid)
                        cwd = cwd or str(p.get("cwd") or "")
                        g = p.get("git")
                        if isinstance(g, dict):
                            branch = branch or str(g.get("branch") or "")
                    elif ot == "event_msg" and isinstance(p, dict) and p.get("type") == "thread_settings_applied":
                        fields = p.get("thread_settings")
                        if not isinstance(fields, dict):
                            fields = {}
                        thread = str(p.get("thread_id") or sid)
                        model = str(fields.get("model") or "")
                        settings[thread] = (parse_ts_epoch(obj.get("timestamp"), 0), model, _speed(fields.get("service_tier")))
                        if thread == sid and model:
                            cur_mod = model
                    elif ot == "turn_context" and isinstance(p, dict):
                        if "service_tier" in p:
                            settings[str(p.get("thread_id") or sid)] = (
                                parse_ts_epoch(obj.get("timestamp"), 0), str(p.get("model") or ""), _speed(p.get("service_tier"))
                            )
                        cur_mod = str(p.get("model") or cur_mod)
                        cwd = cwd or str(p.get("cwd") or "")
                    elif ot == "token_usage_record" and isinstance(p, dict):
                        u = p.get("usage") or {}
                        rin = int(u.get("input_tokens") or 0)
                        cr = int(u.get("cached_input_tokens") or 0)
                        cw = int(u.get("cache_write_input_tokens") or 0)
                        out = int(u.get("output_tokens") or 0)
                        rsn = int(u.get("reasoning_output_tokens") or 0)
                        unc = max(0, rin - cr - cw)
                        tot = unc + cr + cw + out
                        if tot > 0:
                            peak_ctx = max(peak_ctx, tot)
                            model = str(p.get("model") or cur_mod)
                            tur_evs.append((ep, model, unc, cr, cw, out, rsn, event_speed(p, u, model, ep)))
                    elif ot == "event_msg" and isinstance(p, dict) and p.get("type") == "token_count":
                        info = p.get("info") or {}
                        ctx_win = max(ctx_win, int(info.get("model_context_window") or 0))
                        tu = info.get("total_token_usage") or {}
                        lu = info.get("last_token_usage") or {}
                        tv = int(tu.get("total_tokens") or 0)
                        if tv > prev_tc and lu:
                            prev_tc = tv
                            rin = int(lu.get("input_tokens") or 0)
                            cr = int(lu.get("cached_input_tokens") or 0)
                            cw = int(lu.get("cache_write_input_tokens") or 0)
                            out = int(lu.get("output_tokens") or 0)
                            rsn = int(lu.get("reasoning_output_tokens") or 0)
                            unc = max(0, rin - cr - cw)
                            tot = unc + cr + cw + out
                            if tot > 0:
                                peak_ctx = max(peak_ctx, tot)
                                tc_evs.append((ep, cur_mod, unc, cr, cw, out, rsn, event_speed(p, lu, cur_mod, ep)))
                        rl = p.get("rate_limits")
                        if not isinstance(rl, dict) or str(rl.get("limit_id") or "codex").lower() != "codex":
                            continue
                        windows = [w for w in (rl.get("primary"), rl.get("secondary"))
                                   if isinstance(w, dict) and isinstance(w.get("used_percent"), (int, float))
                                   and 0 <= w["used_percent"] <= 100]
                        if windows and (latest_rl is None or ep >= latest_rl["observedAtEpoch"]):
                            pw = windows[0]
                            latest_rl = {
                                "observedAtEpoch": ep,
                                "planType": str(rl.get("plan_type") or "unknown"),
                                "usedPercent": float(pw["used_percent"]),
                                "windowMinutes": int(pw.get("window_minutes") or 0),
                                "resetsAtEpoch": float(pw["resets_at"]) if pw.get("resets_at") else None,
                            }
                            if len(windows) == 2:
                                sw = windows[1]
                                latest_rl.update({
                                    "secondaryUsedPercent": float(sw["used_percent"]),
                                    "secondaryWindowMinutes": int(sw.get("window_minutes") or 0),
                                    "secondaryResetsAtEpoch": float(sw["resets_at"]) if sw.get("resets_at") else None,
                                })

            evs = tur_evs if tur_evs else tc_evs
            if not evs:
                continue
            buckets = _rollup_hourly(evs)
            cm = codex_meta.get(sid, {})
            proj, ppath = normalize_project(cwd or cm.get("cwd", ""))
            title = redact_title(cm.get("title") or first_snippet or f"Codex · {proj}")
            rec = {
                "provider": "codex",
                "sourceTag": tag,
                "sessionId": sid,
                "title": title,
                "project": proj,
                "projectPath": ppath,
                "gitBranch": branch or cm.get("branch", ""),
                "isSubagent": False,
                "peakContextTokens": peak_ctx,
                "contextWindow": ctx_win,
                "updatedAtEpoch": last_ep,
                "hourlyBuckets": buckets,
            }
            keep_session(rec, len(evs), mtime)

    # 3. Scan Antigravity transcripts
    for home, tag in agy_homes:
        for fp in sorted(glob.glob(os.path.join(home, "brain", "*", ".system_generated", "logs", "transcript.jsonl"))):
            try:
                mtime = os.path.getmtime(fp)
            except OSError:
                continue
            sid = os.path.basename(os.path.dirname(os.path.dirname(os.path.dirname(fp))))
            steps: Dict[Any, Tuple[float, str, int, int, int, int, int]] = {}
            snippet, cur_mod = "", "antigravity-unknown"
            peak_ctx, last_ep, seq = 0, mtime, 0
            with open(fp, "r", encoding="utf-8", errors="ignore") as f:
                for line in f:
                    if "input_tokens" not in line and "USER_INPUT" not in line:
                        continue
                    try:
                        obj = json.loads(line)
                    except Exception:
                        continue
                    ep = parse_ts_epoch(obj.get("created_at") or obj.get("timestamp"), mtime)
                    if ep > last_ep:
                        last_ep = ep
                    if not snippet and obj.get("type") == "USER_INPUT":
                        raw_c = str(obj.get("content") or "")
                        m_req = re.search(r"<USER_REQUEST>\s*(.*?)\s*</USER_REQUEST>", raw_c, re.S)
                        lines = (m_req.group(1) if m_req else raw_c).strip().splitlines()
                        if lines:
                            snippet = lines[0][:60]
                    in_t = int(obj.get("input_tokens") or 0)
                    cr_t = int(obj.get("cache_read_tokens") or 0)
                    cw_t = int(obj.get("cache_write_tokens") or 0)
                    out_t = int(obj.get("output_tokens") or 0)
                    th_t = int(obj.get("thinking_tokens") or 0)
                    tot = in_t + cr_t + cw_t + out_t
                    if tot <= 0:
                        continue
                    peak_ctx = max(peak_ctx, tot)
                    cur_mod = str(obj.get("model") or cur_mod)
                    sidx = obj.get("step_index")
                    seq += 1
                    key = int(sidx) if sidx is not None else f"s_{seq}"
                    steps[key] = (ep, cur_mod, in_t, cr_t, cw_t, out_t, th_t)

            if not steps:
                continue
            am = agy_meta.get(sid, {})
            eff_tag = "agy-cli" if ("CLI" in str(am.get("src", "")) or tag == "agy-cli") else "agy-desktop"
            proj, ppath = normalize_project(am.get("ws", ""))
            title = redact_title(am.get("title") or snippet or "Antigravity 会话")
            keep_session({
                "provider": "antigravity",
                "sourceTag": eff_tag,
                "sessionId": sid,
                "title": title,
                "project": proj,
                "projectPath": ppath,
                "gitBranch": "",
                "isSubagent": bool(am.get("is_sub", False)),
                "peakContextTokens": peak_ctx,
                "contextWindow": 1_000_000,
                "updatedAtEpoch": last_ep,
                "hourlyBuckets": _rollup_hourly(list(steps.values())),
            }, len(steps), mtime)

    # 4. Scan Claude Code JSONLs (~/.claude/projects/**/*.jsonl) & Gemini CLI chats (~/.gemini/tmp/*/chats/*.json)
    if include_extra_sources:
        claude_home = os.path.expanduser(os.environ.get("CLAUDE_CONFIG_DIR", "~/.claude"))
        for fp in sorted(glob.glob(os.path.join(claude_home, "projects", "**", "*.jsonl"), recursive=True)):
            try:
                mtime = os.path.getmtime(fp)
            except OSError:
                continue
            base_name = os.path.basename(fp)
            m = UUID_RE.search(base_name)
            sid = m.group(1) if m else os.path.splitext(base_name)[0]
            cwd, branch, cur_mod = "", "", "claude-sonnet-4"
            snippet = ""
            is_sidechain = "/subagents/" in fp.replace("\\", "/")
            msg_map: Dict[str, Tuple[float, str, int, int, int, int, int]] = {}
            msg_order: List[str] = []
            seq = 0
            last_ep = mtime
            with open(fp, "r", encoding="utf-8", errors="ignore") as f:
                for line in f:
                    if "usage" not in line and (snippet or ("user" not in line and "summary" not in line)):
                        continue
                    try:
                        obj = json.loads(line)
                    except Exception:
                        continue
                    if not isinstance(obj, dict):
                        continue
                    if obj.get("sessionId") and "/subagents/" not in fp.replace("\\", "/"):
                        sid = str(obj["sessionId"])
                    cwd = cwd or str(obj.get("cwd") or "")
                    branch = branch or str(obj.get("gitBranch") or "")
                    if obj.get("isSidechain") is True:
                        is_sidechain = True
                    otype = str(obj.get("type") or "")
                    if otype == "summary" and obj.get("summary"):
                        cand = _extract_codex_prompt(str(obj["summary"]))
                        if cand:
                            snippet = cand
                    elif not snippet and otype == "user":
                        msg_obj = obj.get("message") if isinstance(obj.get("message"), dict) else {}
                        cont = msg_obj.get("content", obj.get("content"))
                        if isinstance(cont, str):
                            snippet = _extract_codex_prompt(cont)
                        elif isinstance(cont, list):
                            for it in cont:
                                if isinstance(it, dict) and str(it.get("type", "text")) == "text":
                                    cand = _extract_codex_prompt(str(it.get("text") or ""))
                                    if cand:
                                        snippet = cand
                                        break
                    msg = obj.get("message") if isinstance(obj.get("message"), dict) else {}
                    u = msg.get("usage") if isinstance(msg.get("usage"), dict) else (
                        obj.get("usage") if isinstance(obj.get("usage"), dict) else None
                    )
                    if not u:
                        continue
                    unc = max(0, int(u.get("input_tokens") or 0))
                    cr = max(0, int(u.get("cache_read_input_tokens") or 0))
                    cw = max(0, int(u.get("cache_creation_input_tokens") or 0))
                    if cw == 0 and isinstance(u.get("cache_creation"), dict):
                        cc = u["cache_creation"]
                        cw = max(0, int(cc.get("ephemeral_5m_input_tokens") or 0) + int(cc.get("ephemeral_1h_input_tokens") or 0))
                    out = max(0, int(u.get("output_tokens") or 0))
                    if unc + cr + cw + out <= 0:
                        continue
                    rmod = str(msg.get("model") or obj.get("model") or "")
                    if rmod == "<synthetic>":
                        continue
                    if rmod:
                        cur_mod = rmod
                    ep = parse_ts_epoch(obj.get("timestamp") or obj.get("createdAt"), mtime)
                    if ep > last_ep:
                        last_ep = ep
                    mid = str(msg.get("id") or "")
                    if mid:
                        key = mid
                    elif obj.get("uuid"):
                        key = f"u:{obj['uuid']}"
                    else:
                        seq += 1
                        key = f"seq:{seq}"
                    if key in msg_map:
                        old = msg_map[key]
                        msg_map[key] = (
                            max(old[0], ep),
                            cur_mod,
                            max(old[2], unc),
                            max(old[3], cr),
                            max(old[4], cw),
                            max(old[5], out),
                            0,
                        )
                    else:
                        msg_order.append(key)
                        msg_map[key] = (ep, cur_mod, unc, cr, cw, out, 0)
            if msg_order:
                evs_c = [msg_map[k] for k in msg_order]
                peak_ctx = max(x[2] + x[3] + x[4] + x[5] for x in evs_c)
                proj, ppath = normalize_project(cwd)
                title = redact_title(snippet or f"Claude Code · {proj}")
                ctx_win = 1_000_000 if "1m" in cur_mod.lower() else 200_000
                keep_session({
                    "provider": "claude",
                    "sourceTag": "claude-subagent" if is_sidechain else "claude-code",
                    "sessionId": sid,
                    "title": title,
                    "project": proj,
                    "projectPath": ppath,
                    "gitBranch": branch,
                    "isSubagent": is_sidechain,
                    "peakContextTokens": peak_ctx,
                    "contextWindow": ctx_win,
                    "updatedAtEpoch": last_ep,
                    "hourlyBuckets": _rollup_hourly(evs_c),
                }, len(evs_c), mtime)

        gemini_home = os.path.expanduser(os.environ.get("GEMINI_CLI_HOME", "~/.gemini"))
        inv_projects: Dict[str, str] = {}
        proj_json = os.path.join(gemini_home, "projects.json")
        if os.path.isfile(proj_json):
            try:
                with open(proj_json, "r", encoding="utf-8") as f:
                    pmap = (json.load(f) or {}).get("projects") or {}
                if isinstance(pmap, dict):
                    inv_projects = {str(v): str(k) for k, v in pmap.items() if k and v}
            except Exception:
                pass
        for chats_dir in sorted(glob.glob(os.path.join(gemini_home, "tmp", "*", "chats"))):
            slug_dir = os.path.dirname(chats_dir)
            slug = os.path.basename(slug_dir)
            if slug.startswith("."):
                continue
            proj_root = ""
            pr_file = os.path.join(slug_dir, ".project_root")
            if os.path.isfile(pr_file):
                try:
                    with open(pr_file, "r", encoding="utf-8", errors="ignore") as f:
                        proj_root = f.read().strip()
                except Exception:
                    pass
            if not proj_root:
                proj_root = inv_projects.get(slug, "")
            for fp in sorted(glob.glob(os.path.join(chats_dir, "*.json"))):
                try:
                    mtime = os.path.getmtime(fp)
                    with open(fp, "r", encoding="utf-8", errors="ignore") as f:
                        root = json.load(f)
                except Exception:
                    continue
                if not isinstance(root, dict):
                    continue
                sid = str(root.get("sessionId") or os.path.splitext(os.path.basename(fp))[0])
                is_sub = str(root.get("kind") or "").lower() == "subagent"
                fb_ep = parse_ts_epoch(root.get("lastUpdated") or root.get("startTime"), mtime)
                snippet, cur_mod = "", "gemini-2.5-pro"
                evs_g = []
                last_ep = fb_ep
                for msg in root.get("messages") or []:
                    if not isinstance(msg, dict):
                        continue
                    mtype = str(msg.get("type") or "").lower()
                    if not snippet and mtype == "user":
                        cont = msg.get("content")
                        if isinstance(cont, str):
                            snippet = _extract_codex_prompt(cont)
                        elif isinstance(cont, list):
                            for part in cont:
                                if isinstance(part, dict) and part.get("text"):
                                    cand = _extract_codex_prompt(str(part["text"]))
                                    if cand:
                                        snippet = cand
                                        break
                    tok = msg.get("tokens")
                    if not isinstance(tok, dict):
                        continue
                    rin = max(0, int(tok.get("input") or 0))
                    cached = max(0, int(tok.get("cached") or 0))
                    tool_t = max(0, int(tok.get("tool") or 0))
                    cand_out = max(0, int(tok.get("output") or 0))
                    thoughts = max(0, int(tok.get("thoughts") or 0))
                    ptot = rin + tool_t
                    cr = min(ptot, cached)
                    unc = max(0, ptot - cr)
                    billed_out = cand_out + thoughts
                    if unc + cr + billed_out <= 0:
                        continue
                    ep = parse_ts_epoch(msg.get("timestamp"), fb_ep)
                    if ep > last_ep:
                        last_ep = ep
                    if msg.get("model"):
                        cur_mod = str(msg["model"])
                    evs_g.append((ep, cur_mod, unc, cr, 0, billed_out, thoughts))
                if evs_g:
                    peak_ctx = max(x[2] + x[3] + x[5] for x in evs_g)
                    proj, ppath = normalize_project(proj_root)
                    title = redact_title(snippet or f"Gemini CLI · {proj}")
                    keep_session({
                        "provider": "gemini-cli",
                        "sourceTag": "gemini-cli-subagent" if is_sub else "gemini-cli",
                        "sessionId": sid,
                        "title": title,
                        "project": proj,
                        "projectPath": ppath,
                        "gitBranch": "",
                        "isSubagent": is_sub,
                        "peakContextTokens": peak_ctx,
                        "contextWindow": 1_048_576,
                        "updatedAtEpoch": last_ep,
                        "hourlyBuckets": _rollup_hourly(evs_g),
                    }, len(evs_g), mtime)

    sys_name = platform.system()
    plat = "macOS" if sys_name == "Darwin" else (sys_name or "Linux")
    now_ep = time.time()
    if query_daemon and poll_codex:
        needs_codex_poll = (
            latest_rl is None
            or (now_ep - float(latest_rl.get("observedAtEpoch") or 0)) >= 300
            or (latest_rl.get("resetsAtEpoch") is not None and float(latest_rl["resetsAtEpoch"]) <= now_ep)
        )
        if needs_codex_poll:
            polled = query_local_codex_quota()
            latest_rl = merge_codex_quotas(latest_rl, polled, now_ep)
        else:
            latest_rl = normalize_codex_quota(latest_rl)
    elif latest_rl is not None:
        latest_rl = normalize_codex_quota(latest_rl)

    agy_gem_rl, agy_3p_rl = query_local_agy_quotas() if query_daemon else (None, None)
    return {
        "schemaVersion": SCHEMA_VERSION,
        "deviceId": device_id,
        "deviceName": device_name,
        "platform": plat,
        "exportedAtEpoch": now_ep,
        "rateLimit": latest_rl,
        "agyRateLimit": agy_gem_rl,
        "agyPartnerRateLimit": agy_3p_rl,
        "sessions": [by_session[key][2] for key in sorted(by_session)],
    }


def _speed(tier: Any) -> str:
    return {"priority": "fast", "fast": "fast", "default": "standard",
            "standard": "standard", "ultrafast": "ultrafast"}.get(str(tier).strip().lower(), "")


def _rollup_hourly(evs: List[Tuple]) -> List[Dict[str, Any]]:
    acc: Dict[Tuple[int, str, str], List[int]] = defaultdict(lambda: [0, 0, 0, 0, 0, 0])
    for ep, mod, unc, cr, cw, out, rsn, *mode in evs:
        he = int(ep // 3600) * 3600
        b = acc[(he, mod, mode[0] if mode else "")]
        b[0] += 1
        b[1] += unc
        b[2] += cr
        b[3] += cw
        b[4] += out
        b[5] += rsn
    return [
        {
            "hourEpoch": he,
            **({"speed": speed} if speed else {}),
            "model": mod,
            "calls": v[0],
            "uncachedInput": v[1],
            "cacheRead": v[2],
            "cacheWrite": v[3],
            "output": v[4],
            "reasoning": v[5],
        }
        for (he, mod, speed), v in sorted(acc.items())
    ]


def normalize_gist_id(raw: str) -> str:
    s = (raw or "").strip()
    if "/" in s:
        s = s.rstrip("/").split("/")[-1]
    return s.split("?")[0].split("#")[0].strip()


def discover_existing_gist(headers: Dict[str, str]) -> str:
    req = urllib.request.Request("https://api.github.com/gists?per_page=100", headers=headers, method="GET")
    with urllib.request.urlopen(req, timeout=20) as resp:
        items = json.loads(resp.read().decode("utf-8"))
    best_id, best_score, best_upd = "", -1, ""
    for it in items if isinstance(items, list) else []:
        gid = it.get("id") or ""
        if not gid or it.get("public") is not False or "Private App Release Channel" in (it.get("description") or ""):
            continue
        desc = it.get("description") or ""
        files = it.get("files") or {}
        dev_cnt = sum(1 for k in files if k.startswith(FILE_PREFIX) and k.endswith(".json"))
        has_m = GIST_MARKER in desc
        if dev_cnt == 0 and not has_m:
            continue
        score = dev_cnt * 10 + (1 if has_m else 0)
        upd = it.get("updated_at") or ""
        if score > best_score or (score == best_score and upd > best_upd):
            best_id, best_score, best_upd = gid, score, upd
    return best_id


def _needs_upload(local: Dict[str, Any], remote_file: Dict[str, Any]) -> bool:
    if remote_file.get("truncated"):
        return True
    try:
        remote = json.loads(remote_file["content"])
        age = local["exportedAtEpoch"] - remote["exportedAtEpoch"]
        if not 0 <= age < 3600:
            return True

        def comparable(snapshot: Dict[str, Any]) -> Dict[str, Any]:
            fields = {k: v for k, v in snapshot.items() if k != "exportedAtEpoch" and v is not None}
            fields["sessions"] = sorted(snapshot["sessions"], key=lambda s: (s["provider"], s["sessionId"]))
            return fields

        return comparable(local) != comparable(remote)
    except (KeyError, TypeError, ValueError):
        return True


def sync_to_gist(token: str, gist_id: str, snapshot: Dict[str, Any]) -> Tuple[str, List[Dict[str, Any]]]:
    fname = f"{FILE_PREFIX}{snapshot['deviceId']}.json"
    include_partner = True

    def snapshot_file():
        return {"content": json.dumps(snapshot, ensure_ascii=False, separators=(",", ":"))}

    headers = {
        "Accept": "application/vnd.github+json",
        "Authorization": f"Bearer {token}",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "TokenUsageMonitor-SyncAgent/1.1",
        "Content-Type": "application/json; charset=utf-8",
    }

    clean_id = normalize_gist_id(gist_id) or discover_existing_gist(headers)
    if not clean_id:
        url = "https://api.github.com/gists"
        method = "POST"
        payload = {
            "description": "Token Usage Monitor · Multi-Device Usage Sync (Desensitized)",
            "public": False,
            "files": {
                "00-README.md": {
                    "content": "# Token Usage Monitor Sync Gist\nDesensitized per-device token metrics only.\n"
                },
                fname: snapshot_file(),
            },
        }
    else:
        if not re.fullmatch(r"[0-9a-fA-F]+", clean_id):
            raise ValueError("Gist ID 格式无效")
        url = f"https://api.github.com/gists/{clean_id}"
        with urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=20) as response:
            meta = json.load(response)
        files = meta.get("files") or {}
        if (meta.get("public") is not False or "Private App Release Channel" in (meta.get("description") or "")
                or "00-RELEASE.md" in files):
            raise ValueError("无法确认这是私密同步账本，已停止上传")
        # The Mac app owns this setting. Agents only filter the shared quota,
        # never the Claude / GPT usage buckets or the settings file itself.
        if PARTNER_PREFERENCE_FILE in files:
            entry = files[PARTNER_PREFERENCE_FILE]
            change = json.loads(entry["content"])
            if (entry.get("truncated") or change.get("schemaVersion") != 1
                    or type(change.get("enabled")) is not bool
                    or type(change.get("changedAtMillis")) is not int
                    or not 0 <= change["changedAtMillis"] <= 253_402_300_799_999):
                raise ValueError("无法读取 Claude & GPT 额度开关，已停止上传")
            include_partner = change["enabled"]
            if not include_partner:
                snapshot = {k: v for k, v in snapshot.items() if k != "agyPartnerRateLimit"}
        method = "PATCH" if _needs_upload(snapshot, files.get(fname) or {}) else "GET"
        payload = {"files": {fname: snapshot_file()}}

    if method == "GET":
        resp_obj = meta
    else:
        req = urllib.request.Request(url, data=json.dumps(payload).encode("utf-8"), headers=headers, method=method)
        with urllib.request.urlopen(req, timeout=25) as resp:
            resp_obj = json.loads(resp.read().decode("utf-8"))

    final_id = resp_obj["id"]
    peers = []
    for k, meta in (resp_obj.get("files") or {}).items():
        if k.startswith(FILE_PREFIX) and k.endswith(".json") and k != fname:
            raw_c = meta.get("content")
            if meta.get("truncated") or not raw_c:
                raw_url = meta.get("raw_url") or ""
                parsed = urllib.parse.urlsplit(raw_url)
                if parsed.scheme != "https" or parsed.hostname != "gist.githubusercontent.com":
                    raise ValueError("其他设备的快照缺失或下载地址无效")
                r2 = urllib.request.Request(raw_url, headers={"User-Agent": headers["User-Agent"]}, method="GET")
                with urllib.request.urlopen(r2, timeout=20) as resp2:
                    raw_c = resp2.read().decode("utf-8")
            peer = json.loads(raw_c)
            if not isinstance(peer, dict) or not peer.get("deviceId"):
                raise ValueError("其他设备的快照格式无效")
            if peer["deviceId"] != snapshot["deviceId"]:
                if not include_partner:
                    peer.pop("agyPartnerRateLimit", None)
                peers.append(peer)
    return (final_id, peers)


def main(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(description="将本机脱敏 Token 用量快照同步至 GitHub 私密 Gist")
    p.add_argument("--gist-id", default=os.environ.get("TOKEN_USAGE_GIST_ID", ""), help="已有私密 Gist ID（留空则新建）")
    p.add_argument("--device-name", default="", help="本机显示名称（如 Linux-wr / Office-Mac）")
    p.add_argument("--device-id", default="", help="可选固定设备短 ID")
    p.add_argument("--dry-run", action="store_true", help="仅在本地生成并打印快照摘要，不发起网络请求")
    p.add_argument("--no-codex-poll", action="store_true", help="跳过通过本机 Codex CLI 主动读取账号额度")
    p.add_argument("--no-extra-sources", action="store_true", help="跳过采集 Claude Code 与 Gemini CLI 会话")
    args = p.parse_args(argv)

    dev_id, dev_name = default_device_identity(args.device_id, args.device_name, persist=not args.dry_run)
    snap = collect_device_snapshot(
        dev_id,
        dev_name,
        query_daemon=not args.dry_run,
        poll_codex=not args.no_codex_poll,
        include_extra_sources=not args.no_extra_sources,
    )
    raw_bytes = len(json.dumps(snap, ensure_ascii=False).encode("utf-8"))
    print(f"[本机快照] 设备={dev_name} ({dev_id}) | 会话={len(snap['sessions'])} 个 | 快照体积={raw_bytes / 1024:.1f} KB")

    if args.dry_run:
        return 0

    cfg_dir = os.path.expanduser("~/.config/token-usage-monitor")
    cred_file = os.path.join(cfg_dir, "credentials.json")
    saved_cred: Dict[str, str] = {}
    if os.path.exists(cred_file):
        try:
            with open(cred_file, "r", encoding="utf-8") as f:
                saved_cred = json.load(f)
        except Exception:
            pass

    token = os.environ.get("TOKEN_USAGE_GIST_TOKEN", "").strip() or saved_cred.get("token", "").strip()
    if not token and sys.stdin.isatty():
        print(f"首次使用请在浏览器打开以下链接一键生成 Token（已自动勾选 gist 权限）：\n  {TOKEN_NEW_URL}")
        token = getpass.getpass("粘贴生成的 GitHub Token (输入不回显): ").strip()
        if token:
            os.makedirs(cfg_dir, exist_ok=True)
            fd = os.open(cred_file, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump({"token": token}, f)
            print(f"已安全保存至 {cred_file} (权限 0600)，后续运行无需重复输入。")

    if not token:
        print(f"错误: 未配置 GitHub Token。请打开 {TOKEN_NEW_URL} 生成并通过 TOKEN_USAGE_GIST_TOKEN 传入或交互式运行。", file=sys.stderr)
        return 1

    eff_gist_id = args.gist_id or saved_cred.get("gist_id", "")
    try:
        gid, peers = sync_to_gist(token, eff_gist_id, snap)
        if gid and gid != saved_cred.get("gist_id") and os.path.exists(cred_file):
            saved_cred["token"] = token
            saved_cred["gist_id"] = gid
            fd = os.open(cred_file, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump(saved_cred, f)
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", errors="ignore")[:200]
        print(f"GitHub API 错误 ({exc.code}): {body}", file=sys.stderr)
        return 1
    except Exception as exc:
        print(f"同步失败: {exc}", file=sys.stderr)
        return 1

    peer_names = ", ".join(f"{x.get('deviceName')} ({len(x.get('sessions', []))}会话)" for x in peers) or "暂无其他设备"
    print(f"[Gist 同步成功] Gist ID: {gid} | 同伴设备: {peer_names}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
