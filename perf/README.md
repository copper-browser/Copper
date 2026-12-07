# perf — timing Copper the same way before and after a change

Everything here drives a **probe world** (`SEARCH_PROBE=perf SEARCH_MEASURE=1`, "Copper (perf)") through its bench socket, so the browser you use is never touched. `perf.py seed perf` copies the installed Copper's session, history, groups, bookmarks, icons, themes and canvases into that world (read only; never cookies, passwords, Bitwarden or agent keys) and points the restored tab at a local page, so a launch measures the browser rather than a site's servers.

What it reads is `./bench pace` (`Sources/Search/Fork/Pace.swift`):

- **marks**, ms since the kernel started the process: `init`, `window` (root view on screen), `bench`, and the first page's `page.ask` (navigation policy asked, the request about to go out), `page.commit`, `page.paint` (WebKit's first visually non-empty layout) and `page.finish`; `settled` once the launch has let the deferred work go (`Fork/Launch.swift`).
- **the main thread** since `./bench pace reset`: `busy` (summed run-loop passes), `longest`, every pass over 16 ms; `launchSlow`/`launchBusy` for the first 20 s.

## Run it

On the Mac, from a build of the branch (`./build.sh`) and a build of what it is compared with:

```sh
perf/suite.sh base  /path/to/base/build/Copper.app
perf/suite.sh new   build/Copper.app
python3 perf/compare.py base new

# launches only, alternating builds so both see the same machine; FG=1 opens them in front
FG=1 python3 perf/perf.py ablaunch perf base=/path/to/base/Copper.app new=build/Copper.app 6 > ab.txt
python3 perf/abreport.py ab.txt
```

`rawload.swift` is the control: a bare `WKWebView` opening one URL N times in fresh views (`--fresh` clears its store first), printing the same Navigation Timing numbers. Wrap it in an `.app` and start it with `open -W -n -g RawLoad.app --stdout out.txt --args URL N` so it gets a window server. If Copper is far behind it on the same page, the difference is Copper's.

Keep builds and measurements apart — a `swift build` running beside a measurement made bare WebKit look 3× slower. Background launches (`open -g`, the default) put the window behind whatever is in front, where WebKit treats the page as hidden; compare launch times from `FG=1` runs.

## What it found (October 2026, M5 Max, a copy of a real 6-space, 264-tab session)

Medians, `origin/fork` 7c2038f + `Pace` against the perf branch, same suite, back to back:

| | before | after |
|---|---|---|
| restored page painted, foreground launch (local page) | 459 ms | 423 ms |
| main-thread time, first 20 s of a launch | 450 ms | 353–367 ms |
| first switches after launch landing on a page still loading | 5 of 6 | 1 of 6 (a site that never stops loading) |
| ⌘R, first paint — lightspeed.exowatt.com (over the VPN; noisy) | 488 ms (342–1302) | 255 ms (180–668) |
| ⌘R, first paint — GitHub repository page | 672 ms (244–1720) | 341 ms (163–456) |
| main-thread time during one page load (⌘T → address → Return) | 456–511 ms | 407–448 ms |

