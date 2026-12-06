# The pipeline: how a change gets into Copper

Every agent (and person) making a change follows these steps. They come from how Theo builds and
ships [T3 Code](https://github.com/pingdotgg/t3code) (its AGENTS.md, CONTRIBUTING.md, PR template
and size checks; his videos "How I code with AI changed a lot", "You're using AI agents wrong",
"Big Pull Requests"), mapped onto what Copper already has. `tools/pr-audit.py` checks the PR.

1. **One problem, one PR.** Fix one problem and include every change that fix needs: Swift, the
   bench verb, tests, docs. Cleanup, refactors and a second fix are their own PRs. Before a PR,
   search the open ones; if one covers it, test that one instead. Product scope and new features
   stay off by default (CONTRIBUTING.md).
2. **Plan only when it's big or unclear.** Say the goal in a sentence or two, read the plan, fix
   the plan rather than forcing bad code forward. Simple, small, no machinery that only looks
   impressive. Don't build what you don't understand.
3. **Work alone, hurt nothing.** Your own worktree off `origin/fork`
   (`git worktree add ../copper-<topic> -b <topic> origin/fork`), removed when done. Never
   restart, quit or drive the Copper someone is using, never open a real profile read-write, never
   `pkill -f`: test in a bench world or headless Copper.
4. **Small.** Fewest files, smallest diff; delete before you add. Over **500 changed lines**
   (tests, Markdown, fixtures and lockfiles don't count) means split it into PRs that each land on
   their own (stack them), or label `big-diff` and say why. No new dependency (a package or copied-in
   code) without a `Dependency: <what, why Foundation/WebKit can't>` line in the body. New code
   goes in `Sources/Search/Fork/`; a line in an upstream file gets its PATCHES.md row.
5. **Show that it works.** The body's **Verification** says how you found it, how you checked it
   and what you saw: the command and its output, `perf/` numbers before and after for speed or
   memory, before/after screenshots for UI (a short video for motion). "Tests pass" is not
   evidence. Walk a user-visible change once in a real Copper as a user would. Keep a new test only if it
   catches a regression people would hit, or guards passwords, data, sync or agent safety;
   "Tests kept: none" is fine.
6. **Review, then fix every finding.** A second agent that didn't write it reviews the diff
   against the problem; anything touching passwords, sign-in, agent tools, extensions or the
   network also gets a security pass (`gitleaks git --pre-commit --staged`, nothing new leaving
   the Mac). Check each finding against the source: fix the real ones, answer the false ones with
   a reason, repeat until the reviewers have nothing left. A changed default, a silenced warning,
   or a change to this file, `tools/pr-audit.py`, `.github/` or `.woodpecker/` needs a human.
7. **Merge, then ship.** Merge when `pr-audit` and Roadrunner's `ci/woodpecker/push/ci` are green
   and you are confident from your own checks. Squash. A user-visible change brings its
   CHANGELOG.md line under Unreleased in the same PR (internal only: label `no-changelog`). End the
   body with the model and harness that did the work. Say "live" only after checking a release.
