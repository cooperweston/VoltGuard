"""Prepare a stable release from a pull request or merged main commit."""
from datetime import datetime, timezone
from pathlib import Path
import re
import subprocess


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def version_at(ref):
    source = git("show", f"{ref}:Sources/VoltGuardCore/Models.swift")
    return re.search(r'public static let version = "([^"]+)"', source)[1]


def prepare(before, mode):
    version = version_at("HEAD")
    if version == version_at(before):
        return
    if not re.fullmatch(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)", version):
        raise SystemExit("Automatic releases require a stable X.Y.Z version")

    tag = "v" + version
    tags = git("tag", "--merged", "HEAD", "--sort=-version:refname").splitlines()
    previous = next(t for t in tags if re.fullmatch(r"v\d+\.\d+\.\d+", t))
    if git("tag", "--list", tag):
        if mode == "main" and git("rev-list", "-1", tag) == git("rev-parse", "HEAD"):
            return tag
        raise SystemExit(f"{tag} already exists")
    if tuple(map(int, version.split("."))) <= tuple(map(int, previous[1:].split("."))):
        raise SystemExit(f"{tag} must be newer than {previous}")

    path = Path("CHANGELOG.md")
    text = path.read_text()
    if not re.search(rf"^## \[{re.escape(version)}\](?: |$)", text, re.M):
        if mode != "branch":
            raise SystemExit(f"Add a CHANGELOG.md entry for [{version}] before releasing")
        subjects = git("log", "--no-merges", "--format=%s", f"{previous}..HEAD")
        date = datetime.now(timezone.utc).date()
        notes = f"## [{version}] - {date}\n\n### Changes\n"
        notes += "".join(f"- {title}\n" for title in subjects.splitlines())
        index = text.index("\n## [" + previous[1:] + "]")
        path.write_text(text[:index] + "\n" + notes + text[index:])
        git("add", "CHANGELOG.md")
        git("commit", "-m", f"docs(changelog): record {tag}")

        git("push", "origin", "HEAD:refs/heads/" + sys.argv[3])
        return git("rev-parse", "HEAD")

    if mode == "main":
        git("push", "origin", f"HEAD:refs/tags/{tag}")
        return tag


if __name__ == "__main__":
    import sys
    print(prepare(sys.argv[1], sys.argv[2]) or "")
