#!/usr/bin/env python3
"""Check a pull request against docs/pipeline.md: tools/pr-audit.py <PR number>... | --self-test

Reads the PR with `gh` (GH_TOKEN in CI). Exit 1 when a rule fails; each failure says how to fix
or override it. Overrides are labels, so a re-run (labeling re-triggers CI) picks them up.
"""
import fnmatch, json, re, subprocess, sys
from pathlib import Path

BUDGET = 500  # effective changed lines (adds + deletes, see NOT_COUNTED); label `big-diff` to go over
SIZES = [(10, "XS"), (30, "S"), (100, "M"), (500, "L"), (1000, "XL")]  # T3 Code's size buckets, Copper's count:
# tests never count (T3 skips them only in mixed PRs), so a fix never pays for its test.
NOT_COUNTED = ["*.md", "Tests/*", "docs/fixtures/*", "perf/results/*", "release/bitwarden/*",
               "Canvas/canvas.html", "*.resolved", "*.lock", "*-lock.json", "*.png", "*.jpg", "*.svg"]
# How each manifest names a dependency; a name on an added line and no removed line is a new one.
DEP_NAME = {"Package.swift": r'\.package\(\s*(?:name:\s*"[^"]*",\s*)?(?:url|path):\s*"([^"]+)"',
            "Package.resolved": r'"identity"\s*:\s*"([^"]+)"', "package.json": r'^\s*"(@?[\w./-]+)"\s*:\s*"[\^~<>=]*\d',
            "requirements.txt": r"^\s*([A-Za-z0-9_.-]+)", "pyproject.toml": r'^\s*"([A-Za-z0-9_.-]+)\s*[<>=~"]'}
VENDORED = re.compile(r"(^|/)(LICENSE|NOTICE|COPYING)[^/]*$")  # a new licence file = code copied in
HEAD = re.compile(r"(Verification|Verified|Validation|Evidence|Tested|Testing|Tests?|Proof|Measured|Checked|Behaviou?r checks)\b", re.I)
BARE = re.compile(r"\b(all |the )?(unit )?tests? (are |all )?(pass(ed|es|ing)?|green)\b( (on|in) \S+)?|\b(ci|roadrunner|build)( is)? green\b|\bgreen (on|in) \S+", re.I)


def proof(body):
    """The text under the body's Verification heading (or Evidence, Measured, Tests...): a `#` heading's
    section runs to the next heading of its level or higher, a bold one's to the next bold or `#` heading."""
    out, level, fence = [], None, False
    for line in re.sub(r"<!--.*?-->", "", body, flags=re.S).splitlines():
        fence ^= line.lstrip().startswith("```")
        h, b = re.match(r"(#{1,6}) +(.*)", line), re.match(r"\*\*([^*]+)\*\*(.*)", line)
        if not fence and h:
            if HEAD.match(h.group(2)):
                level = len(h.group(1)); continue
            if level and len(h.group(1)) <= level:
                level = None
        elif not fence and b and (level == 7 or level is None):
            level = 7 if HEAD.match(b.group(1)) else None
            if level: out.append(b.group(2))
            continue
        if level:
            out.append(line)
    return "\n".join(out)


def gh(path, *args):
    return subprocess.run(["gh", "api", path, *args], check=True, capture_output=True, text=True).stdout


def check(files, body, labels):
    """files: GitHub's PR files (filename, additions, deletions, patch). Returns (size, failures)."""
    paths = [f["filename"] for f in files]
    lines = lambda f, sign: [l[1:] for l in (f.get("patch") or "").splitlines() if l[:1] == sign and l[:3] != sign * 3]
    names = lambda f, sign, rx: {m.group(1) for m in re.finditer(rx, "\n".join(lines(f, sign)), re.M)}  # joined: .package( spans lines
    fails = []

    size = sum(f["additions"] + f["deletions"] for f in files
               if not any(fnmatch.fnmatch(f["filename"], g) for g in NOT_COUNTED))
    if size > BUDGET and "big-diff" not in labels:
        fails.append(f"{size} changed lines > {BUDGET}: split it into PRs that land on their own, or label `big-diff` and say why in the body")

    deps = [n for f in files if (rx := DEP_NAME.get(f["filename"].rsplit("/", 1)[-1]))
            for n in names(f, "+", rx) - names(f, "-", rx)]
    deps += [f["filename"] for f in files if f.get("status") == "added" and VENDORED.search(f["filename"])]
    if deps and not re.search(r"^Dependency:", body, re.M):
        fails.append(f"{', '.join(deps)} adds a dependency: add a `Dependency: <what, why Foundation/WebKit can't>` line to the body")

    if any(p.startswith("Sources/") for p in paths):
        if len(re.findall(r"\w+", BARE.sub("", proof(body)))) < 2:
            fails.append("no Verification section: say how you checked it and what you saw (a command and its output, "
                         "before/after screenshots for UI); \"tests pass\" is not evidence")

    # shortcut: any added CHANGELOG.md line counts, not only one under Unreleased; check the hunk if agents game it
    logged = any(f["filename"] == "CHANGELOG.md" and f["additions"] for f in files)
    if any(p.startswith("Sources/") for p in paths) and not logged and "no-changelog" not in labels:
        fails.append("Sources/ changed without a CHANGELOG.md line under Unreleased: add one, or label `no-changelog` (internal only)")

    return size, fails