Restored tabs (`perf.py seed` with `PERF_ACTIVE=URL`, the tab's own Navigation Timing, 4 launches each, base vs the cache-first branch): lightspeed.exowatt.com document 447–691 ms from the network → 4–6 ms from the cache, first paint 767–1141 → 113–163 ms; GitHub repository page document 739–1255 → 10–12 ms, first paint 719–1332 → 212–259 ms.

An animated space froze every launch for 5–6 s on 13 October (base, branch and the installed release alike): `sample` put the main thread in `WebPageProxy::maybeInitializeSandboxExtensionHandle` → `_sandbox_extension_issue` for the backdrop's file URL. With the scene served from `copper-scene://`, no launch pass over 200 ms after the first.

Where a launch's time goes now (warm, ms from process start): AppKit and SwiftUI up to `Browser.init` ~75, WebKit's first use and the files ~45, the restore of 264 tabs ~45, the first web view built and its process launched ~60, the scene to the first body ~60, the first layout ~55, the first frame committed ~45. The restored page's request waits for the end of that first run-loop pass (`page.ask`), because WebKit asks the navigation delegate on the main thread.

A space switch costs ~100 ms of main-thread time, nearly all SwiftUI making the ~44 new rows of the column it lands on (row bodies themselves are cheap; the 158-row space costs ~10 ms more to lay out than a 12-row one). The menu bar's rebuilds were ~1 ms.

## Next, if more is wanted

- Keep each visited space's column mounted and switch which one shows, instead of building its rows on every switch.
- Answer WebKit's first navigation policy before the first frame (the restored page's request goes out when the launch's first run-loop pass ends, ~350 ms).
- Read favicons for tabs not in the current space after the launch rather than during the restore.

## YouTube and Slack, three ways (December 2026)

`perf/sites.py run WORLD` times YouTube and Slack until each is usable (the site's own marker on the page, not just a paint): a new tab, back to its pin with the page loaded, back to it after it was left "two hours" with memory to spare (`left`, must not reload), and after macOS said memory is short (`short`). `sites.py cold APP WORLD` launches onto each. `webkitbase.swift` is the control: a bare WKWebView (Safari's engine) parked off screen the way headless Copper is.

```sh
python3 perf.py seed abw && open -n -g -a build/Copper.app --env SEARCH_PROBE=abw --env SEARCH_MEASURE=1 --env SEARCH_HEADLESS=1 --env SEARCH_MCP_PORT=4198
python3 perf/sites.py run abw 3
```

Collin's laptop, 2026-12-01, 1.0.20261201.127 → this branch (medians, a copy of his session, signed out): YouTube in a new tab 1,736 → 1,236 ms (bare WebKit 1,080); back to the YouTube pin after it was left 1,108 ms (a full reload, every time) → 42 ms. Two causes: big pins dozed on a two-hour clock whatever the Mac's memory (Fork/PinsAwake.swift, now only while memory is short), and the block lists' ~33,000 element-hiding rules were weighed again for every image, font and stylesheet a page loads (now documents only, tools/shield/refresh.py `document_only`; with a site's blocking paused the same load is ~780 ms). Signed in, in his own Copper, Slack takes ~4 s to load from scratch: what each return to a dozed Slack pin cost.

## Many tabs: 500 tabs over 12 spaces (December 2026)

`perf/manytabs.py` builds a world nobody's real session has to be copied for: 500 tabs over 12 spaces of uneven size (120 down to 10), 60% of each kept in Saved and most of those in two or three folders with sub-folders, 8 pins (YouTube, Slack, X, Gmail, GitHub, Calendar, Notion, Figma) and 50,000 places of history, all from a fixed seed. The tabs are real heavy sites (asleep until shown), so a tab woken loads from the network. One command times a build against another, alternating ABBA, and prints the table:

```sh
python3 perf/manytabs.py run OUT 10 base=/path/to/base/Copper.app new=build/Copper.app   # ~3.5 min a session
python3 perf/manytabs.py report OUT                                                       # the table again
```

Each session seeds the world afresh, launches, waits 30 s, then: idle CPU (30 s) and the whole family's memory, every space in turn twice (first visit, back again), ten tabs of the biggest space twice (asleep, awake), ⌘F on a 3 MB page typed a letter at a time (a word that's there and one that isn't), and ⌘K and ⌘T typed a letter at a time, plus the offers' own computation (`bench bar`). Numbers are `bench pace` main-thread time from just before the action to a second after (0.3 s for keys). It keeps the display awake (`caffeinate -d -u`): with the display asleep the window stops updating and every number reads 0.

Mac mini M6, `origin/fork` eefe6817, 10 sessions (medians):

| | main thread |
|---|---|
| launch to window / restored page painted | 269 ms / 1,256 ms (from process start) |
| main thread, first 20 s | 469 ms |
| idle after 1 min: whole family, CPU | 1,566 MB, 0.8% |
| whole family after every space and 20 tabs | 4,133 MB |
| space switch, first visit (n=110) | 294 ms (125–841) |
| space switch, back again (n=130) | 196 ms (123–330) |
| tab switch, asleep / awake (n=100) | 184 ms / 53 ms |
| ⌘F open / per letter | 46 ms / 13 ms |
| ⌘K open / per letter (offers computed: 5 ms) | 63 ms / 28 ms |
| ⌘T open / per letter | 57 ms / 39 ms |

