# Tabs

`⌃Tab` and `⌃⇧Tab` walk the row (so do `⌘⇧]` and `⌘⇧[` in the **Tabs** menu).
In **Settings › Tabs**, **⌃Tab switches to** chooses whether Control-Tab follows
the next tab in the row or the tabs used most recently. Plain `Tab` never
switches tabs: on a page it is the page's (moving between fields, a site's own
Tab-to-accept, code editors), and in the address field (`⌘L`) it takes the
completion on offer — the text goes in the field with the caret after it, and
nothing opens until Return.

`⌘1` to `⌘8` pick the tab with that number, favourites first and then the rows
as the column or the strip draws them; `⌘9` is always the last tab. The key
counts by its place on the number row, so it works on any layout: on AZERTY,
`⌘&` is `⌘1`, as in Safari and Chrome (`Fork/TabNumber.swift`). The keypad's
digits do the same. `docs/fixtures/tab-keys-e2e.sh` checks Tab, `⌃Tab` and
`⌘1`–`⌘9` headless.

In **Most recent tab** mode, `⌃Tab` walks older tabs and `⌃⇧Tab` walks back
toward newer ones. The list belongs to the current space. It is frozen while
Control is held and committed when Control is released, so two quick presses
flip between the two latest tabs. Holding Control for about 180 ms reveals the
same walk as a small strip over the page; a quick press does not flash it.

Tab renaming keeps its existing Tab behaviour.
Closing a tab removes it from the list, and changing spaces rebuilds the list
from that space's row.

## The ⌘T and ⌘K card

The card's rows come in sections, always in this order: **Open Tabs**,
**History**, then **Bookmarks**, **Canvases** and **Commands** when anything
matches, and **Search** (the Google search for what you typed, then Google's
completions) last. A section only shows while it has rows, under a quiet
heading; within one, rows keep their ranking. With nothing typed, ⌘T shows
**Recent Tabs** and **Recently Closed**.

The first row is highlighted as the card opens and on every keystroke, so
Return takes the best open tab or page you have been to, and searches only
when nothing else answers. An address typed in full — `github.com`,
`localhost:3000`, an `https://` link — leads the card under no heading and
opens on Return. In ⌘T, a query starting with `/` lists commands only.

`Tab` and `⇧Tab` move the highlight to the first row of the next or previous
section, round the end; `↑` and `↓` still walk row by row across sections. The
keyboard stays in the field. `→` at the end of what you typed puts the
highlighted row's address (or a search's words) into the field to edit, which
is what Tab did here before. `./bench newtab TEXT --keys "⇥⇧⇥↓"` and
`./bench summon TEXT --keys …` press these keys in a probe world's card
(`Fork/CardSections.swift`).

### Words the field works out itself

Words go to the engine picked in Settings › General › Search (Google until you
pick DuckDuckGo, Bing, Kagi, Perplexity, Ecosia, Brave Search, or any address
with `%s`), and ⌘T's completions come from that engine. A few things never
reach one (`Fork/SearchEngines.swift`):

- **Sums.** `2*21`, `1920x1080`, `50 * 20%`, `(1+2)^3` lead the card as
  `2*21 = 42`; Return copies the value. A date, a phone number, a version or an
  IP address is not a sum.
- **`.new`.** `doc.new` or `new doc` opens a blank Google Doc; so do `sheet`,
  `slides`, `form`, `cal`, `meet`, `notion`, `linear`, `jira`, `confluence`,
  `gist`, `repo`, `figma`, `figjam`, `word`, `excel` and `powerpoint`.
- **!bangs.** `!w paris` or `paris !w` goes straight to Wikipedia's search,
  from DuckDuckGo's 200 most used bangs (`Fork/BangList.swift`, rebuilt by
  `python3 tools/bangs/refresh.py`); any other bang goes to DuckDuckGo, which
  knows all of them. A bare `!yt` opens the site.
- **Site search.** Tab after a site's bang or address (`yt`, `github.com`,
  `youtube`) puts `!yt ` in the field, so what you type next searches it. With
  anything else Tab jumps sections (⌘T, ⌘K) or takes the ending (⌘L) as before.

None of these asks anyone for completions. `docs/fixtures/omnibox-e2e.sh`
checks all of it headless.

## Links from other apps

A link clicked in Slack, Mail, Forca or a terminal's `open https://…` opens in a new tab
in front of you (or in the blank tab you are on): the browser window at the top of the
stack, skipping Settings and other panels, then one in the Dock, then the first window
brought back if every window is closed. LaunchServices may hand the link to an agent's
headless or test-world Copper instead of yours; that probe passes it on to the main
Copper by pid (docs/headless.md). `.html`, `.webloc` and `.url` files opened with
Copper open their page (`Fork/LinkRelay.swift`).

