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
