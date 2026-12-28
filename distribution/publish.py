#!/usr/bin/env python3
"""Publish and withdraw official dictionary releases on GitHub. See distribution/README.md.

draft     on the maintainer's machine: upload an assembled release as a draft
check     in the workflow: verify the uploaded release before anyone approves it
publish   after approval: publish it, verify it anonymously, then offer it in the channel
withdraw  after approval: withdraw a release and offer another one in the same channel commit
"""
import argparse
from contextlib import contextmanager
import json
from pathlib import Path
import subprocess
import tempfile

if __package__:
    from . import assemble, release
else:
    import assemble
    import release

REPOSITORY = Path(__file__).resolve().parents[1]
CHANNEL_BRANCH = "refs/heads/dictionary-channel"
CHANNEL_FILE = "channels/stable.json"
PUSH_ATTEMPTS = 3


def git(*arguments: str, cwd: Path | None = None) -> str:
    return subprocess.run(["git", *arguments], cwd=cwd or REPOSITORY, check=True, text=True,
                          stdout=subprocess.PIPE).stdout.strip()


def gh(*arguments: str) -> str:
    return subprocess.run(["gh", *arguments], cwd=REPOSITORY, check=True, text=True,
                          stdout=subprocess.PIPE).stdout.strip()


def tag(release_id: str) -> str:
    release.require_release_id(release_id)
    return f"dict-{release_id}"


def base_url(release_id: str) -> str:
    return f"{assemble.DOWNLOADS}/{tag(release_id)}"


def manifest_url(release_id: str) -> str:
    return f"{base_url(release_id)}/manifest.json"


def verify_offer(directory: Path, release_id: str, series: str) -> dict:
    """Everything that can be checked before the files are public."""
    manifest = release.verify_release(directory, series=series)
    release.validate_publication(manifest, directory)
    if manifest["release_id"] != release_id:
        raise ValueError(f"the manifest is for {manifest['release_id']}, not {release_id}")
    if wrong := [r["url"] for r in manifest["resources"] if r["url"] != f"{base_url(release_id)}/{r['filename']}"]:
        raise ValueError(f"resources would be downloaded from elsewhere: {', '.join(wrong)}")
    expected = {"manifest.json", *(r["filename"] for r in manifest["resources"])}
    if extra := {path.name for path in directory.iterdir()} - expected:
        raise ValueError(f"files missing from the manifest: {', '.join(sorted(extra))}")
    return manifest


def require_on_main(revision: str) -> None:
    git("fetch", "--quiet", "origin", "refs/heads/main")
    if subprocess.run(["git", "merge-base", "--is-ancestor", revision, "FETCH_HEAD"], cwd=REPOSITORY).returncode:
        raise ValueError(f"tool revision is not on main: {revision}")


def draft(directory: Path, series: str, notes: Path) -> str:
    release_id = release.read_manifest(directory)["release_id"]
    manifest = verify_offer(directory, release_id, series)
    require_on_main(manifest["tool_revision"])
    if tag(release_id) in json.loads(gh("release", "list", "--limit", "1000", "--json", "tagName", "--jq", "map(.tagName)")):
        raise ValueError(f"{tag(release_id)} already exists; use a new release ID")
    gh("release", "create", tag(release_id), *map(str, sorted(directory.iterdir())), "--draft",
       "--target", manifest["tool_revision"], "--title", f"词库 {release_id}", "--notes-file", str(notes))
    return release.digest(directory / "manifest.json")


@contextmanager
def uploaded(release_id: str, sha256: str, series: str):
    """Yields the verified files as GitHub stores them, and whether they are still a draft."""
    state = json.loads(gh("release", "view", tag(release_id), "--json", "isDraft,targetCommitish"))
    with tempfile.TemporaryDirectory(prefix="lingxi-release-") as temporary:
        directory = Path(temporary)
        gh("release", "download", tag(release_id), "--dir", temporary)
        if release.digest(directory / "manifest.json") != sha256:
            raise ValueError("the uploaded manifest is not the one that was reviewed")
        manifest = verify_offer(directory, release_id, series)
        if state["isDraft"]:
            if state["targetCommitish"] != manifest["tool_revision"]:
                raise ValueError("the tag would not point at the manifest's tool revision")
            require_on_main(manifest["tool_revision"])
        yield directory, state["isDraft"]