## Pinned tabs stay loaded

A pinned tab (a favourite, in the grid every space shows) keeps its page loaded from the
moment it is pinned, or from launch, until it is unpinned — except under Settings › Tabs ›
Let big pins sleep (on by default), which lets a pin over 300 MB you haven't looked at for
two hours sleep under its picture while macOS says memory is short — never on the clock
alone, which reloaded Slack and YouTube on nearly every return (`Fork/PinsAwake.swift`).

**Let pinned tabs sleep after 2 hours hidden** (Settings › Tabs, off by default) is the one
way to give that up. On, a pin you haven't looked at for two hours sleeps the way any tab
does and comes back under its last picture — memory short or not — never while it plays
sound, is on a call, holds something typed, sends a download or has its video out. A launch
leaves such a pin asleep under its picture instead of loading it in the background. Off,
everything below holds as written (`PinsHidden` in `Fork/PinsAwake.swift`; the bench
shortens the two hours with `defaults write <domain> pins.sleep.hidden.after -float SECONDS`,
and the sweep's own wait with `sleep.after`).

- **Nothing puts one to sleep.** The idle sweep and memory pressure pass over pins
  (`Browser.awake(because:)` says "pinned"), and `Tab.sleep(picture:)` and `Tab.rest()`
  refuse one whoever calls them — an extension's `chrome.tabs.discard` included. Only
  closing it for good (after Unpin, a canvas deleted, a pin another Mac removed) lets its
  page go.
- **⌘W on a pin steps away from it.** File › Close Tab, the wheel button, Close Tab in ⌘K,
  an agent's or an extension's close: you land on the tab you were on before (an
  ordinary one, never another pin; a blank tab if there is none), and the page is still
  there, loaded, when you come back. Close Other Tabs leaves the pins as they are. Up to
  November 2026, ⌘W put a pin down and let its page go.
- **A launch loads them in the background.** The pins a session brings back, the one on
  screen aside, are loaded once the first page has drawn, one at a time, out of sight (in
  the Room, as Fork/SpaceWarm.swift loads each space's page) — before the other spaces'
  pages, and on battery saver or in a headless run too. A tab pinned while asleep (a
  Saved row put down, a tab brought back asleep) or a pin another Mac sends is loaded the
  same way a moment later.
- **A page whose process went away is loaded again at once.** macOS ends background web
  processes under memory pressure; a pin's page is reloaded in the background as soon as
  WebKit says so, and the trail says `pin-reload host=… n=…` (docs/crashes.md). A page
  that takes its process down as it loads gets three such reloads in ten minutes
  (`PinReloads`); after that the trail says `pin-reload-stop` and the pin waits to be
  reloaded when you come back to it, as any other tab does.

Unpinned, a tab is an ordinary tab again and sleeps by the ordinary rules.

`./bench pins` lists every pin — loaded or not, its web process, its reloads in the last
ten minutes; in a test world `./bench pins kill ID` ends a tab's web process as macOS
does, and `pins close ID` / `pins others ID` are ⌘W and Close Other Tabs.
`docs/fixtures/pins-awake-e2e.py` runs all of the above in a fresh headless world.

## Heavy pages that stay loaded

The page on screen and the pins seldom sleep, so Copper has a heavy one (500 MB on a 16 GB
Mac) give back what it only cached: decoded pictures, compiled scripts, garbage not yet
collected. The page runs on where it was, with no reload, and Back still finds the page
before it as it was. It happens when the page has grown by half that again since the last
time, at most every ten minutes, and not while it loads, is on a call or being shared, or
you are typing or scrolling. `./bench sleep ID trim` does it now; `defaults write <domain>
memory.trim -bool false` turns it off (`Fork/Trim.swift`).

What the page itself holds a trim can't have. So when a window has been out of sight for the
half hour (behind another app, hidden, minimised), a heavy page on it sleeps too, and is
loaded again under its picture as the window comes back into sight. Never a pin, a split, a
page in full screen or with its inspector open, nor for any of the reasons a tab in the
background stays awake; sound or an agent's work starts the half hour over. As in
the background, an upload or an answer still streaming in does not keep a page awake
(`Fork/Unseen.swift`).

## Coming back to a sleeping tab

A tab that went to sleep shows its last picture the instant it is picked — drawn at
the size it was taken, from the page's top-left corner, on the page's own background
colour, inside the stage as it is now (the picture never sizes the stage, so the
sidebar never moves) — and the picture comes down once the rebuilt page has painted.
The rebuilt page loads once its view is in the window (with one bounded fallback for
an offscreen view); putting the tab back to sleep or sending it elsewhere cancels that
restore's delayed work.
