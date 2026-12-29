"""Build metadata and publication checks for the public macOS release workflow."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import time


# Keep in sync with Sources/GitHubRelease.swift.
NUMBER = r"(0|[1-9][0-9]{0,8})"
TAG = re.compile(rf"v{NUMBER}\.{NUMBER}\.{NUMBER}")
MAX_SIZE = 64 * 1024 * 1024


def version(tag):
    match = TAG.fullmatch(tag)
    if not match:
        raise ValueError("Expected a release tag like v1.16.1 with no leading zeros")
    return tuple(map(int, match.groups()))


def prepare(tag, run_number, plist):
    """Only the disposable Actions checkout is changed, never the tagged commit."""
    version(tag)
    info = plistlib.loads(plist.read_bytes())
    if run_number < 1 or int(info["CFBundleVersion"]) < 1:
        raise ValueError("Build numbers must be positive")
    info["CFBundleShortVersionString"] = tag[1:]
    info["CFBundleVersion"] = str(int(info["CFBundleVersion"]) + run_number)
    plist.write_bytes(plistlib.dumps(info, sort_keys=False))
    print(f"Building {tag} (build {info['CFBundleVersion']})")


def files_for(tag, dist):
    version(tag)
    image = dist / f"TokenUsageMonitor-{tag[1:]}-Universal.dmg"
    sums = dist / "SHA256SUMS.txt"
    if any(p.is_symlink() or not p.is_file() for p in (image, sums)):
        raise ValueError("Missing or invalid release files")
    if not 0 < image.stat().st_size <= MAX_SIZE or sums.stat().st_size > 1024:
        raise ValueError("Invalid release file size")
    digest = hashlib.sha256(image.read_bytes()).hexdigest()
    if sums.read_bytes() != f"{digest}  {image.name}\n".encode():
        raise ValueError("SHA256SUMS.txt does not match the tagged DMG")
    return {image.name: (image.stat().st_size, "sha256:" + digest),
            sums.name: (sums.stat().st_size, "sha256:" + hashlib.sha256(sums.read_bytes()).hexdigest())}


def check_assets(release, expected):
    assets = release["assets"]
    actual = {a["name"]: (a["size"], a.get("digest")) for a in assets if a["state"] == "uploaded"}
    if len(assets) != len(expected) or actual != expected:
        raise ValueError("GitHub asset names, sizes or SHA-256 digests do not match")


def api(path, method="GET", **payload):
    command = ["gh", "api", f"repos/{os.environ['GITHUB_REPOSITORY']}/{path}",
               "--method", method, "-H", "Cache-Control: no-cache"]
    if payload:
        command.extend(["--input", "-"])
    if path.startswith("releases?"):
        command.extend(["--paginate", "--slurp"])
    result = subprocess.check_output(command, input=json.dumps(payload).encode() if payload else None)
    return json.loads(result)


def check_target(tag, commit):
    if api(f"commits/refs/tags/{tag}")["sha"] != commit:
        raise ValueError("The remote tag no longer points to the tested commit")
    found = None
    for page in api("releases?per_page=100"):
        for release in page:
            other = release["tag_name"]
            if other == tag:
                if found or not release["draft"]:
                    raise ValueError(f"{tag} already has a release, refusing to overwrite it")
                found = release
            elif not release["draft"] and not release["prerelease"] and TAG.fullmatch(other):
                if version(other) > version(tag):
                    raise ValueError(f"Refusing to replace newer stable release {other}")
    return found


def publish(tag, commit, dist):
    expected = files_for(tag, dist)
    if (os.environ.get("GITHUB_ACTIONS") != "true" or os.environ.get("GITHUB_EVENT_NAME") != "push"
            or os.environ.get("GITHUB_REF") != f"refs/tags/{tag}"):
        raise ValueError("Only a matching tag push may publish")
    if subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip() != commit:
        raise ValueError("Build and publish jobs checked out different commits")

    # A failed upload may leave a draft. Only resume our own draft for this commit.
    marker = f"<!-- TokenUsageMonitor Actions {commit} -->"
    draft = check_target(tag, commit)
    if not draft:
        draft = api("releases", "POST", tag_name=tag, target_commitish=commit, draft=True,
                    name=f"Token 用量监控 {tag}", generate_release_notes=True,
                    body=f"{marker}\n适用于 macOS 14 及以上，支持 Apple Silicon 和 Intel。"
                         "已安装 v1.16.0 或更高版本的用户可在应用内更新。"
                         "安装包使用临时签名，未经 Apple 公证。\n")

    def own_draft(item):
        return (item and item["id"] == draft["id"] and item["draft"] and not item["prerelease"]
                and item["tag_name"] == tag and item["author"]["login"] == "github-actions[bot]"
                and marker in (item["body"] or "")
                and all(a["name"] in expected for a in item["assets"]))

    if not own_draft(draft):
        raise ValueError("Refusing to change an unrelated draft")
    subprocess.run(["gh", "release", "upload", tag, "--repo", os.environ["GITHUB_REPOSITORY"],
                    "--clobber", *(str(dist / name) for name in expected)], check=True)

    # Recheck both the tag and competing releases immediately before making it public.
    ready = check_target(tag, commit)
    if not own_draft(ready):
        raise ValueError("Release draft changed during upload")
    check_assets(ready, expected)
    published = api(f"releases/{draft['id']}", "PATCH", draft=False, make_latest="true")
    check_assets(published, expected)
    print("Published", published["html_url"], flush=True)
    for delay in (0, 2, 5, 10):
        time.sleep(delay)
        latest = api("releases/latest")
        if (latest["id"] == draft["id"] and latest["tag_name"] == tag
                and not latest["draft"] and not latest["prerelease"]):
            check_assets(latest, expected)
            print(f"Verified {tag} as Latest")
            return
    raise ValueError("Release published but not yet visible as Latest. Inspect GitHub before retrying.")


if __name__ == "__main__":
    action, release_tag = sys.argv[1:]
    if action == "prepare":
        prepare(release_tag, int(os.environ["GITHUB_RUN_NUMBER"]), Path("Resources/Info.plist"))
    elif action == "verify":
        print(files_for(release_tag, Path("dist")))
    elif action == "publish":
        publish(release_tag, os.environ["TESTED_COMMIT"], Path("dist"))
    else:
        raise SystemExit("Use prepare, verify or publish with a vX.Y.Z tag")
