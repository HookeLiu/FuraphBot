"""Measure Git file timelines in a disposable synthetic repository."""

import os
from pathlib import Path
import subprocess
import tempfile
from time import perf_counter


def probe(root: Path) -> None:
    repo = root / "project"
    repo.mkdir()
    config = root / "empty-config"
    config.touch()
    env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
    env.update(GIT_CONFIG_GLOBAL=str(config), GIT_CONFIG_NOSYSTEM="1")

    def git(*args, cwd=repo):
        cmd = ["git", "-c", "user.name=ENV Probe", "-c", "user.email=probe@example.invalid",
               "-c", f"core.hooksPath={root / 'no-hooks'}", *args]
        return subprocess.check_output(cmd, cwd=cwd, env=env, text=True).strip()

    git("init", "--quiet", "--template=")
    (repo / "note").write_bytes(b"base")
    (repo / "asset").write_bytes(os.urandom(16 * 1024 * 1024))
    git("add", "asset", "note")
    git("commit", "--quiet", "-m", "baseline")
    base = git("rev-parse", "HEAD")
    a, b, c, d = [root / label for label in "ABCD"]
    start = perf_counter()
    for folder in (a, b):
        git("worktree", "add", "--quiet", "--detach", str(folder), base)
    fork_ms = round((perf_counter() - start) * 1000)
    for folder in (a, b):
        (folder / "note").write_text(folder.name, encoding="ascii")
        git("commit", "--quiet", "-am", folder.name, cwd=folder)
        git("branch", f"timeline-{folder.name}", "HEAD", cwd=folder)
    git("worktree", "add", "--quiet", "--detach", str(c), "timeline-A")
    git("worktree", "add", "--quiet", "--detach", str(d), base)
    assert (c / "note").read_bytes() == b"A"
    (c / "note").write_bytes(b"C")
    assert [(p / "note").read_bytes() for p in (a, b, c, d)] == [b"A", b"B", b"C", b"base"]
    assert git("rev-parse", "timeline-A^") == git("rev-parse", "timeline-B^") == base
    print(f"PASS tracked files A/B/C/D; fork_pair_ms={fork_ms}; "
          f"two_checked_out_assets_bytes={sum((p / 'asset').stat().st_size for p in (a, b))}")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="furaph-env-git-") as folder:
        probe(Path(folder))
