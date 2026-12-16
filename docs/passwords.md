# Passwords in Copper

Copper keeps its password sources side by side:

- **The macOS keychain** remains the default save destination.
- **Bitwarden** is an optional backend driven by the official `bw` command-line
  client. When it is connected, fills merge keychain and Bitwarden accounts;
  choosing Bitwarden only changes where new save offers go.
- **1Password** is an optional backend driven by the official `op` command-line
  client, with the same shape as Bitwarden — see [1Password](#1password).
- **The Bitwarden extension** (Settings › Passwords › Bitwarden extension, off
  by default) makes Bitwarden's own browser extension Copper's Bitwarden: one
  sign-in in its popup, no CLI — see [The Bitwarden extension](#the-bitwarden-extension).
- **Bitwarden passkeys** (Settings › Passwords › Bitwarden, under the extension
  switch, off by default) lets Bitwarden's own extension sign you in with the
  passkeys in your vault and save new ones there, in its own window — with
  either Bitwarden, the CLI or the extension — see [Passkeys › Bitwarden
  passkeys through Bitwarden's extension](passkeys.md#bitwarden-passkeys-through-bitwardens-extension).

**Save new passwords to** (Settings › Passwords › Password managers, shown once
a manager is connected) chooses Keychain, Bitwarden or 1Password for new save
offers. A chosen manager that is locked sends saves to the keychain until it
opens, and the line says so. Fills always merge every unlocked source.

Copper never needs a browser extension for either source (the Bitwarden
extension is one more way in, not a requirement). A saved account is
read only when the user picks it (or an agent is allowed to use it), not while
the picker is being drawn.

## The Bitwarden extension

**Bitwarden extension** at the top of Settings › Passwords › Bitwarden (off for
a new install; `copper bitwarden extension on|off`, `./bench bw extension
on|off`) puts Bitwarden Password Manager — the official extension, Chrome Web
Store id `nngceckbapebfimnlniiiahkandclblb` — in Copper and makes it the vault
behind Copper's own picker, two-step codes, save and update offers, the vault
popup and Settings › Passwords' list.

- **On** installs it from the Chrome Web Store the first time ("Downloading
  Bitwarden from the Chrome Web Store… N%", one ~34 MB CRX, its signature and
  id checked like any store install; offline it says it couldn't reach the
  store), enables it, and sends new saves to Bitwarden (Save new passwords to
  changes from Keychain to Bitwarden; change it back any time). Its updates
  then come from the Web Store like every store extension's (daily check).
  **Off** disables it (unless **Bitwarden passkeys** still uses it); its files
  and its sign-in are kept, and the `bw` CLI card is back. Extensions are installed once for every profile; the switch is
  Copper-wide, and Copper reads the Bitwarden of the profile in front (the one
  its button opens).
- **Sign in once**, in Bitwarden's own popup (the card's **Open Bitwarden**,
  or the picker's **Unlock Bitwarden…**). Unlocking there opens Copper's
  source within five seconds; locking there (or Bitwarden's own timeout)
  closes it and drops the list. While the switch is on the extension *is*
  Copper's Bitwarden: the CLI's sign-in lines are hidden and `bw` is left
  alone.
- **How Copper reaches the vault.** Bitwarden's MV3 worker keeps its
  MainBackground on the global (`self.bitwardenMain.ossMain`). Copper writes a
  few lines of its own into that worker beside the usual shim
  (`BitwardenExtensionVault.workerScript`, only for Bitwarden's id) that
  answer on a `BroadcastChannel` — only pages and workers of Bitwarden's own
  origin can reach one. Copper asks from the page WebKit hosts the worker in
  (`ExtensionWorker`, the same SPI as `./bench ext-worker`), and the worker
  answers with Bitwarden's own services: `accountService.activeAccount$`,
  `authService.authStatusFor$`, `cipherService.cipherViews$`,
  `folderService.folderViews$`, `totpService.getCode$`,
  `notificationBackground.convertAddLoginQueueMessageToCipherView` +
  `cipherService.createWithServer`, `cipherService.updateWithServer`,
  `lockService.lock`. It runs only those ops, never code it is sent.
- **Secrets stay in the extension.** The list carries names, usernames, sites,
  text fields and which logins have a code — no password, no seed, no hidden
  field. A password or a code crosses only when someone picks that account (a
  hidden custom field isn't offered from the extension). Identities and cards
  aren't read from it.
- **Pinned and failing closed.** The calls are Bitwarden internals, checked
  against 2026.11.0 (`BitwardenExtensionVault.testedVersion`). Every service
  is looked for before any is used; a Bitwarden that lacks one, answers in a
  shape Copper doesn't know, or stops answering shows **unavailable** on the
  card, with no rows and no saves. A newer Bitwarden that keeps the calls
  works and is shown with its version. Re-check the bridge
  (`docs/fixtures/bitwarden-extension-e2e.sh`) when Bitwarden moves.
- **No double prompts.** The first time the extension answers, Copper turns
  Bitwarden's own inline menu and its add / change-password bars off through
  Bitwarden's settings (`autofillSettingsService.setInlineMenuVisibility(0)`,
  `userNotificationSettingsService.setEnableAddedLoginPrompt(false)` and
  `…ChangedPasswordPrompt(false)`), once — turn them back on in Bitwarden's
  popup › Settings › Autofill › **Show autofill suggestions on form fields**,
  and › Notifications › **Ask to add login** / **Ask to update existing
  login**, and Copper leaves them. Bitwarden's "make Bitwarden your default
  password manager" (`privacy.services.passwordSavingEnabled = false`) doesn't
  hide Copper's save offer while the switch is on: Copper saves for it.
- **A WebKit hang, worked around for every extension.** WebKit runs an
  extension's worker on its process's main run loop, and `new WebSocket()`
  there waits for the main thread — itself — for ever. Bitwarden opens one for
  push notifications once signed in, which froze its worker and popup (seen
  first as "locking Bitwarden kills it"). The shim leaves `WebSocket`
  undefined in extension workers, so SignalR falls back to server-sent events
  or long polling.
- **Licence.** Bitwarden's clients are GPL-3.0 except the `bitwarden_license/`
  "Commercial Modules" (Bitwarden License v1.0, which forbids redistributing
  them); the Web Store build carries some (its worker's entry point is
  `bitwarden_license/bit-browser`). So Copper doesn't ship the CRX: it
  downloads it from the Web Store on first switch-on. `COPPER_BUNDLE_BITWARDEN=1
  ./build.sh` (off by default; for builds that stay in-house) puts the pinned
  CRX (`BITWARDEN_SHA256` in build.sh, cached in `vendor/`, never committed)
  and Bitwarden's licence files in the app, and the switch installs that copy
  instead. Bundling it in releases needs Bitwarden's written OK. "Bitwarden" is
  Bitwarden, Inc.'s trademark; the card names it as the extension's own and
  links its source (github.com/bitwarden/clients).
- **Bitwarden passkeys**, the switch under this one, uses the same extension
  and bridge for passkeys only (Bitwarden's `enablePasskeys`, through
  `vaultSettingsService`), on or off whichever Bitwarden is Copper's: see
  [Passkeys › Bitwarden passkeys through Bitwarden's
  extension](passkeys.md#bitwarden-passkeys-through-bitwardens-extension).
- **Test it** on a Mac with a throwaway account:
  `BW_ACCT=/tmp/acct W=b COPPER_SHOTS=/tmp/shots docs/fixtures/bitwarden-extension-e2e.sh`
  (switch on → popup sign-in → picker fill + code → save offer into Bitwarden →
  Bitwarden's own menu and bar off → lock / unlock in the popup → switch off).

## Speed, staying unlocked, and updates

- After unlock Copper reads the item list once (and every five minutes) and keeps
  it in memory — names, sites, and the secrets that came with it. A pick fills
  at once; one-time codes are computed locally from the stored seed (`bw get
  totp` is the fallback for formats Copper does not parse). Locking clears all
  of it.
- **Stay unlocked between launches** (on by default, Bitwarden card) keeps the
  session key in a 0600 file beside Bitwarden's own data under Copper's support
  folder, so the vault opens with the app. Turn it off to be asked for the
  master password once per launch. Lock deletes the file.
- Saving a sign-in whose account already exists in Bitwarden for that site
  **updates that item's password** instead of adding a twin.

## Connect Bitwarden

Install the CLI first:

```sh
brew install bitwarden-cli
```

Then open **Settings › Passwords › Bitwarden**. Enter the server, email and
master password, then choose **Sign in**. When the account wants more, the card
asks for it next, the way `bw login` itself does:

- **Two-step login by email.** Bitwarden sends the code when the password has
  been accepted — not before — so the card says *Enter the code Bitwarden
  emailed*, with **Send again** beside it. The newest email is the one that
  counts.
- **Authenticator app or YubiKey.** *Enter your authenticator app code* /
  *Touch your YubiKey*.
- **Several methods on the account.** The card lists them (Authenticator app,
  Email, YubiKey); pick one and the code step follows.
- **A Mac that has not signed in before, on an account without two-step
  login.** Bitwarden emails a new-device verification code; the card asks for
  it the same way.

A code that is refused ends that `bw`; the card starts a fresh sign-in at once
(and a fresh email goes out, when that is the method) and says so, so the next
code has somewhere to go. **Cancel** lets the waiting `bw` go. The card waits
ten minutes for a code, then gives up and says so.

Under the hood `bw login` runs *with its prompts on* — stdin, stdout and stderr
are pipes, stderr is watched for the prompt (`Two-step login code:`,
`Two-step login method:`, `New device verification required…`), and the code is
written to stdin when you have it. Every other `bw` command still runs with
`BW_NOINTERACTION`. Why and how, with the verification rig:
[plans/2026-09-30-bitwarden-two-step-codes.md](plans/2026-09-30-bitwarden-two-step-codes.md).
The server field accepts:

- Bitwarden cloud: `https://vault.bitwarden.com`
- Bitwarden EU: `https://vault.bitwarden.eu`
- a self-hosted Bitwarden server; or
- a Vaultwarden server (use the server URL it provides).

Copper passes the password to a short-lived `bw` process through its environment,
never as a command-line argument. It gives `bw` a Copper-owned appdata directory
under the current Copper support folder, so it does not read or mutate the
user's normal Bitwarden CLI directory. Probe worlds have their own support
folder as well.

After sign-in or unlock, Copper holds the Bitwarden session key in its process
memory and — only while **Stay unlocked between launches** is on — in the 0600
`session` file described below. Locking clears the key, the file and the
in-memory metadata. It is expected that an external `bw status` can report
`locked` while Copper's Settings card says `Unlocked`: the external CLI has no
Copper session key. With Stay unlocked off, relaunching Copper starts locked;
unlock it from Settings with the master password.

**Sign out** (on the card's Locked line, and on the Account line while
unlocked) locks, forgets the account and its cached data on this Mac, and
brings the sign-in form back — for another account or another server. Nothing
in the vault changes.

The auto-lock picker is **5 minutes**, **15 minutes**, **60 minutes**, or
**Never**. The default is **Never**. A background metadata refresh runs every
five minutes while unlocked; a cold `bw` start is about 2.5 seconds, so the
picker uses an in-memory cache instead of launching `bw` for every row.

While Bitwarden is unlocked, the in-memory cache holds matching metadata and the
values needed for an immediate fill: passwords, TOTP seeds, identity details,
card numbers/CVV, notes, and custom-field values. It is protected by the same
process boundary as the session key, is never returned over MCP or the CLI, and
is wiped (including identity/card values) when you lock the vault.

## Fills and saves

The under-field picker combines keychain and Bitwarden candidates. Select a row
to fill it.

**Profiles.** A space with a profile keeps its own keychain logins: a password
saved in a Work tab is offered and filled only in Work's tabs, while the ones
saved in Shared (and every one from before profiles had their own) are offered
everywhere. Settings › Passwords lists the profile in front's. Bitwarden and
1Password are the same vault in every profile. Details: docs/spaces.md ›
Profiles.

**Two-step codes.** Click a one-time-code box and the list shows a *Two-step
code* row for every Bitwarden login on the site that has an authenticator key;
the account you just signed in with in that tab comes first, since the code
page is often on another host (accounts.google.com, login.microsoftonline.com).
Pick it and Copper works out the current code from the stored seed and fills
it — one box, or one box per digit. Codes kept only in the separate Bitwarden
Authenticator app are invisible to `bw`: the key has to be on a Password
Manager login item with the site's URL.

Keychain logins can keep a code too. In the Passwords panel, open the site,
hover the account and press **Add code**, then paste the setup key the site
shows during two-step setup (the "can't scan it?" text under the QR code) or
its `otpauth://totp/…` link. Copper checks that the key makes a code before
keeping it. The key is a separate keychain item under **Copper Codes**. It is
never shown, and it is removed with the login. A CSV import keeps the
`otpauth`/`totp` column the same way.

**Filled on their own.** With Settings › Passwords › **Fill two-step codes**
on (the default), Copper watches for the code page after a sign-in. If you
picked the account from Copper's list in that tab and it has a key, Copper
fills the box without a click. This happens once per pick, within ten
minutes, and only on a page where that account would be offered anyway. The
box must plainly be a code box: `autocomplete="one-time-code"`, a row of
one-digit boxes, or a name such as OTP, 2FA or verification code. Copper
never presses the page's button. A password you typed by hand does not
trigger it, because any script on the page could fake that report and be
handed the code. In that case click the code box and pick the *Two-step
code* row. Codes texted or emailed to you are not read.

**Sign-ins inside a frame.** Some sites show a sign-in served by another
site in an iframe: App Store Connect's comes from `idmsa.apple.com`. Copper's
forms script runs in every frame, so the list hangs from the box inside the
frame and a pick fills that frame. What it offers is the **frame's** site's
logins, matched the usual way (`idmsa.apple.com` gets `apple.com` logins),
never the page's, so a page can't pull another site's password into a frame
of its own. A password sent from a frame is offered for saving under the
frame's site. Placement assumes one level of frames: for a sign-in two
iframes deep the list hangs against the outer frame.
A frame is believed about the caret only once the page itself says the caret
is in that frame (its `activeElement` is that iframe); the forms script and
its message handler live in Copper's own content world, so a page's script
can neither call it nor post a focus of its own. A pick is pinned to the
frame it was made for and goes in only while the document there still has the
same origin (scheme, host and port).
An **agent's** sign-in is narrower than your list: it never follows the
caret, and a login goes only to the exact origin it was saved for
([agents.md](agents.md#saved-sign-in-no-secret-contract)).
`docs/fixtures/autofill-frame-e2e.sh` checks it with `login-frame.html`
(127.0.0.1 embedding itself from localhost).

Choose **Bitwarden** under **Save new passwords to** (Settings › Passwords ›
Password managers) to route new save offers there while it is unlocked; choose
Keychain (or leave Bitwarden locked) to keep saving to the keychain. Existing
fills continue to include every source.

## Accounts popup

The key door (in the sidebar's address pill under the pointer, beside the
extensions, or at the tab bar's end)
and **⇧⌘Y** — the Bitwarden extension's own shortcut for its popup — open
every account Copper can fill: keychain, Bitwarden and 1Password together.
The search field takes every word against the name, username, host and the
item's web addresses. The accounts this page would offer come first, marked
*This site* — for a sign-in inside a frame, the frame's site's.

On a row (hover it, or move with ↑ ↓):

- **Fill** — only on this site's accounts, so a password never goes to a page
  it isn't for. Return does the same; on any other row Return copies the
  password.
- **Name**, **Password**, **Code** (an account with an authenticator key) copy
  to the pasteboard. A secret is read only when its button is pressed.
- **Open** opens the account's first web address in a new tab.

A locked or loading vault says so at the foot (*Unlock Bitwarden…*). ⌘K's
*Search Accounts* opens it too. `docs/fixtures/vault-popup-e2e.sh` checks it
in a probe world; `./bench bw vault open|close|rows [SEARCH]|act N fill|user|password|code|open`
drives it from the shell.

## New passwords

On a sign-up or change-password form, click the new password box and the
list offers one row: **Suggest strong password**. Pick it and Copper:

1. makes a password on this Mac (`SystemRandomNumberGenerator`, the system's
   cryptographically secure source): 20 characters with lower case, upper
   case, digits and symbols (`!#$%&*+-=?@^_`), no character three times in a
   row, never containing the username. A box's `passwordrules` attribute
   (`required:`, `allowed:`, `max-consecutive:`, `minlength:`, `maxlength:`)
   and its own `minlength`/`maxlength` narrow that.
2. **saves it, reads it back, and only then fills anything.** It goes to the
   **Save new passwords to** destination while that is open; with the keychain
   chosen (the default), to Bitwarden or 1Password when one is open, since they
   keep the password a change replaces and the keychain doesn't. A manager that
   is set up but locked says so and makes nothing, rather than leave a keychain
   copy under the vault's older password. An existing login for the account
   gets the new password and keeps the one it replaces in the item's password
   history (Bitwarden keeps five); a login only the keychain held becomes a
   vault item with the keychain's password in its history first, and the
   keychain's copy for that address is changed to the new password through
   Copper's own keychain code, so the list and `copper signin` offer the new
   one. A new login gets the form's address, and the page's too when the form
   sits in a frame of the same site (idmsa.apple.com inside business.apple.com).
   Copper then reads the item back from the store (the `bw` CLI's or the
   extension's item, 1Password's `op item get`, not a cache), compares it with
   the password it made, checks the replaced password is in the history, and
   checks the login Copper would fill for the account on that address is the
   new one. If any step fails, nothing is filled and the account keeps its old
   password; a change whose old password went missing from the history is put
   back. With no manager connected, a sign-up is saved to the keychain (and
   read back) as before, but a change on a login the keychain already holds is
   refused: the keychain keeps no history, so the old password would be gone
   if the site refused the new one. A password whose account Copper can't name
   is never made.
3. fills the new box and every box that repeats it, through the boxes' own
   setters with input and change events, and puts the saved login's current
   password into an empty current-password box, read before the save replaced
   it. The confirmation names the account and where it went (the store and the
   item), never the password.

Which box is which: `autocomplete="new-password"` and `"current-password"`
first (sites often promise new-password on both new boxes; the second is the
confirm box), then the box's own words (label, placeholder, name, id: *old*,
*current* / *new*, *create*, *sign up* / *confirm*, *again*, *re-enter*,
`Pass2`), then position, since a change form is almost always current, new and
again. UKG's form, `OldPass` / `Pass1` / `Pass2` with no labels or hints,
reads as current / new / confirm. A lone password box is a sign-in unless it
says otherwise. The account is the box promised to hold the username (change
forms are told to carry a hidden one), the name box before the first password
box, an address printed near the form, the account picked into the tab, or the
only one kept for the site.

When you type a new password yourself, the save offer after submit carries the
new box, not the one being replaced, and only when the two new boxes agree. It
names the account the same way (a change form that names none is for the login
the site already has, so the offer reads **Update**), and it comes when the
new-password form goes away, even if the page then shows a sign-in form to use
the new password on.
A password manager extension that took over saving hides the row. Before
December 2026 a change on a login the keychain held was filled first and only
offered for saving after the submit; an agent never takes that offer, so
accounts were changed to passwords nobody kept (an Apple managed account and
a NetSuite login). That path is gone.

Agents get the same through `browser_autofill kind=new-password` or `copper
autofill new-password` ([agents.md](agents.md) › New passwords); the password
never reaches them, and an existing login's password changes only when that
login (and any keychain copy of it) is shared with agents.

`docs/fixtures/new-password-e2e.sh` runs it all in a headless dev world against
the 1Password mock, the Bitwarden mock (`docs/fixtures/bw-mock/bw`, which keeps
password history as `bw` does) and the probe keychain.

## Bitwarden passkeys

Passkeys kept in the vault (`login.fido2Credentials`) sign in on their sites
while Bitwarden is unlocked, signed by Copper after Touch ID, with the key read
from the vault only at that moment and held in memory only. With **Save new
passwords to** set to Bitwarden, a passkey a site creates is saved to the vault
too (joining the site's login for that account when it has none yet), and to
the keychain when Bitwarden is locked or refuses it. The picker marks a login
that holds a passkey (*site · passkey*); Settings › Passwords › Passkeys lists
them. Details, counters and limits: [Passkeys › Bitwarden
passkeys](passkeys.md#bitwarden-passkeys).

## Autofill everything

Turn on **Fill addresses and cards** in Settings › Passwords to let the
under-field picker fill more than sign-ins (`prefs.fillsEverything` is on by
default). Click any recognised field in a checkout or address form:

- **Identities** fill a name, email, phone, company, street lines, city, state,
  postal code, and country as one group. Copper shows the identity name and a
  short address summary, never the private values in the row.
- **Cards** fill the cardholder, number, expiry, brand, and security code as one
  group. Card numbers and codes stay in memory only while unlocked.
- **Custom fields** are matched by a field's name, id, placeholder, or label to
  a custom field on a login item for the current host. Hidden custom fields are
  treated like passwords and are never listed with their values.
- **Most-used usernames** appear on an email or username field even when there
  is no saved account for that site. They are deduplicated and limited to the
  eight most-used names (then identity emails/usernames).

Agent access applies to identities and cards as well as login credentials. Open
Settings › Passwords › Agent access and enable a per-item toggle (or the
share-everything switch) before an agent can use one. The picker itself can
still use every unlocked item; the agent allow-list only gates agent fills.

## Signing in without a window: `copper bitwarden` and the headless Mac page

A headless Copper (a headless Mac mini's LaunchAgent, docs/headless.md) has no
Settings window to type into. The same backend is driven through the loopback
agent server's `copper/bitwarden` method (127.0.0.1 + the bearer token in
`agent.json`; the agent link refuses every `copper/*` method, so no bot can
reach it) and its CLI:

```sh
copper bitwarden status                    # JSON report (default)
copper bitwarden login - < payload.json    # sign in + unlock; ONE JSON object on stdin
copper bitwarden cancel                    # let a sign-in that is waiting for a code go
copper bitwarden lock | logout | sync
copper bitwarden policy [--share folder|all] [--stay-unlocked on|off]
```

`login -` reads `{server?, email, password, clientId?, clientSecret?, otp?,
otpMethod?, share?, stayUnlocked?}` from stdin. Secrets are refused on argv, so
they never show up in `ps`. The headless Mac page seals the same object in the
owner's browser to the Mac's device key; an external daemon decrypts it in
memory and pipes it into `copper bitwarden login -`. The service only ever
relays ciphertext.

What `login` does, in order:

1. `bw config server <server>`, but only when the CLI is signed out. With no
   `server`, and no server configured in the CLI, it uses
   `https://vault.bitwarden.com`. Only `https://` URLs are accepted, plus
   `http://` to this Mac for a local Vaultwarden.
2. If the CLI is already signed in to another account or server, `bw logout`
   first. The same account on the same server is kept as it is.
3. **API key** (recommended for an unattended Mac): with `clientId` +
   `clientSecret` (Bitwarden web vault › Settings › Security › Keys › View API
   key) it runs `bw login --apikey`, passing `BW_CLIENTID` / `BW_CLIENTSECRET`
   only through the child's environment. This skips the two-step prompt and
   new-device email verification. It leaves the account signed in but
   **locked**.
   **Email + master password** otherwise: `bw login EMAIL --passwordenv
   BW_PASSWORD` with its prompts on, plus `--method N` when `otpMethod` is
   given and `--code OTP` when `otp` is. N is 0 for an authenticator app, 1 for
   email and 3 for YubiKey OTP; a code with no method is sent as an
   authenticator code. When `bw` asks for a code that the call did not carry,
   the answer is `ok: false` with `needs: "code"`, `prompt` (`twoStep` |
   `newDevice`), `method` (the one asked for, or `null` when the account has
   one method and the CLI picked it) and `pending: true` — `bw` is holding the
   sign-in open for ten minutes, and the email has gone out when the method is
   email or the prompt is `newDevice`. **Call `login` again with the same
   `email` and the `otp`** to finish. When the account has several methods and
   none was named, the answer is `needs: "method"` with `methods: [{id, name}]`;
   call again with `otpMethod`. `copper bitwarden cancel` lets a waiting sign-in go.
4. `bw unlock --passwordenv BW_PASSWORD` when the vault is locked. The master
   password is always required, because it is what decrypts the vault.
5. Applies the policy: `share` `folder` | `all` (below) and `stayUnlocked`.

Every answer is `{ok, cli, cliVersion, state
(missing|unauthenticated|locked|unlocked), email, server, lastSync,
agentAccess (folder|all), stayUnlocked, counts {logins, identities, cards}}`. A
failure adds `error`: one line of at most 200 characters, with anything the
caller sent as a secret cut out. No answer ever holds a password, API secret,
session key or vault value. Exit codes: 0 `ok`, 1 `ok: false`, 2 usage or Copper
unreachable.

`bw` itself is found in this order: `SEARCH_BW_PATH` (the daemon points its
LaunchAgent at the CLI it installed), `~/.local/bin/bw`, `/opt/homebrew/bin/bw`,
`/usr/local/bin/bw`, the places Node version managers put a global
`npm install -g @bitwarden/cli` (`~/.volta/bin`, `~/.nvm/versions/node/*/bin`
newest first, `~/.npm-global/bin`, `~/.bun/bin`, pnpm, asdf and mise shims),
then `$PATH`, then the person's own shell (`$SHELL -ilc 'command -v bw'`, off
the main thread, three seconds at most). Copper opened from the Dock or
relaunched by its updater has launchd's PATH, not the terminal's, so a `bw`
only the shell could find used to read as *missing* after an update — and
with it every two-step code.

**What is stored where:**

| Where | What | Who writes it |
|---|---|---|
| `<Copper support>/bitwarden/` (0700; `bitwarden (<world>)` in a probe world) | `bw`'s own `data.json`: the encrypted vault, auth tokens, and, after an API-key login, the client secret it keeps for token refresh (the Bitwarden CLI always does this) | `bw` |
| `<Copper support>/bitwarden/session` (0600) | the session key, only while *stay unlocked* is on | Copper |
| Copper's defaults | server URL, *stay unlocked*, agent-access policy | Copper |

Nothing of Copper's writes a master password, or an API secret, to disk.
**Lock** drops the session key and its file. **Sign out** (`logout`) wipes the
CLI's account state. Turn *stay unlocked* off to need the master password after
every restart, and keep FileVault on for the Mac.

**Agent policy:** `share: folder`, the default, lets agents use only items in
the Bitwarden folder named `Agents`, items with `copper-agent: allow`, and
accounts shared one by one in Settings. `share: all` shares everything
(Settings' share-everything switch). `copper-agent: deny` always wins. Either
way, agents never receive the secret itself (next section).

## 1Password

Copper reads 1Password through the official CLI, `op` 2.x. The 1Password
browser extension works in Copper too, as a separate route — see
[The 1Password extension](#the-1password-extension); passkeys stored in
1Password need the extension. For Copper's own filling, install the CLI first:

```sh
brew install 1password-cli
```

Copper looks for `op` at `SEARCH_OP_PATH`, `~/.local/bin/op`,
`/opt/homebrew/bin/op`, `/usr/local/bin/op`, then the `PATH`. It uses op's own
configuration, so accounts already added (`op account list`) are simply there;
`SEARCH_OP_CONFIG_DIR` points op at another config folder for a test.

Open **Settings › Passwords › Password managers › 1Password** and pick a way in:

- **1Password app** (preferred; offered when `/Applications/1Password.app` or
  `~/Applications/1Password.app` exists). **Unlock with 1Password** runs `op
  signin`; the 1Password app shows its own Touch ID / approval sheet. No
  password ever enters Copper, and the authorization lasts as long as
  1Password's own rules say. If the app doesn't answer, the card says how to
  fix it: 1Password › Settings › Developer › **Integrate with 1Password CLI**
  (Touch ID unlock has to be on too), with an **Open 1Password** button.
- **Account password** (no app). Pick an account op already knows and type its
  password: `op signin --account <id> --raw`, the password on stdin. An
  account this Mac hasn't seen takes a sign-in address (default
  `my.1password.com`), email, Secret Key and password: `op account add --signin
  --raw`, the Secret Key through `OP_SECRET_KEY` and the password on stdin. The
  session token goes to every later `op` as `OP_SESSION_<user id>`. op ends a
  password session after 30 idle minutes; Copper runs a light `op whoami` every
  four minutes while unlocked, and when op says the session is over the card
  locks cleanly ("The 1Password session ended — unlock again") and the picker
  offers **Unlock 1Password…**.
- **Service account** (a Mac nobody sits at). Paste an `ops_…` token; it is
  used as `OP_SERVICE_ACCOUNT_TOKEN`. The card shows the vaults it can see.
  A token that may create items in no vault is read-only: the card says so and
  saves stay in the keychain.

**Security model.** No secret is ever an `op` argument (nothing shows in `ps`):
passwords go on stdin, the Secret Key and tokens through the child's
environment, item JSON for a save on stdin (`op item create -`, `op item edit ID` with the item JSON
piped in). Every `op` runs with a timeout, its stdin closed when nothing is
fed, and a child that outstays its timeout is killed. The session token (with
**Stay unlocked between launches**, on by default) and a service account token
are kept in 0600 files under Copper's support folder —
`<support>/1password/session` and `<support>/1password/service-account` —
never the keychain. Lock forgets the session and its file; Sign out also
forgets the token, the account and the mode. In app mode nothing is kept: at
launch Copper asks op whether the app still approves it.

**Data.** On unlock Copper lists the vaults and the item metadata (`op vault
list`, `op item list --categories Login,Password,Credit Card,Identity`) so the
picker fills at once ("Loading your 1Password vault…" until then), then reads
the items' details and secrets in the background in batches of 25 fed to `op
item get - --reveal` on stdin, a few batches at a time. They stay in memory
while unlocked and are dropped on lock; a pick that arrives before its batch
reads that one item. The list is read again every five minutes and on **Sync
now** (only changed items are read again). Logins map username/password by
field purpose, sites from the item's URLs, one-time codes from the OTP field
(computed locally by `TOTP.swift`), other fields as custom fields (hidden ones
treated like passwords); identities and credit cards feed the address and card
picker. Picker rows from 1Password carry a ① glyph; the footer names the
sources ("From 1Password", "From your keychain, Bitwarden and 1Password").

**Saves.** With 1Password chosen under *Save new passwords to*, a save offer
reads "Save to 1Password" — or "Update in 1Password" when the site already has
an item for that username, whose password is then changed in place (`op item
edit`) rather than a twin added. New logins are created in the vault chosen
under **New logins go to** (default Private / Personal / Employee, else the
first vault the account may create items in).

**Agents.** 1Password items share with agents exactly like Bitwarden ones (ids
`op:<item id>` in Agent access): a per-item toggle or share-everything, a vault
named `Agents` or a `copper-agent` tag allows, a `copper-agent: deny` field
always denies. `browser_sign_in`, `browser_autofill`, `copper signin|autofill`
and Jev's `SIGN_IN` / `AUTOFILL_*` fill in-process and return status only.

### The 1Password extension

The extension (Chrome Web Store id `aeblfdkhhhdcdjpifhhbdiojplfjncoa`) has to
be signed in before it fills or offers passkeys — until then its WebAuthn hook
turns every passkey request down, which Google reports as "Something went
wrong". Copper's own `op` connection doesn't sign the extension in; they are
two different clients. Settings › Extensions › 1Password › Details has a
**1Password** section with both ways in:

- **Sign In…** (works today). Opens
  `https://my.1password.com/signin?auth-only=1`, the page the extension's own
  Start setup › Sign in opens. Enter email, Secret Key and account password
  there (or the account's single sign-on). The page hands the account to the
  extension's content script (a `B5SignInSucceeded` event, then
  `runtime.sendMessage("sign-in-succeeded")`), the extension's worker signs in
  with 1Password's servers, closes the tab, and from then on unlocks with the
  account password in its own popup. `docs/fixtures/onepassword-e2e.sh` checks
  every hop up to 1Password's servers with a made-up account.
- **Use the 1Password App…** (Touch ID through the app; needs a release build
  in /Applications). 1Password's native host, `1Password-BrowserSupport`,
  checks the browser that started it. A browser it knows connects at once.
  For any other signed browser in /Applications it waits for a *partner
  browser authorization* (its log in
  `~/Library/Group Containers/2BUA8C4S2C.com.1password/…/logs/BrowserSupport/`:
  `Verifying browser "/Applications/Copper.app/…"` then `waiting for potential
  partner browser authorization from B5X`). The extension sends that request
  only from its welcome page, and only for browsers on its own list, which
  doesn't include Copper. So the request was never sent, and the extension never
  connected. The button sends the extension's own `authorize-browser` message.
  BrowserSupport passes it to the 1Password app, which asks in its own window
  whether to allow the browser and remembers the answer (*accepted trusted
  browser authorization* in 1Password's log). That prompt needs 1Password
  unlocked with Touch ID — the app refuses it for an account unlocked with
  single sign-on — and *Connect with 1Password in the browser* on in
  1Password › Settings › Browser. A build signed ad hoc (`./build.sh` with no
  certificate, any test world) is turned away earlier: BrowserSupport logs
  `parent browser was not valid` / `UnsupportedBrowser`. Copper never changes
  1Password's files or settings; the answer is the person's, in 1Password. A test
  build in /Applications signed with a made-up certificate got
  `PartnerBrowserAuthorizationFailure` back within 30 ms, with no prompt
  shown (2026-10-18, 1Password 8 locked or unlocked unknown); whether the
  release build is asked instead is not yet confirmed. Copper then says it
  was refused, with what to check.

Native messaging reads the hosts Chrome reads (`NativeMessagingHosts` under
Chrome, Chromium, Edge, Brave and Arc). A test world can point it at a
folder of its own with `SEARCH_NATIVE_HOSTS=<folder>`, so a probe talks to a
stand-in host instead of the apps on the Mac.

**Where WebKit differs from Chrome, and what Copper does about it.** Each of
these stopped 1Password reaching its app until 2026-10-18:

- *Messages posted before the connect is answered.* WebKit queues what an
  extension posts on a new `runtime.connectNative` port until the browser has
  accepted the connection, then delivers that queue to the extension's own
  `port.onMessage` instead of to the host (macOS 15.4 to 26; WebKit's
  `sendQueuedNativePortMessagesIfNeeded` calls the port's `sendMessage`).
  1Password writes the moment it connects, so its `NmRequestAccounts` and
  `NmAuthorizePartnerBrowser` came back to it as answers (*t.content is not
  an Object*) and never reached BrowserSupport, which sat waiting. Copper
  answers the connect synchronously, before WebKit can queue anything.
- *A port hears its own disconnect.* WebKit runs the closing end's own
  `onDisconnect` listeners inside `port.disconnect()`; Chrome tells only the
  other end. 1Password closes the port after BrowserSupport answers and then
  settles with the answer, so it settled for "unexpectedly disconnected"
  first. Copper's shim keeps a closing port's own listeners quiet (it
  reaches the port prototype through a port to Copper itself,
  `connectNative("search")`, which the browser answers and the shim closes).
- *A host's last word.* BrowserSupport answers and exits in the same breath;
  Copper reads everything the host wrote before it tells the extension the
  port closed.
- *The worker's lifetime.* WebKit unloads a worker 30 s after the event that
  woke it unless the worker itself posted on an open port in the last two
  minutes; a request it is still answering doesn't count, nor does what a
  host sends. Chrome keeps a worker up while a native port is open and while
  it owes a message an answer. Copper does too: while a host is connected it
  puts WebKit's unload off every 20 s (`Fork/NativeKeepAlive.swift`, which
  also stops a host whose worker is gone), and while the worker owes a
  `runtime.onMessage` answer it asks every 15 s, for five minutes at most
  (`background.keep`). 1Password still calls its core from its toolbar-icon
  code when a tab event restarts its worker before the core has started
  ("WASM is not initialized" in the extension's errors) — as in Chrome; it
  is harmless, and rare while the extension is linked to the app.

To see the traffic: a test world started with `SEARCH_NATIVE_LOG=<file>`
writes one line per frame (`>` to the host, `<` from it, `!` started/exited,
the length and the first `SEARCH_NATIVE_LOG_BYTES` bytes, 160 by default); a
released Copper never logs. `./bench ext-worker ID 'return …'` runs JavaScript
in the page that holds an extension's worker (`navigator.serviceWorker`
reaches the worker itself; its CSP forbids `eval` inside), and `./bench
extensions` shows `hosts` (connected native hosts) and `background` (worker
up or unloaded). `docs/fixtures/onepassword-host.py` answers as BrowserSupport
does for a browser it hasn't been told to trust.

## Agent access

Open **Settings › Passwords › Agent access** to decide which saved accounts an
agent may use. The card exposes a share-everything switch and a per-account
toggle over the keychain + Bitwarden list. Sharing is off unless the user turns
on the broad switch, enables that account, or uses the Bitwarden convention:

- an item in a folder named `Agents` (case-insensitive) is allowed; and
- a custom field named `copper-agent` with value `deny` always denies that item,
  including when share-everything is enabled.

The per-account toggles stay in Copper and are not editable through MCP. The
broad switch can also be set by the owner from the shell or the headless Mac page
(`copper bitwarden policy --share folder|all`, loopback only; see above). See [Agents](agents.md) for `browser_sign_in`, `copper signin`, and Jev's
`SIGN_IN` control. Those operations fill in-process and return status only;
they do not return a password, TOTP code, or Bitwarden session key. A Bitwarden
login's passkey follows its login's switch: `browser_sign_in` with
`what: "passkey"` (`copper signin --passkey`) arms the tab, and the site's next
passkey sign-in from that page is signed in-process with no prompt (user
presence only; a site requiring user verification, and a login with
master-password reprompt on, take the person's Touch ID); the key never leaves
Copper ([Passkeys › Agents](passkeys.md#bitwarden-passkeys)). Private
(`shy`) tabs are refused. With `--no-submit`, the secret remains in the page by
design, so do not immediately ask ordinary page-reading tools to inspect that
tab.

## Apple Passwords import

Apple's live Passwords AutoFill integration is closed to Copper: Apple's helper
has a kernel launch constraint that requires the Developer ID entitlement Copper
does not have. Import a copy instead:

1. Open the **Passwords** app.
2. Choose **File › Export All Passwords** and save Apple's CSV export.
3. In Copper, open **Settings › Passwords › Import and export › From a CSV
   file**, press **Choose File…** and pick that CSV.

The import goes into Copper's keychain backend. It is a one-time import, not a
live Apple Passwords connection; handle the exported CSV as sensitive data and
delete it when it is no longer needed.

## CSV in and out

**From a CSV file** takes the export of Chrome, Safari, Apple Passwords or a
password manager — any file whose first line names a website column (`url`,
`website`, `web site`, `web address`, `login_uri`, `site`, `address`, `login url`),
a username column (`username`, `user name`, `login_username`, `user`, `email`,
`email address`, `login`, `account`) and a password column (`password`, `login_password`), in any case and
order. Safari's and Apple Passwords' `Title,URL,Username,Password,Notes,OTPAuth`
and Chrome's `name,url,username,password,note` both qualify. UTF-8 with or
without a byte-order mark, UTF-16 and Latin-1 are read. The header is checked
before anything is saved, and the file is read off the main thread. One
sentence says what happened: "12 passwords imported", "12 passwords imported, 2
skipped (no site or no password)", "3 passwords imported — one-time codes aren't
kept", "That CSV has no password column — export it again as a passwords CSV",
"That file is empty", "Couldn't read that file as text — choose the .csv the
export made". Notes and one-time-code secrets in the file are not brought over.

The same module (`Fork/Credentials/PasswordCSV.swift`: `parse`, `columns`,
`summary`, `accounts`, `canonical`, `take(text:)`) reads the passwords file in Move in's Chrome and
Safari export paths, so every CSV says the same sentences.

**Export to a CSV file** asks for Touch ID (or the Mac's password), then where
to save, and writes every password Copper keeps in Chrome's columns (`name,
url, username, password, note`) — a file Copper and the other managers take
back. The file is created readable by this user only; the save panel says that
anyone who opens it can read every password in it. The Passwords panel
(Settings › Passwords › Open…) has the same **Export…** beside its imports.

Items in a connected password manager are not exported — they already live
there.

## Testing Copper's own passwords with `./bench passwords`

The keychain is never touched by automated tests. A named probe world can
instead keep Copper's own passwords and passkeys in a 0600 JSON file in its
folder (`probe-keychain.json`), set before launch:

```sh
defaults write com.collinrijock.copper.test.$W probe.keychain -string file
```

Only a named world with `bench` on honours it; Touch ID is answered by the
bench (`passwords prove yes|no`) instead of a sheet. Then:

```text
./bench passwords status | list | wipe
./bench passwords add HOST USER PW…          # as the save offer's Keep does
./bench passwords forget HOST [USER]
./bench passwords check HOST USER PW…        # {"matches": true|false}, never the secret
./bench passwords import CSV                 # the Choose File… path; status has the sentence
./bench passwords export CSV                 # {"written", "mode": "600", "sentence"}
./bench passwords csvcheck CSV               # the header check alone
./bench passwords prove yes|no               # Touch ID's answer
./bench passwords never [offer|add HOST…|forget HOST…|clear]   # offer = the save offer's Never here
```

Settings › Passwords › **Sites never asked** lists each site with its own
**Forget**; **Forget all** appears from four sites on.

## Testing with `./bench bw`

The bench backend is intended for isolated probe worlds, not the user's live
Copper session. Run the command with a world name when testing, for example
`./bench --world creds bw status`.

Available verbs are:

```text
./bench bw status
./bench bw server URL
./bench bw login EMAIL PASSWORD [OTP] [--method N]
./bench bw code OTP
./bench bw cancel
./bench bw unlock PASSWORD
./bench bw lock
./bench bw sync
./bench bw candidates HOST
./bench bw identities
./bench bw cards
./bench bw fields HOST
./bench bw usernames
./bench bw counts
./bench bw autofill card ID
./bench bw autofill identity ID
./bench bw share all on|off
./bench bw share bw:<item-id> on|off
```

`status` reports state, server, installation, the last error, `step` (what the
last `login` / `code` came to: `signedIn`, `needsCode:twoStep:1`,
`needsCode:newDevice`, `chooseMethod:0,1`, `failed`, `cancelled`) and
`pending` (the prompt `bw` is holding open, if any). `code` answers that
prompt. `./bench render bitwarden PATH` draws the Settings card on its own to
a PNG — no window comes forward — which is how the code step is looked at in a
headless probe world. `candidates`
returns stripped usernames and matching metadata; `share` changes Copper's
agent policy. Use placeholders in examples and avoid shell history or
transcripts containing credentials—never paste a real password, TOTP, or session
key into documentation or a report.

## Testing with `./bench op`

The same, for 1Password, in a probe world whose `SEARCH_OP_PATH` points at the
mock CLI in `docs/fixtures/op-mock/op` (python3; op 2.x's subcommands and JSON
shapes from a state file — `OP_MOCK_STATE`, default
`~/.config/op-mock/state.json` — seeded with two localhost logins (one with
a TOTP seed and two custom fields), one other login, an identity and a card
across a Private and a Shared vault; every call is appended to `calls.log`
beside the state, argv and env *names* only):

```sh
W=op1p; P=4211
mkdir -p /tmp/$W-mock /tmp/$W-fake/1Password.app     # a stand-in app path
defaults write com.collinrijock.copper.test.$W bench -bool true
defaults write com.collinrijock.copper.test.$W welcomed -bool true
open -n -g --stderr /tmp/copper-$W.log --env SEARCH_PROBE=$W --env SEARCH_HEADLESS=1 \
  --env SEARCH_MCP_PORT=$P --env SEARCH_OP_PATH="$PWD/docs/fixtures/op-mock/op" \
  --env OP_MOCK_STATE=/tmp/$W-mock/state.json \
  --env SEARCH_OP_APP_PATH=/tmp/$W-fake/1Password.app "$PWD/build/Copper.app"
(cd docs/fixtures && nohup python3 -m http.server 8765 --bind 127.0.0.1 </dev/null >/tmp/$W-http.log 2>&1 &)
```

`SEARCH_OP_APP_PATH=none` is a Mac without the app; `SEARCH_OP_PATH=none` a Mac
without the CLI. The mock's own switches (run it with the same
`OP_MOCK_STATE`): `op mock set app_integration on|off`, `op mock set
app_approve on|off` (the Touch ID sheet approved or dismissed), `op mock set
app_delay_ms N`, `op mock set latency_ms N` (every item call slow — the
loading state), `op mock expire` (every session ends), `op mock show` (items
with password fingerprints, never values), `op mock check TITLE USER PW`, `op
mock reset`. Seeded secrets: account password `correct horse battery staple`,
service tokens `ops_mockServiceTokenReadOnly0001` (Shared, read-only) and
`ops_mockServiceTokenWriter0002` (both vaults, writes to Shared); a second
account to add is `team.1password.com` / `new@example.com` / Secret Key
`A3-NEW123-ABCDEF-GHIJK-LMNOP-QRSTU-VWXYZ` / `new account password`. The mock
never blocks: it reads stdin only for the subcommands that take it, and gives
up on a pipe nobody writes to.

```text
./bench op status | accounts | counts
./bench op signin app [ACCOUNT]
./bench op signin password [--account A] PW…        # the rest of the line is the password
./bench op signin token TOKEN
./bench op account add ADDRESS EMAIL SECRETKEY PW…
./bench op unlock [PW…] | lock | signout | sync | keepalive
./bench op stay on|off | vault NAME | backend keychain|bitwarden|onepassword
./bench op candidates HOST | choose ID | rows | pick ROW | offer [keep|drop]
./bench op identities | cards | fields HOST | usernames
./bench op autofill card|identity ID
./bench op share all on|off | share op:<item-id> on|off
./bench render onepassword[-app|-password|-service|-dark] PATH
./bench render managers[-dark] PATH                     # the whole Password managers section
```

Long operations start and return; `status` says where they got to (`step`,
`lastError`, `problem`) and never holds a secret. `docs/fixtures/login.html` is
a sign-in form (it "signs in" by removing the form, the cue the save offer
waits for) with a one-time-code box and two custom-field boxes.

## The password matrix

`docs/fixtures/passwords-matrix.sh` runs every password e2e and unit suite on a Mac
and prints one Markdown row each (PASS, FAIL with the first failing line, SKIP when a
prerequisite is missing):

```sh
COPPER_SKIP_BUILD=1 BW_ACCT=~/bw-acct BW_CLI=$(command -v bw) docs/fixtures/passwords-matrix.sh [ROW-FILTER]
```

Rows: Copper's own passwords (fill, cross-origin iframe, list after submit, accounts
popup with several accounts, passkeys native and beside an extension, TOTP after a
pick), 1Password through the op mock (new password, save, update, agent fill), the
Bitwarden CLI and the Bitwarden extension against a real throwaway account, and the
unit suites. Every e2e runs in its own headless probe world with the probe file
keychain, so it works over ssh with the login keychain locked.

`docs/fixtures/bitwarden-cli-e2e.sh` is the Bitwarden CLI row: sign in, two
localhost logins listed and the picked one filled, its two-step code, a
cross-origin frame, save and update offers kept in Bitwarden, agent access (only
the `Agents` folder shared; `copper bitwarden save -` lands there), lock and
unlock, stay unlocked across a relaunch, the auto-lock, and a vault locked
outside Copper. It needs a throwaway account (`BW_ACCT`: a 0600 file with `ADDR=`
and `BWPASS=`) seeded with: `alice@example.invalid` and `bob@example.invalid`
(bob with a two-step key) for `http://localhost`, and `agent@example.invalid`
(with a key) for `http://127.0.0.1` in a folder named `Agents`. Items it makes are
deleted at the end. Never point it at a real vault.

Each fix found by the matrix adds the step that failed before it to one of these
scripts, so the row keeps it from coming back.
