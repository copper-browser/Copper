# The pipeline: how a change gets into Copper

Every agent (and person) making a change follows these seven steps. They come from Cole Medin's
software factory ([videos](https://www.youtube.com/watch?v=GQatuTWSRqY),
[rules](https://github.com/coleam00/dark-factory-experiment/blob/main/FACTORY_RULES.md),
[factory](https://github.com/coleam00/ai-software-factory)), cut down to what Copper already has.
`tools/pr-audit.py` checks steps 3, 4 and 7 on every pull request.

1. **One ask, one PR.** Start from an issue or a clear ask, and write down how you will know it
   works before writing code. Work the ask names, nothing else: no drive-by refactors, no
   "while I'm here". A new feature is off by default (CONTRIBUTING.md).
2. **Work alone.** Your own worktree off `origin/fork`
   (`git worktree add ../copper-<topic> -b <topic> origin/fork`), never a shared checkout. Never
   restart or drive the Copper someone is using without asking; test in a bench or headless one.
3. **Smallest diff.** Delete before you add; reuse what is there. At most **500 changed lines**
   (Markdown, test fixtures, lockfiles and the vendored Bitwarden and canvas builds don't count). Bigger: split it into stacked
   PRs, or label `big-diff` and say in the body why it can't split. No new dependency (a package
   or vendored code) without a `Dependency: <what, why Foundation/WebKit can't>` line in the body.
   New code goes in `Sources/Search/Fork/`; a line in an upstream file gets its PATCHES.md row.
4. **Prove it.** Non-trivial logic (40+ lines under `Sources/`) comes with a test
   (`swift test --filter X`), a `./bench` verb or a `perf/` run; a bug fix with a test that failed
   before it. A speed or memory claim has before/after numbers from `perf/`. Never change a test
   to make it pass; if the test is wrong, say so in the body.
5. **A second agent reviews.** Someone who didn't write it reads the ask, the diff and the
   evidence, not your plan, and answers: does it do the ask, is anything broken, is every line
   needed. Anything touching passwords, sign-in, agent tools (`Fork/MCP/`), extensions or the
   network also gets a security pass: no secrets (`gitleaks git --pre-commit --staged`), nothing
   new leaving the Mac, no weaker checks.
6. **Merge gates.** `pr-audit` green, Roadrunner `ci/woodpecker/push/ci` green (build + every
   test on the Mac), review with no blocking findings. Squash merge. Two fix rounds and still
   red: stop and ask a human instead of a third.
7. **Ship it.** User-visible change: its CHANGELOG.md line under Unreleased in the same PR, ending
   with the test command (internal only: label `no-changelog`). Releases follow
   docs/releasing.md. Say "live" only after checking it in a real Copper.

**The perimeter.** An agent never edits this file, `tools/pr-audit.py`, `.github/`,
`.woodpecker/` or `release/` to get its own change through. Changing the rules is its own PR,
approved by a human.
