import io
import json
import unittest
from unittest.mock import patch

from scripts import publish_update as publisher


class PublishTests(unittest.TestCase):
    def test_filter_channels(self):
        items = [{"description": publisher.RELEASE_MARKER, "public": True, "id": "aaa"},
                 {"description": publisher.RELEASE_MARKER, "public": False, "id": "bbb"}]
        with patch("urllib.request.urlopen", return_value=io.BytesIO(json.dumps(items).encode())):
            self.assertEqual(publisher.discover_sync_or_release_gist("test", publisher.RELEASE_MARKER), "bbb")

    def test_validate_private_and_separate_channels(self):
        sync = {"public": False, "files": {"token-usage-device-dev.json": {}}}
        release = {"public": False, "description": publisher.RELEASE_MARKER}
        for response, requested_release in [(sync, True), (release, False), ({"public": True}, False), ({}, True)]:
            with patch.object(publisher, "gh_request", return_value=response) as request:
                with self.assertRaises(ValueError):
                    publisher.checked_channel("test", "abc", release=requested_release)
                self.assertEqual(request.call_count, 1)
                self.assertEqual(request.call_args[0][1], "GET")

    def test_invalid_channel_id(self):
        with patch.object(publisher, "gh_request", side_effect=AssertionError("network")):
            with self.assertRaises(ValueError):
                publisher.checked_channel("test", "abc/123", release=True)
