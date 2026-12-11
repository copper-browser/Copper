# Crashes — every one kept, on this Mac, readable

*When Copper crashes, macOS writes a report to `~/Library/Logs/DiagnosticReports` that nothing
used to read. Copper now takes its own reports in at the next launch, keeps them with a summary
and what it was doing just before, and shows them in a terminal, to an agent, and in Settings.
Copper sends nothing anywhere; Report This Crash only opens a filled-in GitHub issue for you to
submit. Implementation: `Sources/Search/Fork/Crashes.swift` (ingest),
`CrashesRead.swift` (CLI, tool, symbols), `CrashesUI.swift` (Settings), `CrashReportLink.swift`
(the issue), `Breadcrumbs.swift` (the trail).*

## Where it lives

Everything is in the world's data folder (`Store.folder` — so a test world keeps its own):

| | |
|---|---|
| `crashes/` | a copy of each `Copper-*.ips` / `ExcUserFault_Copper-*.ips`, and `crashes.json`, the index |
| `logs/trail.log` | the breadcrumbs; `trail.previous.log` is the one before (rotated at ~1.5 MB) |
| `dsyms/<version>/` | where a release's dSYM goes for `--symbolicate` (nothing puts one there for you) |

The index keeps the newest 50: when, version and build, macOS, exception / signal / codes, how
it ended, the crashed thread's top 20 frames as the report has them, the app binary's UUID and
load address, and that run's breadcrumbs up to the crash. A report it can't parse is still
copied and gets a minimal entry. Upstream's `crash.log` (uncaught Objective-C exceptions,
`Links.watchForTrouble`) is folded in at the same time and removed — an exception whose abort
also has a report becomes that report's reason.

Ingest runs once per launch, on a utility queue three seconds after the window — never on the
main thread, never a dialog.

## The trail

One line per event, written straight through (`O_APPEND`, no buffer), from any thread:

```
2026-10-07T04:13:40.123Z 5511 launch version=1.0.20261007.31 build=202610070207 macos=27.0.0 headless=no world=main
2026-10-07T04:13:41.002Z 5511 tool name=browser_click tab=1a2b3c4d ms=212 result=ok
2026-10-07T04:13:44.870Z 5511 tool name=browser_evaluate tab=1a2b3c4d ms=31 result=error class=Failure
2026-10-07T04:14:40.000Z 5511 pulse mem=812MB tabs=14 views=6 fds=143 limit=4864 pipes=2
2026-10-07T04:15:02.311Z 5511 webcontent-gone host=example.com front=no
2026-10-07T04:15:09.874Z 5511 webcontent-loop host=example.com
2026-10-07T04:20:31.402Z 5511 webcontent-gone host=mail.google.com front=no
2026-10-07T04:20:31.402Z 5511 pin-reload host=mail.google.com n=1
2026-10-07T05:01:10.004Z 5511 quit
```

Metadata only: tool names, a tab's short id, durations, ok or the error's type (never its
message), a host (never a path or query), the memory footprint and tab / web-view counts once a
minute. Never page content, form values, typed text, cookies or a tool's arguments.

The pulse also says what the process holds open: `fds` (every descriptor), `limit` (how many it
may have, 4,864 on most Macs) and `pipes` (`Fork/Descriptors.swift`). A count that only climbs
is a leak, hours before it bites: at the limit nothing new opens, so the agent port resets
every connection and files stop being written. At three quarters of the limit the trail gets an
`fd-pressure fds=… limit=… pipes=… swept=N` line (`swept`: native messaging hosts that ended a
pulse ago, were never finished, and were closed there and then), and `copper` reads the last pulse to say *Copper is out of file
handles* instead of *Copper isn't running*. `docs/fixtures/fd-leak-e2e.py` holds the count flat
over 500 CLI calls and 400 native hosts.

`webcontent-loop` is a tab on screen whose page took its process down three times in half a
minute: Copper stopped loading it again and shows *This page keeps closing as it loads.* with
Try again. macOS's own log says why the process went (`log show --predicate 'process ==
"Copper" AND eventMessage CONTAINS "invalid message"'` for one WebKit refused).