def audit(n, repo):
    pr = json.loads(gh(f"repos/{repo}/pulls/{n}"))
    files = [json.loads(l) for l in gh(f"repos/{repo}/pulls/{n}/files?per_page=100", "--paginate", "--jq", ".[]|tojson").splitlines()]
    size, fails = check(files, pr["body"] or "", {l["name"] for l in pr["labels"]})
    label = next((s for limit, s in SIZES if size < limit), "XXL")
    print(f"#{n} size:{label} ({size} lines): " + ("ok" if not fails else "\n  ✗ " + "\n  ✗ ".join(fails)))
    return not fails


def selftest():
    f = lambda name, add, patch="": {"filename": name, "additions": add, "deletions": 0, "patch": patch}
    src, log, ok = f("Sources/Search/A.swift", 50), f("CHANGELOG.md", 1), "## Verification\n`bench x` before: FAIL, after: ok"
    assert check([src, log], ok, set())[1] == []
    assert len(check([src, log], "", set())[1]) == 1                                  # no proof
    assert len(check([src, log], "## Verification\nAll tests pass.", set())[1]) == 1  # "tests pass" is not proof
    assert check([src, log], "**Evidence** (mac-mini, headless): ok on 3 of 3 runs", set())[1] == []
    assert check([f("docs/x.md", 9)], "", set())[1] == []                             # no Sources/, no proof asked
    assert len(check([src], ok, set())[1]) == 1                                       # no CHANGELOG
    assert check([src], ok, {"no-changelog"})[1] == []
    assert check([src, {"filename": "CHANGELOG.md", "additions": 0, "deletions": 4}], ok, set())[1] != []
    assert len(check([f("Sources/B.swift", 600), log], ok, set())[1]) == 1           # over budget
    assert check([f("Sources/B.swift", 600), log], ok, {"big-diff"})[1] == []
    assert check([f("Tests/SearchTests/BTests.swift", 900)], "", set()) == (0, [])   # tests don't count
    dep = f("Package.swift", 1, '+        .package(url: "https://x/y", from: "1.0"),')
    assert len(check([dep], "", set())[1]) == 1
    assert check([dep], "Dependency: y, because z", set())[1] == []
    assert check([f("Package.swift", 1, '+ exclude: ["a"],')], "", set())[1] == []
    assert len(check([f("Package.swift", 3, '+        .package(\n+            url: "https://x/z",\n+            from: "2.0"),')], "", set())[1]) == 1
    bump = '-    "left-pad": "1.0.0",\n+    "left-pad": "1.0.1",\n+    "build": "swift build",'
    assert check([f("package.json", 2, bump)], "", set())[1] == []                    # a bump or a script is no new dependency
    assert len(check([dict(f("Vendor/X/LICENSE", 1), status="added")], "", set())[1]) == 1  # vendored
    template = Path(__file__).resolve().parent.parent / ".github/pull_request_template.md"  # left as is: no proof
    for body, good in [("## Verification\n### Repro\n`bench foo`: failures=[]", True),
                       ("## Verification\n```\n# run\nok 3/3\n```", True),
                       ("### Measured before and after on mac-mini\nAll tests pass.", False),
                       ("## Verification\nAll tests are green on Roadrunner.", False),
                       ("## Verification\nok\n## Notes\nlong unrelated words here", False),
                       (template.read_text() if template.exists() else "", False)]:
        assert (check([src, log], body, set())[1] == []) == good, body
    print("pr-audit self-test ok")


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        sys.exit(selftest())
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    repo = subprocess.run(["gh", "repo", "view", "--json", "nameWithOwner", "-q", ".nameWithOwner"],
                          check=True, capture_output=True, text=True).stdout.strip()
    sys.exit(0 if all([audit(int(n), repo) for n in sys.argv[1:]]) else 1)