Space switches were the biggest cost, and most of a switch was the column building the rows of the space it lands on; each visited space now keeps its rows (#281: back again 196 → 148 ms, lower in 10 of 10 rounds; an asleep tab's wake costs ~16 ms more with 11 columns kept). In a tab switch the largest share Copper owns was history: the History menu re-read all 50,000 places for its eight lines on every page load, and saving history sorted them on the main thread (#283: asleep tab switch 184 → 173 ms, lower in 9 of 10 rounds). WebKit's wait for a page's frame when its view comes back into the window (`waitForDidUpdateActivityState`) was ~3 ms a switch on a quiet Mac and ~27 ms on a loaded one; turning it off measured −7% on a switch back, inside the noise, so it stays.

With three arms the middle one is always launched second, and launch numbers follow the position (a 2-arm run shows the same launch for builds that don't touch it): compare launches two arms at a time.

Not compared: Safari and Arc. Arc isn't on the mini and the mini's Safari is a live profile a 500-tab session would overwrite; none of these numbers can be read from outside another browser anyway (main-thread time is Copper's own `bench pace`).

## The Wikipedia game: what Jev sees (October 2026)

`perf/wikigame.py` plays ten Wikipedia games (start article → target article, links only, no search) through `jev_run` on a running Copper, one arm per way of seeing the page — `off` (the element table and visible text, the original loop), `screenshot` (plus a JPEG of the viewport in the state), `marks` (the JPEG with every element's index drawn on it) and `box` (the JPEG, and Jev 1.14's Box question pointing at the target instead of an indexed choice) — alternating arms within each game. It reads the world's `agent.json` for the port and token, opens a tab of its own per run and closes it after, and writes one JSON line per run plus a Markdown table of per-arm pass rates, medians and token counts.

```sh
# the installed Copper (Jev mode on, a Jev key set)
python3 perf/wikigame.py --arms off,screenshot,marks,box:jev-1.14.0 --rounds 2
# a build of the branch, headless in its own world on another port
SEARCH_HEADLESS=1 SEARCH_MCP_PORT=4124 build/Copper.app/Contents/MacOS/Copper --headless &
python3 perf/wikigame.py --world "Copper (dev)" --port 4124 --games 1-5 --arms off,off:jev-1.14.0,marks
python3 perf/wikigame.py --summary perf/results/wikigame.jsonl
```

A pass is Jev's DONE on the target article with no TYPE_TEXT along the way. `wall_ms` is `jev_run`'s own clock (first decision to the end, loading included; the initial navigation is outside it), `jev_ms` and tokens are Jev's, summed over the steps. Pictures are a TypeSafe preview (`TypeSafe-Danger-Zone-Images`), so numbers will move as their models do.

### What it found (2026-10-16, a headless dev build on an M6 Mac, 120 runs)

| Arm | Model | Pass | Median wall (passes) | Jev ms / decision p50 | Tokens / decision |
|---|---|---:|---:|---:|---:|
| `off` | jev-1.13.0 | 17/20 | 1,978 ms | 193 | 5,659 |
| `off` | jev-1.14.0 | 18/20 | 2,072 ms | 170 | 5,502 |
| `screenshot` | jev-1.13.0 | 17/20 | 2,609 ms | 352 | 7,796 |
| `marks` | jev-1.13.0 | 18/20 | 2,825 ms | 400 | 7,757 |
| `marks` | jev-1.14.0 | 16/20 | 3,068 ms | 340 | 7,832 |
| `box` | jev-1.14.0 | 14/20 | 3,288 ms | 321 | 5,134 |

Text only is the fastest and as reliable as any picture mode; a picture costs about 2,200 tokens and 160–210 ms more per decision; every box landed on an element (22/22) but the box arm ended BLOCKED most often and was slowest. Full read: `docs/plans/2026-10-16-jev-vision.md`; runs: `perf/results/wikigame.jsonl`.

## The UI bench: the fastest way to run Jev (October 2026)

`perf/uibench.py` drives a made-up admin app (`perf/uibench/app.html`, served by `perf/uibench/server.py` on :8777) through `jev_run`: sign in, settings, a modal with a custom listbox, a wizard, a table of identical buttons, icon-only buttons, and two click drills for actions per minute. The app's own server records what happened, so a pass is the app's verdict. Arms are named presets of `strategy` / `vision` / `model` (see the file); `default` sends nothing, so it measures whatever this Copper ships.

```sh
python3 perf/uibench/server.py &
python3 perf/uibench.py --world "Copper (dev)" --port 4124 --arms classic,turbo,hybrid,default --rounds 3
python3 perf/uibench.py --summary perf/results/uibench-hybrid.jsonl
```

The shipped default (Fast mode + Auto vision) passed 24/24 at 1.9 s a task median and ~145 actions a minute; the original loop passed 15/24 at 4.3 s and ~93. Text-only turbo is fastest where every control has a name and fails where none does; the numbered picture fixes that for ~0.6 s a task, so Auto sends it only on ambiguous reads. Full table: `docs/plans/2026-10-16-jev-vision.md`.

## Scrolling (December 2026)

`perf/scrollfps/` times a scroll of the page and of the column. `make.sh` saves a long Wikipedia article and a GitHub page with `rec.js` added (every rAF while the page scrolls, posted to `serve.py` on :8796), `measure.sh DIR WORLD LABEL` launches a build in a probe world, scrolls with `bench wheel` (in-app trackpad events at 60 Hz) and prints `bench scrollfps` (the main thread's display-link pacing), `bench pace` (main-thread busy time, longest pass) and the page's rAF spread (`stats.py`). `sui.sh` records Instruments' SwiftUI template over two flicks and lists the views whose bodies ran; `gpu.sh` is powermetrics' GPU residency and WindowServer CPU while cua-driver scrolls any app (Safari too). `post.swift` posts a real two-finger flick with momentum into the window server, for a Mac whose ssh may post events (Accessibility).

Mac mini M6, 60 Hz, a copy of a real 214-tab session (an animated space), `origin/fork` against the fix:

| | before | after |
|---|---|---|
| view bodies run in a 3 s page scroll (SwiftUI trace) | 15,578 (each tab view twice a frame) | 278 |
| main thread during six page flicks | 2.3 s busy, longest pass 12 ms | 0.7 s, 6 ms |
| two microphone watches from one page, 2 s | 32,513 answers, main thread 100% busy, 33 ms passes | 0 answers, 6 ms busy |
| page rAF (p50 / p95 / dropped) | 17 / 17–18 ms / 0% | 17 / 18 ms / 0% |

Safari on the same page (cua-driver wheel notches for both): rAF 17 / 17–18 ms, 0% after the first flick, GPU 7.8% against Copper's 7.1%. Not measured here: 120 Hz (WebKit runs rAF at 60 on a ProMotion screen in Safari and Copper alike, so the scrolling thread's frames need Instruments' Animation Hitches on a Mac with the screen unlocked). The column costs ~1/3 of the main thread while it scrolls (60 loose rows, longest pass 9–10 ms, over a 120 Hz frame's 8.3 ms) and no view body runs: it is SwiftUI laying out and hit-testing the whole non-lazy row stack each frame — the next thing to take on.

## The column (December 2026)

`perf/scrollfps/side.sh DIR WORLD LABEL [RUNS]` scrolls only the column (`bench wheel --at 120,600`, four 3,000 pt flicks a run) and prints the main thread's busy time, its longest pass and the passes over 4 and 8.3 ms (`bench pace` log). `PROFILE=OUT` records a Time Profiler trace of the first run.

The cause: a SwiftUI `ScrollView` tells SwiftUI on every frame that its content moved, and SwiftUI works out every row's transform, hit region, hover and geometry reading again (no bodies run). Every wheel event's hit test made it do that once more. Cutting things from the rows didn't fix it: with no hover, gestures, menus, popovers or geometry readers it was 2.4 s, with bare `Text` rows 1.7 s, and a plain `ScrollView` of 60 `Text` rows is 1.06 s with ~4 ms passes (200 rows: 1.35 s, 5 ms). A `LazyVStack` was worse (2.4 s, 10–15 ms passes making rows), and `.geometryGroup()` made no difference. So the rows now live in their own hosting view inside an NSScrollView (`Fork/SideScroll.swift`). A scroll step moves the clip view. What the step asks of SwiftUI (AppKit's geometry-in-window note, which becomes a constraints and a layout pass, which in turn re-lays out the window's root) is held until the column has stood still for 0.1 s, or until anything but a wheel is hit-tested there. A wheel's hit test stops at the scroll view.

Mac mini, 60 Hz, `side.sh`, the median of three runs:

| | 60 loose tabs: busy / longest / >4 ms / >8.3 ms | 200 loose tabs |
|---|---|---|
| perf/scroll-smooth | 2,772 ms / 11.1 ms / 449 / 2 | 2,618 ms / 10.7 ms / 476 / 7 |
| this branch | 556 ms / 2.4 ms / 0 / 0 | 593 ms / 8.7 ms / 4 / 1 |

Drag and drop, the same five real-mouse drags (`bench sections drag`, a seeded world) on both builds: reorder in Today, Today into Saved (into the Work folder), Saved down into Today, a row into a folder, a row up onto the favourites (a pin). Same targets and results. In one case (a −150 pt drag that ends on the line between a folder's last row and the end of Saved), the result fell on the other side of that line. That's a 0.44 pt difference: the base's scroll sat at a fractional offset. Rows report the same window frames on both builds (within that 0.44 pt). Scroll-to-selected lands on the same offsets (1,501 and 40). A space swipe there and back works, and a click right after a scroll lands on the row under it.

The 200-tab column's few long passes are the one catch-up pass 0.1 s after each flick stops (four flicks, four passes), not frames of the scroll. The cost: the live pill no longer glides between a favourite and a row (they are two hosting views now); it fades across. Between rows it still glides.
