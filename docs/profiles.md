# Profiles

A profile is Copper as if freshly installed for every site. It has its own cookies, site
data, sign-ins, saved passwords and history. It keeps the same spaces, tabs, settings and
Copper Cloud sign-in as every other profile.

Make one and Gmail, GitHub and every other site ask you to sign in. You can make as many
profiles as you like. Switching is something you choose to do, in Settings. Copper restarts
in the profile you pick, with the same tabs where they were.

This is a different thing from a **space profile** ([spaces.md](spaces.md#profiles)). A space
profile is a cookie jar that one space wears, inside whichever profile Copper runs in. A
space profile called "Work" in Main and one called "Work" in Personal never share a cookie.

## Using it

- **Settings › Profiles** (⌘, then Profiles, first under *Data & privacy*) lists Main and
  every profile you made. From there you can:
  - make a new one with **New Profile…**, then a name, then **Create and Switch**;
  - **Switch** to a profile;
  - **Rename** a profile, Main included;
  - **Delete…** a profile that is not Main and is not the one running.

  Switching and deleting each ask first. The page also says what is a profile's own and what
  is the same everywhere.
- **Copper › Profile ›** lists the profiles, with a check beside the one running; choosing
  another asks to switch. It also has **New Profile…** and **Manage Profiles…**.
- **⌘K** has **Profiles…**, **New Profile…** and **Switch to Profile · <name>** for each
  profile that isn't running. Switching from there asks first, too.
- **Which one you are in.** Outside Main, the profile's name shows as a small tag at the foot
  of the sidebar, or in the toolbar when the sidebar is hidden. In Main, nothing shows.

Names are trimmed, must not be empty, and can be up to 40 characters. Two profiles can't
share a name, in any case, and that includes Main's name.

## What is whose

| Kept per profile | Shared by every profile |
|---|---|
| Cookies, local storage, IndexedDB, caches and service workers (the WebKit website store) | Spaces, tabs, pins, groups, folders, split views (`session.json`, `windows.json`, `groups.json`) |
| Each space profile's jar (salted with the profile) | Bookmarks (`bookmarks.json`) |
| Extensions' storage (the extension controller's store and the add-on slots' store) | Every setting (`UserDefaults`), themes, Shield and its lists |
| Saved passwords (`Copper [<id>]` keychain items, in a security domain of their own) | Extensions installed and their files (`Extensions/`), add-ons (`addons/`) |
| Passkeys and two-step codes (services with ` [<id>]` added) | Copper Cloud sign-in and device (`cloud.json`), and the sync state of spaces, settings, bookmarks and tabs |
| History (`history.json`) and the downloads list (`downloads.json`) | Agents, MCP and Intelligence (`agent.json`, `mcp.json`, `intelligence.json`, `claude.json`), the canvas, easels |
| Pictures of pages (`covers/`), what Clean Up removed (`cleaned.json`), the agent's chat (`chat.json`) | Icons (`icons/`), secrets, models, updates, logs, crash reports |
| Bitwarden's and 1Password's sign-ins (`bitwarden/`, `1password/`, the `onepassword.*` keys) | The keychain items for the shared folder, the GitHub token and the sync key |
| The probe keychain of a test world (`probe-keychain.json`, `probe-codes.json`) | |

`BrowserProfiles.perProfile` and `BrowserProfiles.shared` list every file in the world's
folder, each on one side. A unit test checks that no name is on both sides.

**Sync.** History syncs with Copper Cloud and iCloud in Main only. The other profiles
neither push nor pull history: a profile's history stays on this Mac. Everything else syncs
the way it always has. Spaces, settings, bookmarks and tabs are shared, so they sync from
whichever profile is running.

## How it works

`Fork/BrowserProfiles.swift`. The UI is in `Fork/BrowserProfilesUI.swift`, and the bench and
CLI are in `Fork/BrowserProfilesBench.swift`.

- **The registry.** The world's folder holds `profiles.json`. It records which profile the next
  launch runs in, every profile (its id, name and when it was made), and Main's name if you
  renamed it. Copper reads it once, at launch, before any store, label or file is used.
  The whole process then runs in that profile (`BrowserProfiles.activeID`, which is nil for
  Main). If the registry won't read, Copper sets it aside as
  `profiles.unreadable-<time>.json`. It rebuilds the list from the folders under
  `Profiles/`, starts in Main, and never loses a profile's data.
- **Main is unchanged.** In Main, every identifier is exactly what Copper used before
  profiles existed: WebKit store ids, keychain labels, services, security domains, file paths
  and defaults keys. Nothing moves and nothing migrates. Golden-value unit tests pin this.
- **Another profile salts each identifier with its UUID.**
  - **WebKit stores:** `B000000k-0000-4000-8000-<tag>`, where `<tag>` is 48 bits of FNV-1a
    over the world and the id. Space jars are `B<name>-EE00/EE01-4000-8000-<tag>`. Main's
    ids (C0FFEE…, 5E4C…, AD0A…, WebKit's default) are never of that form. That is how
    `BrowserProfiles.owns` can tell which stores belong to a profile.
  - **Keychain:** the label `Copper [<id>]`, and the services `… [<id>]`. The security domain
    is `copper-profile/<id>`, so an item can never be Main's for the same site and account.
    The keychain sweep (`CopperKeychain`) runs in Main only.
  - **Files:** the files go in `Profiles/<id>/` inside the world's folder. The defaults keys
    are `profile.<id>.<key>`.
- **Switching.** Copper writes the session and the registry, then starts a small waiter
  (`/bin/sh`). The waiter waits until this process has quit, then opens the same app again
  with `open -n`. It keeps the test world, the agent port and headless mode. The waiter
  tries three times and logs what it did in `logs/profiles.log`. A launchd-run Copper
  (headless.md) is restarted by its job instead.

  The tabs come back the same, and each one loads its address fresh in the new profile's
  stores. A tab's back/forward list never crosses a launch. Pictures of pages are the
  profile's own. The session guard never lets an empty tab list overwrite a good one.
- **Deleting.** Deleting is refused for Main and for the profile running. Otherwise it
  removes, in order:
  - every WebKit store the profile owns;
  - its extensions' storage;
  - its keychain items (by label and service);
  - its `Profiles/<id>/` folder;
  - its line in the registry.

  If any step fails, the profile stays listed and the error says which step.

## Automation

```sh
copper profile list                  # or: copper profiles
copper profile new Personal          # makes it and restarts in it (--stay to stay)
copper profile switch Main
copper profile rename Personal Home
copper profile delete Home
copper health                        # "profile": the one running
```

The MCP method is `copper/profile` (`op`, `args`). The bench verb is
`./bench profile list|new|switch|ask|rename|delete|stores|ui|picture`:

- `ask NAME` and `delete NAME --ask` hold the confirmation for `settings confirm answer 1` in a
  headless test run;
- `stores` lists every WebKit store and whose it is;
- `picture switch|delete NAME PATH [light|dark]` draws a confirmation to a PNG;
- `settings browse picture profiles PATH` draws the Settings page.

## Testing

- **Unit:** `swift test --filter BrowserProfiles` covers:
  - golden ids, labels and paths for Main;
  - ids that are stable, and distinct per profile and per world;
  - `owns`;
  - salted labels and services;
  - the name rules;
  - the registry round trip, and recovery from a registry that won't read;
  - the file classification;
  - history-sync gating;
  - the waiter script (`sh -n`, and a run against a pid that is gone).
- **End to end:** `docs/fixtures/browser-profiles-e2e.sh` runs in a fresh probe world against a
  dev build. A local "mail" server signs you in with a cookie, localStorage and IndexedDB. The
  fixture:
  - signs in, in Main and in a space profile, saves a password and visits a page;
  - makes Personal and restarts. The tabs, spaces, pins, settings and Cloud sign-in are the
    same, and the mail server asks to sign in. There is no storage, no password and no
    history;
  - signs Personal in as someone else;
  - switches back through the confirmation, and finds all of Main's data and none of
    Personal's;
  - switches to Personal again;
  - deletes Personal, and checks that its stores, storage, folder and keychain file are gone;
  - optionally opens Gmail in a new profile and sees Google's sign-in.

  `BPROFILES_SHOTS=DIR` keeps pictures of the Settings page, the confirmations and the
  window.

## Known gaps

- Tab titles in `session.json` are shared. A tab shows the title it had in the last profile
  until it loads in the new one. Favicons (`icons/`) are shared too.
- The Claude account Intelligence signs in with (`claude.json`) is shared, like the Copper
  Cloud sign-in. So is Agent Telemetry, like agents themselves.
- A few small settings are kept once for every profile:
  - Bitwarden's *stay unlocked*;
  - the passwords never to save;
  - the agent sharing switches.

  Each profile's own Bitwarden and 1Password sign-ins are not among them: those are kept per
  profile.
- Switching restarts Copper, the way quitting does. Text typed into a page and not sent is
  lost, as it is on quitting.
