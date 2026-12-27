import io
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from scripts import sync_agent as agent


def response(body):
    return io.BytesIO(json.dumps(body).encode())


class SyncTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        env = patch.dict(os.environ, HOME=tmp.name, CODEX_HOME=str(self.home / "codex"))
        env.start()
        self.addCleanup(env.stop)

    def test_dry_run_never_contacts_daemon_or_github(self):
        with patch("urllib.request.urlopen", side_effect=AssertionError("network")), \
                patch.object(agent, "query_local_agy_quotas", side_effect=AssertionError("daemon")):
            self.assertEqual(agent.main(["--dry-run", "--device-name", "test", "--device-id", "dry"]), 0)
        self.assertFalse((self.home / ".config").exists())

    def test_dual_windows(self):
        path = self.home / "codex/sessions/log.jsonl"
        path.parent.mkdir(parents=True)
        limits = {"primary": {"used_percent": 21, "window_minutes": 300, "resets_at": 1234},
                  "secondary": {"used_percent": 56, "window_minutes": 10080, "resets_at": 4567}}
        payload = {"type": "token_count", "rate_limits": limits,
                   "info": {"total_token_usage": {"total_tokens": 33},
                            "last_token_usage": {"input_tokens": 23, "cached_input_tokens": 12, "output_tokens": 10}}}
        line = json.dumps({"type": "event_msg", "timestamp": 1000, "payload": payload})
        path.write_text(line + "\n" + line + "\n")
        snap = agent.collect_device_snapshot("dev", "test", query_daemon=False)
        self.assertEqual(snap["rateLimit"]["usedPercent"], 21)
        self.assertEqual(snap["rateLimit"]["secondaryUsedPercent"], 56)
        self.assertEqual(snap["rateLimit"]["secondaryResetsAtEpoch"], 4567)
        self.assertEqual(snap["sessions"][0]["hourlyBuckets"][0]["calls"], 1)

    def test_speed_tiers_in_same_hour_and_switches(self):
        path = self.home / "codex/sessions/log.jsonl"
        path.parent.mkdir(parents=True)
        def setting(tier, thread="a"):
            return dict(type="event_msg", payload=dict(type="thread_settings_applied", thread_id=thread,
                        thread_settings=dict(model="gpt-6.3-astra", service_tier=tier)))
        def call(n, **extra):
            return dict(type="token_usage_record", payload=dict(thread_id="a", model="gpt-6.3-astra",
                        usage=dict(input_tokens=n), **extra))
        items = [call(1), setting("default"), call(2), setting("priority"), setting("standard", "b"),
                 call(3), call(4, service_tier="default"), call(5), setting("auto"), call(6)]
        path.write_text("".join(json.dumps(dict(row, timestamp=1000+i))+"\n" for i,row in enumerate(items)))
        snap = agent.collect_device_snapshot("dev", "test", query_daemon=False)
        hours = snap["sessions"][0]["hourlyBuckets"]
        self.assertEqual({b.get("speed"): (b["uncachedInput"], b["calls"]) for b in hours},
                         {"standard": (6,2), "fast": (8,2), None: (7,2)})
        self.assertNotIn("thread_id", json.dumps(hours))

    def test_fallback_count_inherits_speed(self):
        path = self.home / "codex/sessions/log.jsonl"
        path.parent.mkdir(parents=True)
        a = dict(type="turn_context", timestamp=1000, payload=dict(model="gpt-6.3-astra", service_tier="fast"))
        b = dict(type="event_msg", timestamp=1001, payload=dict(type="token_count", info=dict(
            last_token_usage=dict(input_tokens=15), total_token_usage=dict(total_tokens=15))))
        path.write_text(json.dumps(a)+"\n"+json.dumps(b)+"\n")
        snap = agent.collect_device_snapshot("dev", "test", query_daemon=False)
        self.assertEqual(snap["sessions"][0]["hourlyBuckets"][0]["speed"], "fast")

    def test_duplicate_session_prefers_more_calls_then_newer_file(self):
        for home, steps in [("antigravity", 2), ("antigravity-cli", 1)]:
            path = self.home / ".gemini" / home / "brain/same/.system_generated/logs/transcript.jsonl"
            path.parent.mkdir(parents=True)
            path.write_text("".join(json.dumps({"step_index": i, "input_tokens": 5}) + "\n" for i in range(steps)))
        for base, timestamp, value in [("sessions", 200, 33), ("archived_sessions", 100, 10)]:
            path = self.home / "codex" / base / "same.jsonl"
            path.parent.mkdir(parents=True)
            path.write_text(json.dumps({"type": "token_usage_record", "payload": {"usage": {"input_tokens": value}}}))
            os.utime(path, (timestamp, timestamp))
        rows = agent.collect_device_snapshot("dev", "test", query_daemon=False)["sessions"]
        self.assertEqual(len(rows), 2)
        by_provider = {s["provider"]: s["hourlyBuckets"][0] for s in rows}
        self.assertEqual(by_provider["codex"]["uncachedInput"], 33)
        self.assertEqual(by_provider["antigravity"]["calls"], 2)

    def test_unchanged_get_still_reads_peers_and_refreshes_hourly(self):
        local = agent.collect_device_snapshot("dev", "test", query_daemon=False)
        previous = dict(local, exportedAtEpoch=local["exportedAtEpoch"] - 60)
        remote = {"id": "abc", "public": False, "files": {
            "token-usage-device-dev.json": {"content": json.dumps(previous)},
            "token-usage-device-peer.json": {"content": json.dumps({"deviceId": "peer"})},
        }}
        with patch("urllib.request.urlopen", return_value=response(remote)) as urlopen:
            _, peers = agent.sync_to_gist("fake", "abc", local)
            self.assertEqual(peers, [{"deviceId": "peer"}])
            self.assertEqual(urlopen.call_count, 1)
            self.assertEqual(urlopen.call_args[0][0].get_method(), "GET")
        for change in [{"deviceName": "new"}, {"rateLimit": {"usedPercent": 5}},
                       {"exportedAtEpoch": previous["exportedAtEpoch"] + 3600}]:
            with patch("urllib.request.urlopen", side_effect=[response(remote), response(remote)]) as urlopen:
                agent.sync_to_gist("fake", "abc", dict(local, **change))
                self.assertEqual(urlopen.call_args[0][0].get_method(), "PATCH")

    def test_shared_quota_preference_filters_only_partner_readings(self):
        snap = agent.collect_device_snapshot("dev", "test", query_daemon=False)
        snap.update(agyPartnerRateLimit={"usedPercent": 90}, agyRateLimit={"usedPercent": 25},
                    sessions=[{"provider": "antigravity", "sessionId": "1", "model": "claude"}])
        files = {"token-usage-device-peer.json": {"content": json.dumps(dict(snap, deviceId="peer"))}}
        remote = {"id": "abc", "public": False, "files": files}
        for enabled in (False, True):
            files[agent.PARTNER_PREFERENCE_FILE] = {"content": json.dumps(
                dict(schemaVersion=1, enabled=enabled, changedAtMillis=123))}
            with patch("urllib.request.urlopen", side_effect=[response(remote), response(remote)]) as http:
                _, peers = agent.sync_to_gist("fake", "abc", snap)
                edits = json.loads(http.call_args[0][0].data)["files"]
                self.assertEqual(list(edits), ["token-usage-device-dev.json"])
                outgoing = json.loads(edits["token-usage-device-dev.json"]["content"])
                for row in (outgoing, peers[0]):
                    self.assertEqual("agyPartnerRateLimit" in row, enabled)
                    self.assertEqual(row["agyRateLimit"], snap["agyRateLimit"])
                    self.assertEqual(row["sessions"], snap["sessions"])
        files[agent.PARTNER_PREFERENCE_FILE]["truncated"] = True
        with patch("urllib.request.urlopen", return_value=response(remote)) as http:
            with self.assertRaises(ValueError):
                agent.sync_to_gist("fake", "abc", snap)
            self.assertEqual(http.call_count, 1)

    def test_discover_filters_public_and_update_channels(self):
        data = [{"id": "abc", "description": agent.GIST_MARKER, "public": True},
                {"id": "123", "description": agent.GIST_MARKER + " · Private App Release Channel", "public": False},
                {"id": "def", "description": agent.GIST_MARKER, "public": False}]
        with patch("urllib.request.urlopen", return_value=response(data)):
            self.assertEqual(agent.discover_existing_gist({}), "def")

    def test_reject_public_gist_before_upload(self):
        with patch("urllib.request.urlopen", return_value=response({"public": True})) as urlopen:
            with self.assertRaises(ValueError):
                agent.sync_to_gist("fake", "abc", {"deviceId": "dev"})
            self.assertEqual(urlopen.call_count, 1)
            self.assertEqual(urlopen.call_args[0][0].get_method(), "GET")

    def test_truncated_peer_does_not_receive_auth_on_raw_host(self):
        files = {"token-usage-device-peer.json": {"truncated": True, "raw_url": "https://gist.githubusercontent.com/test"}}
        with patch("urllib.request.urlopen", side_effect=[response({"public": False}),
                   response({"id": "abc", "files": files}), response({"deviceId": "peer"})]) as urlopen:
            gid, peers = agent.sync_to_gist("fake", "abc", {"deviceId": "dev"})
            self.assertEqual((gid, peers), ("abc", [{"deviceId": "peer"}]))
            self.assertIsNone(urlopen.call_args[0][0].get_header("Authorization"))