def update_channel(change, message: str) -> None:
    """Commits `change(channel)` to the channel branch, applying it again if someone else got there first."""
    for attempt in range(1, PUSH_ATTEMPTS + 1):
        git("fetch", "--quiet", "origin", CHANNEL_BRANCH)
        with tempfile.TemporaryDirectory(prefix="lingxi-channel-") as temporary:
            checkout = Path(temporary) / "channel"
            git("worktree", "add", "--quiet", "--detach", str(checkout), "FETCH_HEAD")
            try:
                file = checkout / CHANNEL_FILE
                current = json.loads(file.read_text(encoding="utf-8"))
                changed = change(current)
                if changed == current:
                    print("the channel is already up to date")
                    return
                release.save_channel(file, changed)
                git("add", CHANNEL_FILE, cwd=checkout)
                git("-c", "user.name=github-actions[bot]",
                    "-c", "user.email=41898282+github-actions[bot]@users.noreply.github.com",
                    "commit", "--quiet", "-m", message, cwd=checkout)
                try:
                    git("push", "--quiet", "origin", f"HEAD:{CHANNEL_BRANCH}", cwd=checkout)
                    return
                except subprocess.CalledProcessError:
                    if attempt == PUSH_ATTEMPTS:
                        raise
            finally:
                git("worktree", "remove", "--force", str(checkout))


def check(release_id: str, sha256: str, series: str) -> None:
    with uploaded(release_id, sha256, series) as (_, is_draft):
        print(f"{tag(release_id)} is verified and {'still a draft' if is_draft else 'already published'}")


def publish(release_id: str, sha256: str, series: str) -> None:
    """Safe to run again after a failure: published files are only verified, never replaced."""
    with uploaded(release_id, sha256, series) as (directory, is_draft):
        if is_draft:
            # Dictionary releases must not become the repository's "latest" App release.
            gh("release", "edit", tag(release_id), "--draft=false", "--latest=false")
        release.verify_remote(manifest_url(release_id), sha256)
        update_channel(lambda channel: release.promote_channel(channel, directory, series, manifest_url(release_id)),
                       f"发布词库 {release_id}（{series}）")


def withdraw(release_id: str, replacement: str, sha256: str, series: str) -> None:
    release.require_release_id(release_id)
    if not replacement:
        update_channel(lambda channel: release.withdraw_release(channel, release_id), f"撤回词库 {release_id}")
        return
    if replacement == release_id:
        raise ValueError("a release cannot replace itself")
    with uploaded(replacement, sha256, series) as (directory, is_draft):
        if is_draft:
            raise ValueError(f"the replacement is not published: {replacement}")
        release.verify_remote(manifest_url(replacement), sha256)
        update_channel(lambda channel: release.promote_channel(release.withdraw_release(channel, release_id), directory,
                                                               series, manifest_url(replacement)),
                       f"撤回词库 {release_id}，换回 {replacement}（{series}）")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("draft", "check", "publish", "withdraw"):
        command = commands.add_parser(name)
        command.add_argument("--series", default="lx1")
        if name == "draft":
            command.add_argument("--directory", type=Path, required=True)
            command.add_argument("--notes", type=Path, required=True)
            continue
        command.add_argument("--release-id", required=True)
        command.add_argument("--sha256", required=name != "withdraw", default="",
                             help="SHA-256 of the manifest of the release being offered")
        if name == "withdraw":
            command.add_argument("--replacement", default="", help="published release to offer instead")
    args = parser.parse_args()
    if args.command == "draft":
        print(f"manifest SHA-256: {draft(args.directory.resolve(), args.series, args.notes.resolve())}")
    elif args.command == "withdraw":
        withdraw(args.release_id, args.replacement, args.sha256, args.series)
    else:
        {"check": check, "publish": publish}[args.command](args.release_id, args.sha256, args.series)


if __name__ == "__main__":
    main()
