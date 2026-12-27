"""Nothing unverified may reach the channel, and the channel never loses a concurrent change."""
import json
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

try:
    from . import publish, release
    from .test_assemble import AssembledRelease
except ImportError:
    import publish
    import release
    from test_assemble import AssembledRelease

OLD, NEW = "2026.01.02.1", "2026.01.03.1"


class PublishTests(AssembledRelease, unittest.TestCase):
    """Real Git repositories and release files; only GitHub's API and the public download are replaced."""

    def setUp(self):
        super().setUp()
        self.origin, clone = self.root / "origin.git", self.root / "clone"
        self.git("init", "--quiet", "--bare", "--initial-branch=main", str(self.origin), cwd=self.root)
        self.git("clone", "--quiet", str(self.origin), str(clone), cwd=self.root)
        self.clone = clone
        self.commit("tools.txt", "tools\n", "main")
        self.revision = self.git("rev-parse", "HEAD")
        self.git("switch", "--quiet", "--orphan", "channel")
        self.commit(publish.CHANNEL_FILE, '{"schema_version":1,"releases":[],"withdrawn_release_ids":[]}',
                    "dictionary-channel")
        self.git("switch", "--quiet", "--detach", self.revision)
        self.github = {}  # tag -> {"files", "isDraft", "targetCommitish"}
        self.edits = []
        self.public = []
        for name, value in (("REPOSITORY", clone), ("gh", self.gh)):
            patcher = patch.object(publish, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        patcher = patch.object(release, "verify_remote", self.verify_remote)
        patcher.start()
        self.addCleanup(patcher.stop)

    def git(self, *arguments, cwd=None):
        return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.org", "-c", "commit.gpgsign=false",
                               *arguments], cwd=cwd or self.clone, check=True, text=True, capture_output=True).stdout.strip()

    def commit(self, name, text, branch):
        path = self.clone / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        self.git("add", name)
        self.git("commit", "--quiet", "-m", name)
        self.git("push", "--quiet", "origin", f"HEAD:refs/heads/{branch}")

    def gh(self, _, action, *arguments):
        if action == "list":
            return json.dumps(list(self.github))
        name = arguments[0]
        if action == "create":
            flags = arguments.index("--draft")
            self.github[name] = {"files": {Path(p).name: Path(p).read_bytes() for p in arguments[1:flags]},
                                 "isDraft": True, "targetCommitish": arguments[arguments.index("--target") + 1]}
        elif action == "view":
            return json.dumps({key: self.github[name][key] for key in ("isDraft", "targetCommitish")})
        elif action == "download":
            for file, data in self.github[name]["files"].items():
                (Path(arguments[arguments.index("--dir") + 1]) / file).write_bytes(data)
        elif action == "edit":
            self.edits.append(arguments)
            self.github[name]["isDraft"] = False
        else:
            self.fail(f"unexpected gh release {action}")
        return ""

    def verify_remote(self, url, sha256):
        self.assertFalse(self.github[url.split("/")[-2]]["isDraft"], "drafts cannot be downloaded anonymously")
        self.public.append(url)

    def upload(self, release_id):
        directory = self.root / release_id
        with patch.object(publish.assemble.subprocess, "check_output", return_value=self.revision):
            publish.assemble.assemble(self.data, directory, release_id, publish.base_url(release_id))
        notes = self.root / "notes.md"
        notes.write_text("notes\n")
        return publish.draft(directory, "lx1", notes)

    def offered(self):
        channel = json.loads(self.git("show", f"dictionary-channel:{publish.CHANNEL_FILE}", cwd=self.origin))
        return [entry["release_id"] for entry in channel["releases"]], channel["withdrawn_release_ids"]

    def commits(self):
        return int(self.git("rev-list", "--count", "dictionary-channel", cwd=self.origin))

    def test_draft_is_checked_published_and_offered_once(self):
        sha256 = self.upload(OLD)
        publish.check(OLD, sha256, "lx1")
        self.assertEqual((self.offered(), self.edits), (([], []), []))
        publish.publish(OLD, sha256, "lx1")
        self.assertEqual(self.edits, [(f"dict-{OLD}", "--draft=false", "--latest=false")])
        self.assertEqual(self.offered(), ([OLD], []))
        commits = self.commits()
        publish.publish(OLD, sha256, "lx1")
        self.assertEqual((len(self.edits), len(self.public), self.commits()), (1, 2, commits))
        self.assertEqual(self.git("worktree", "list", "--porcelain").count("worktree "), 1)

    def test_changed_uploads_are_never_published(self):
        sha256 = self.upload(OLD)
        draft = self.github[f"dict-{OLD}"]
        original = dict(draft["files"])
        for files, problem in (({"base.lx": b"changed"}, "resource mismatch"), ({"manifest.json": b"{}"}, "reviewed"),
                               ({"extra.txt": b"extra"}, "extra.txt")):
            draft["files"] = {**original, **files}
            with self.subTest(problem), self.assertRaisesRegex(ValueError, problem):
                publish.publish(OLD, sha256, "lx1")
        draft["files"] = original
        draft["targetCommitish"] = "main"
        with self.assertRaisesRegex(ValueError, "tool revision"):
            publish.publish(OLD, sha256, "lx1")
        self.assertEqual((self.edits, self.offered()), ([], ([], [])))

    def test_files_offered_from_elsewhere_are_not_uploaded(self):
        with patch.object(publish.assemble, "DOWNLOADS", "https://example.org"), \
                patch.object(publish.assemble.subprocess, "check_output", return_value=self.revision):
            publish.assemble.assemble(self.data, self.root / OLD, OLD, publish.base_url(OLD))
        with self.assertRaisesRegex(ValueError, "elsewhere"):
            publish.draft(self.root / OLD, "lx1", self.root / "notes.md")
        self.assertEqual(self.github, {})

    def test_failed_anonymous_download_leaves_the_channel_alone_and_can_be_retried(self):
        sha256 = self.upload(OLD)
        with patch.object(release, "verify_remote", side_effect=ValueError("remote manifest mismatch")):
            with self.assertRaisesRegex(ValueError, "remote"):
                publish.publish(OLD, sha256, "lx1")
        self.assertEqual(self.offered(), ([], []))
        publish.publish(OLD, sha256, "lx1")
        self.assertEqual((self.offered(), len(self.edits)), (([OLD], []), 1))

    def test_withdrawal_and_replacement_are_one_commit(self):
        old = self.upload(OLD)
        publish.publish(OLD, old, "lx1")
        publish.publish(NEW, self.upload(NEW), "lx1")
        self.assertEqual(self.offered(), ([NEW], []))
        commits = self.commits()
        publish.withdraw(NEW, OLD, old, "lx1")
        self.assertEqual((self.offered(), self.commits()), (([OLD], [NEW]), commits + 1))
        publish.withdraw(OLD, "", "", "lx1")
        self.assertEqual(self.offered(), ([], [NEW, OLD]))

    def test_replacement_must_be_another_published_release(self):
        publish.publish(OLD, self.upload(OLD), "lx1")
        with self.assertRaisesRegex(ValueError, "not published"):
            publish.withdraw(OLD, NEW, self.upload(NEW), "lx1")
        with self.assertRaisesRegex(ValueError, "itself"):
            publish.withdraw(OLD, OLD, "", "lx1")
        self.assertEqual(self.offered(), ([OLD], []))

    def test_a_concurrent_channel_change_is_kept(self):
        sha256 = self.upload(OLD)
        rival = {"series": "wubi86-v1", "release_id": "2026.01.01.1"}
        promote, raced = release.promote_channel, []

        def race(channel, *arguments):
            if not raced:
                raced.append(True)
                other = self.root / "rival"
                self.git("clone", "--quiet", "--branch", "dictionary-channel", str(self.origin), str(other), cwd=self.root)
                (other / publish.CHANNEL_FILE).write_text(json.dumps({**channel, "releases": [rival]}))
                self.git("commit", "--quiet", "-am", "rival", cwd=other)
                self.git("push", "--quiet", cwd=other)
            return promote(channel, *arguments)

        with patch.object(release, "promote_channel", race):
            publish.publish(OLD, sha256, "lx1")
        self.assertEqual(self.offered(), ([rival["release_id"], OLD], []))

    def test_draft_needs_a_new_id_and_a_pushed_revision(self):
        self.upload(OLD)
        with self.assertRaisesRegex(ValueError, "already exists"):
            publish.draft(self.root / OLD, "lx1", self.root / "notes.md")
        self.git("commit", "--quiet", "--allow-empty", "-m", "local only")
        self.revision = self.git("rev-parse", "HEAD")
        with self.assertRaisesRegex(ValueError, "not on main"):
            self.upload(NEW)
        self.assertEqual(list(self.github), [f"dict-{OLD}"])


if __name__ == "__main__":
    unittest.main()
