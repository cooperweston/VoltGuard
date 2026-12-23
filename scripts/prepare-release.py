"""Validate or tag a stable release from a version bump in Models.swift."""
from pathlib import Path
import re
import subprocess
import sys

ZERO_SHA = "0" * 40
VERSION_RE = re.compile(r'public static let version = "([^"]+)"')
STABLE_VERSION_RE = re.compile(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)")
STABLE_TAG_RE = re.compile(r"v\d+\.\d+\.\d+")


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def version_at(ref):
    try:
        source = git("show", f"{ref}:Sources/VoltGuardCore/Models.swift")
    except subprocess.CalledProcessError as exc:
        raise SystemExit(f"Could not read Models.swift at ref '{ref}'") from exc
    match = VERSION_RE.search(source)
    if not match:
        raise SystemExit(f"Could not find VoltGuardPaths.version in Models.swift at ref '{ref}'")
    return match.group(1)


def prepare(before, mode):
    if mode not in {"check", "main"}:
        raise SystemExit(f"Invalid mode '{mode}' (expected 'check' or 'main')")

    version = version_at("HEAD")
    if before and before != ZERO_SHA:
        try:
            previous_version = version_at(before)
        except SystemExit:
            previous_version = None
        if previous_version == version:
            return None

    if not STABLE_VERSION_RE.fullmatch(version):
        raise SystemExit("Automatic releases require a stable X.Y.Z version")

    tag = "v" + version
    tags = git("tag", "--merged", "HEAD", "--sort=-version:refname").splitlines()
    previous = next((t for t in tags if STABLE_TAG_RE.fullmatch(t)), None)

    if git("tag", "--list", tag):
        if mode == "main" and git("rev-list", "-1", tag) == git("rev-parse", "HEAD"):
            return tag
        raise SystemExit(f"{tag} already exists")

    if previous and previous != tag:
        if tuple(map(int, version.split("."))) <= tuple(map(int, previous[1:].split("."))):
            raise SystemExit(f"{tag} must be newer than {previous}")

    changelog_path = Path("CHANGELOG.md")
    if not changelog_path.is_file():
        raise SystemExit("CHANGELOG.md is missing")
    text = changelog_path.read_text(encoding="utf-8")
    if not re.search(rf"^## \[{re.escape(version)}\](?: |$)", text, re.M):
        raise SystemExit(f"Add a CHANGELOG.md entry for [{version}] before releasing")

    if mode == "main":
        git("push", "origin", f"HEAD:refs/tags/{tag}")
        return tag
    return None


def main(argv):
    if len(argv) != 3:
        raise SystemExit(f"Usage: {argv[0]} <before-ref> <check|main>")
    result = prepare(argv[1], argv[2])
    if result:
        print(result)


if __name__ == "__main__":
    main(sys.argv)