The iCloud Passwords Chrome extension (`pejdijmoenmkgeppbflobdenhhabjlaj`) was one such page
killer on passkey sign-ins, and its Apple helper can't launch under Copper anyway, so Copper keeps
it off (`Fork/ExtensionCompatibility.swift`): switched off at launch with the reason in Settings ›
Extensions › Details, its files and data kept, and refused on enable, reload, store install, Move
in and Load Unpacked (an unpacked copy is known by its manifest `key`, not its name). Checked by
`swift test --filter onlyIncompatibleExtensionsAreBlocked` and, in a headless world with inert
synthetic copies, `docs/fixtures/extension-compatibility-e2e.sh`.

`pin-reload` is a pinned tab whose page's process went while it was out of sight, loaded again
in the background at once (`n` is how many times in the last ten minutes); `pin-reload-stop` is
the fourth inside ten minutes, not reloaded — the pin waits to be reloaded when you come back to
it, as any other tab does (docs/tabs.md, *Pinned tabs never unload*).

A launch line with no `quit` after it is a run that died. If macOS left no report for it —
jetsam, `kill -9`, a force quit, power loss — it gets an entry of its own ("quit unexpectedly,
no report"), which its report replaces if one turns up later.

## Reading it

```sh
copper crashes                       # newest first: time, version, what, first frame in Copper
copper crashes show 1                # one in full: ending, frames, breadcrumbs
copper crashes show 1 --symbolicate  # Copper's frames by name, from a matching dSYM
copper crashes path                  # the folder
copper --json crashes [show N]       # the same as JSON
```

It reads the data folder itself, so it works with Copper down. Agents get the same from the
`browser_crashes` tool (`index: N` for one in full). Settings › Copper › About shows *Last
crash: <when>, <what>* with Reveal in Finder, Copy Report and Report This Crash — only when there
has been one.

## Reporting one

Opt-in, one crash at a time, never automatic. **Report This Crash** opens a new issue on
github.com/copper-browser/Copper in a Copper tab (as Help › Send Feedback… does), with the title
*Crash: <what> (Copper <version>)* and a body of the version, the macOS, a blank *What were you
doing when it crashed?* and the same summary Copy Report copies. Nothing leaves the Mac until you
press Submit there, and you can edit or delete any of it first; the issue is public.

Before it goes in the address the summary loses what a public page shouldn't show: every site name
in the breadcrumbs (`host=mail.google.com` → `host=[site]`, any `key=domain` value) and the home
folder (`/Users/you/…` → `~/…`). The frames' column padding is squeezed to two spaces, and the
address is cut to 3,800 characters (`CrashReportLink.limit`): signed out, GitHub passes the
address through its login page, which drops one past about 3,900 encoded characters (signed in,
it refuses about 8 KB with a 414; measured 2026-12-03). The oldest breadcrumbs
go first (*… N older left out*), and if the rest is still too long, its end, with *cut to fit* and
a pointer to Copy Report, which always copies all of it (unredacted, for pasting by hand).
Everything is percent-encoded but RFC 3986's unreserved characters, so a `+`, `&`, `=` or `#` in a
reason stays text. `swift test --filter CrashReportLinkTests`; `./bench --world <w> about
crash-report` returns the issue the button would open (url, length, title, body).

## Symbols

Release builds ship stripped, so Copper's own frames are bare offsets. The release workflow
attaches `copper-<version>-macos-arm64.dSYM.zip` to each release (from the first release made
with this change on — earlier ones kept none), and `copper-<version>-macos-x86_64.dSYM.zip` for the
Intel build from the first release that had one; `--symbolicate` names the one for the crashed
binary's CPU. `--symbolicate` looks for a dSYM whose UUID is
the crashed binary's in `dsyms/<version>/`, beside the app (`build/Copper.app.dSYM` for a
worktree build) and in `./build/`, and runs `atos` with the load address from the report.
Without one it prints the asset's URL and the `ditto` line that puts it in place; it never
downloads anything.
