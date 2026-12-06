#!/usr/bin/env python3
"""Check a pull request against docs/pipeline.md: tools/pr-audit.py <PR number>... | --self-test

Reads the PR with `gh` (GH_TOKEN in CI). Exit 1 when a rule fails; each failure says how to fix
or override it. Overrides are labels, so a re-run (labeling re-triggers CI) picks them up.
"""
import fnmatch, json, re, subprocess, sys

BUDGET = 500  # changed lines (adds + deletes) outside NOT_COUNTED; label `big-diff` to go over
LOGIC = 40    # lines added under Sources/ before a test or bench is asked for
NOT_COUNTED = ["*.md", "*/Fixtures/*", "docs/fixtures/*", "perf/results/*", "release/bitwarden/*",
               "Canvas/canvas.html", "*.resolved", "*.lock", "*-lock.json", "*.png", "*.jpg", "*.svg"]
DEP_FILES = {"Package.swift": r"\.package\(", "Package.resolved": r'"identity"', "package.json": r'"\S+": "',
             "requirements.txt": r"\S", "pyproject.toml": r"\S", "Cargo.toml": r"\S", "go.mod": r"\S"}
EVIDENCE = re.compile(r"swift test|Tests/|\./bench|\bbench \w|perf/|python3 \S+\.py")


def gh(path, *args):
    return subprocess.run(["gh", "api", path, *args], check=True, capture_output=True, text=True).stdout


def check(files, body, labels):
    """files: GitHub's PR files (filename, additions, deletions, patch). Returns (size, failures)."""
    paths = [f["filename"] for f in files]
    added = lambda f: [l[1:] for l in (f.get("patch") or "").splitlines() if l.startswith("+") and not l.startswith("+++")]
    fails = []

    size = sum(f["additions"] + f["deletions"] for f in files
               if not any(fnmatch.fnmatch(f["filename"], g) for g in NOT_COUNTED))
    if size > BUDGET and "big-diff" not in labels:
        fails.append(f"{size} changed lines > {BUDGET}: split it, or label `big-diff` and say why in the body")

    deps = [f["filename"] for f in files if (rx := DEP_FILES.get(f["filename"].rsplit("/", 1)[-1]))
            and any(re.search(rx, l) for l in added(f))]
    if deps and not re.search(r"^Dependency:", body, re.M):
        fails.append(f"{', '.join(deps)} adds a dependency: add a `Dependency: <what, why Foundation/WebKit can't>` line to the body")

    logic = sum(f["additions"] for f in files if f["filename"].startswith("Sources/"))
    tested = any(p.startswith(("Tests/", "perf/", "docs/fixtures/")) or p == "bench" for p in paths)
    if logic >= LOGIC and not tested and not EVIDENCE.search(body):
        fails.append(f"{logic} lines of Sources/ with no test, bench or perf change and no test command in the body")

    if any(p.startswith("Sources/") for p in paths) and "CHANGELOG.md" not in paths and "no-changelog" not in labels:
        fails.append("Sources/ changed without a CHANGELOG.md line under Unreleased: add one, or label `no-changelog` (internal only)")

    return size, fails


def audit(n, repo):
    pr = json.loads(gh(f"repos/{repo}/pulls/{n}"))
    files = [json.loads(l) for l in gh(f"repos/{repo}/pulls/{n}/files?per_page=100", "--paginate", "--jq", ".[]|tojson").splitlines()]
    size, fails = check(files, pr["body"] or "", {l["name"] for l in pr["labels"]})
    print(f"#{n} {size} lines: " + ("ok" if not fails else "\n  ✗ " + "\n  ✗ ".join(fails)))
    return not fails


def selftest():
    f = lambda name, add, patch="": {"filename": name, "additions": add, "deletions": 0, "patch": patch}
    src, log = f("Sources/Search/A.swift", 50), f("CHANGELOG.md", 1)
    assert check([src, log, f("Tests/ATests.swift", 9)], "", set())[1] == []
    assert len(check([src, log], "", set())[1]) == 1                      # no test
    assert check([src, log], "`swift test --filter A`", set())[1] == []    # test named in the body
    assert len(check([src, f("Tests/T.swift", 1)], "", set())[1]) == 1     # no CHANGELOG
    assert check([f("Sources/B.swift", 600), log, f("Tests/T.swift", 1)], "", {"big-diff"})[1] == []
    assert check([f("Tests/Fixtures/x.html", 900)], "", set()) == (0, [])  # fixtures don't count
    dep = f("Package.swift", 1, '+        .package(url: "https://x/y", from: "1.0"),')
    assert len(check([dep], "", set())[1]) == 1
    assert check([dep], "Dependency: y, because z", set())[1] == []
    assert check([f("Package.swift", 1, '+ exclude: ["a"],')], "", set())[1] == []
    print("pr-audit self-test ok")


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        sys.exit(selftest())
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    repo = subprocess.run(["gh", "repo", "view", "--json", "nameWithOwner", "-q", ".nameWithOwner"],
                          check=True, capture_output=True, text=True).stdout.strip()
    sys.exit(0 if all([audit(int(n), repo) for n in sys.argv[1:]]) else 1)
