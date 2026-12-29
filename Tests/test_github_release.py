import hashlib
import os
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch

from scripts import github_release as release


class GitHubReleaseTests(unittest.TestCase):
    tag = "v1.16.1"
    commit = "a" * 40

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dist = Path(tmp.name)
        self.image = self.dist / "TokenUsageMonitor-1.16.1-Universal.dmg"
        self.image.write_bytes(b"test image")
        digest = hashlib.sha256(self.image.read_bytes()).hexdigest()
        (self.dist / "SHA256SUMS.txt").write_text(f"{digest}  {self.image.name}\n")
        self.assets = [dict(name=name, size=size, state="uploaded", digest=sha)
                       for name, (size, sha) in release.files_for(self.tag, self.dist).items()]
        self.draft = dict(id=20, draft=True, prerelease=False, tag_name=self.tag,
                          author={"login": "github-actions[bot]"}, assets=[],
                          body=f"<!-- TokenUsageMonitor Actions {self.commit} -->")
        self.ready = dict(self.draft, assets=self.assets)
        self.published = dict(self.ready, draft=False, html_url="https://example.org/release")
        self.old = dict(self.published, id=19, tag_name="v1.16.0")
        for guard in (patch.object(release, "print", create=True),
                      patch.dict(os.environ, GITHUB_ACTIONS="true", GITHUB_EVENT_NAME="push",
                                 GITHUB_REF="refs/tags/" + self.tag, GITHUB_REPOSITORY="test/repo"),
                      patch.object(release.subprocess, "check_output", return_value=self.commit + "\n")):
            guard.start()
            self.addCleanup(guard.stop)

    def test_version_matches_updater(self):
        self.assertGreater(release.version("v1.10.0"), release.version("v1.9.12"))
        for tag in ("1.17.0", "v1.17", "v01.17.0", "v1.2.003", "v1.2.3-beta", "v1.2.3\n",
                    "v1.2.3/extra", "v1.2.４", "v1.2.1234567890"):
            with self.subTest(tag=tag), self.assertRaises(ValueError):
                release.version(tag)

    def test_build_uses_tag_without_manual_plist_edit(self):
        plist = self.dist / "Info.plist"
        plist.write_bytes(plistlib.dumps(dict(CFBundleVersion="23", CFBundleShortVersionString="1.16.0",
                                               CFBundleIdentifier="example")))
        release.prepare(self.tag, 7, plist)
        self.assertEqual(plistlib.loads(plist.read_bytes()),
                         dict(CFBundleVersion="30", CFBundleShortVersionString="1.16.1",
                              CFBundleIdentifier="example"))

    def test_wrong_tag_or_tampered_image(self):
        with self.assertRaises(ValueError):
            release.files_for("v1.17.0", self.dist)
        self.image.write_bytes(b"corruption")
        with self.assertRaises(ValueError):
            release.files_for(self.tag, self.dist)

    def test_remote_files_must_match_exactly(self):
        image, sums = self.assets
        for pair in ([image], [image, image], [image, sums, sums], [dict(image, size=1), sums],
                     [dict(image, digest=None), sums], [image, dict(sums, state="starter")]):
            with self.subTest(assets=pair), self.assertRaises(ValueError):
                release.check_assets({"assets": pair}, release.files_for(self.tag, self.dist))

    @patch.object(release, "api")
    def test_never_replace_existing_release_or_publish_an_older_version(self, api):
        for item in (self.published, dict(self.published, prerelease=True),
                     dict(self.published, tag_name="v1.20.0")):
            api.side_effect = [{"sha": self.commit}, [[self.old], [item]]]
            with self.assertRaises(ValueError):
                release.check_target(self.tag, self.commit)
        api.side_effect = [{"sha": "different"}]
        with self.assertRaises(ValueError):
            release.check_target(self.tag, self.commit)

    @patch.object(release, "api")
    def test_manual_preview_never_publishes(self, api):
        with patch.dict(os.environ, GITHUB_EVENT_NAME="workflow_dispatch"), self.assertRaises(ValueError):
            release.publish(self.tag, self.commit, self.dist)
        api.assert_not_called()

    @patch.object(release.subprocess, "run")
    @patch.object(release, "api")
    def test_upload_and_validate_before_publishing(self, api, upload):
        head = {"sha": self.commit}
        api.side_effect = [head, [[self.old]], self.draft, head, [[self.ready]], self.published, self.published]
        release.publish(self.tag, self.commit, self.dist)
        upload.assert_called_once()
        self.assertEqual(upload.call_args.args[0][:4], ["gh", "release", "upload", self.tag])
        calls = api.call_args_list
        self.assertTrue(calls[2].kwargs["draft"])
        self.assertEqual(calls[5].args, ("releases/20", "PATCH"))
        self.assertEqual(calls[5].kwargs, {"draft": False, "make_latest": "true"})
        self.assertEqual(calls[-1].args, ("releases/latest",))

    @patch.object(release.subprocess, "run")
    @patch.object(release, "api")
    def test_ignore_manual_drafts_and_recheck_own_retry(self, api, upload):
        head = {"sha": self.commit}
        api.side_effect = [head, [[dict(self.draft, body="manual draft")]]]
        with self.assertRaises(ValueError):
            release.publish(self.tag, self.commit, self.dist)
        upload.assert_not_called()
        for after in ([self.draft], [self.ready, dict(self.old, tag_name="v1.17.0")]):
            api.side_effect = [head, [[self.draft]], head, [after]]
            with self.assertRaises(ValueError):
                release.publish(self.tag, self.commit, self.dist)
        self.assertEqual(upload.call_count, 2)
        self.assertTrue(all(len(call.args) == 1 for call in api.call_args_list))
