# Passkeys in Copper

Copper is its own WebAuthn authenticator in builds that do not have Apple's
`com.apple.developer.web-browser.public-key-credential` entitlement. A small
page-side WebAuthn polyfill presents the normal `PublicKeyCredential` API. Its
create and get requests cross a reply-capable WebKit message bridge; Copper
validates the relying-party id, asks for Touch ID (or the Mac login password),
and signs with a P-256 key kept in the login keychain under **Copper Passkeys**.

The page bridge uses `publicKey.rp.id` when creating a passkey and
`publicKey.rpId` when signing in. If the site omits that field, the document
hostname is the default. An explicit parent-domain id is preserved: a page at
`accounts.example.test` can ask for its `example.test` credential, subject to
Copper's existing native origin/RP validation. Previously creation sent the
whole `rp` object and assertion ignored `rpId`, causing the native side to fall
back to the sign-in subdomain and miss credentials scoped to the parent.

New credentials use ES256, the platform attachment, and the standard WebAuthn
client-data and authenticator-data shapes. `getTransports()` reports only
`internal`; this authenticator does not support `hybrid`. The Settings › Passwords
page lists the site, account, source, and use dates. **Forget** proves the user first and
then removes the keychain item.

## Bitwarden passkeys

When Bitwarden is connected and unlocked, the passkeys in its vault
(`login.fido2Credentials` on a login item) sign in here too: Copper is the
authenticator, Bitwarden only keeps the key. No Bitwarden extension is
involved, and nothing changes when Bitwarden is locked or not connected.
This needs the `bw` CLI connection: with Settings › Passwords › Bitwarden
extension on, the extension keeps its keys, so Copper offers no vault passkeys
and saves new ones to the keychain. The account list under a sign-in box
(a conditional `get`) offers Copper's own passkeys only; a vault passkey signs
when the site's passkey button asks.

**Which passkeys a sign-in offers.** Copper's own keychain passkeys first,
then the vault's whose `rpId` is exactly the request's relying-party id. When
the site sends `allowCredentials`, only those ids match (a vault id is a GUID —
its 16 bytes — or `b64.` + base64url for an imported one); when it leaves the
list empty, only passkeys marked `discoverable`. One match goes straight to
user verification; several show a chooser (account · source, with the login's
name added where two rows would read the same) first — a sheet on the tab's
window, Cancel is `NotAllowedError`. A page on no visible window gets no
chooser and no prompt: the request is refused.

**What the page learns from a refusal.** Only the error's name, with the
standard WebAuthn wording (`NotAllowedError`: "The operation either timed out
or was not allowed…"). Why Copper refused — which accounts exist, that a
passkey exists but is not shared, that Bitwarden is locked, what `bw` said —
would fingerprint the person's vault to any site, so it goes to the log and,
once, to the agent's next tool result on that tab ("Passkey sign-in refused on
this tab: …"), never to the page.

**User verification.** Every person-driven sign-in asks for Touch ID (or the
Mac login password) through the same prompt as Copper's own passkeys —
"Sign in to *site* with your Bitwarden passkey (*account*)" — and the vault is
read only after it says yes: a refused prompt never runs `bw get item`.

**The key.** The unlocked cache carries metadata only (site, account, id,
counter, discoverable, created); `keyValue` is not even decoded into it. After
the prompt, Copper reads that one item with `bw get item`, decodes the PKCS#8
ES256 key in memory, signs `authenticatorData ‖ SHA-256(clientDataJSON)`, and
overwrites the item JSON and key bytes it holds before answering. CryptoKit
zeroes its own key storage when the key goes. Nothing is written to disk, the
keychain, a log, the bench or MCP. Private keys do pass through Copper's
memory at other times too: on **every cache refresh** (`bw list items` returns
every item with its passkeys' keys; the buffer is overwritten once decoded),
and in the reply to `bw edit item` / `bw create item` (the whole item; also
overwritten). Foundation's parsed JSON strings are released, not overwritten —
a limit of reading `bw`'s JSON in Swift. Only `ECDSA` / `P-256` passkeys are
listed; others are left out rather than failing.

**Counter.** Bitwarden leaves most passkey counters at 0 and so does Copper:
0 is signed as 0 and the item is not touched. A non-zero counter is advanced by
one in `authenticatorData` and written back with `bw edit item` (the encoded
item on stdin, never argv) before the answer goes to the site; if the write
fails the sign-in still stands and the log says so. The counter stops at
4294967295 rather than wrap to 0 (and is then not rewritten). Sign-ins with
passkeys on the same item run one at a time, so two at once get consecutive
counters. `bw edit item` replaces the whole item, so Copper reads it back
afterwards: if the passkey it advanced is gone (a CLI that drops
`fido2Credentials`, or another client changing the item in between), it writes
the copy it holds back once, reads again, logs whether that worked and writes no more counters to that
item for the rest of the run. No `bw sync` runs before the read, so a change
made on another device since the last sync can be overwritten by the counter
write.

**Saving new passkeys to Bitwarden.** With Settings › Passwords › *Save new
passwords to* set to Bitwarden **and** Bitwarden unlocked (the same rule as
password saves), a passkey a site creates goes into the vault instead of the
keychain. It joins the site's login for the same account only when that login,
read fresh with `bw get item` (not the cache, which leaves out passkeys Copper
cannot sign with and may be minutes old), has no passkey of any kind —
Bitwarden keeps one per login — **and** belongs to no organization (a passkey
added to an organization's login would share its private key with that
login's collections). Otherwise it becomes a new personal login named after the
site. It is written in Bitwarden's own shape (a random version-4 GUID id,
base64url PKCS#8, `counter` "0", `discoverable` "true") with `bw edit item` /
`bw create item` on stdin; it is in Copper's cache at once, so the next sign-in
sees it, and the vault's own copy is fetched afterwards without holding up the
site. If Bitwarden is locked, set to another target, or refuses the write, the
passkey is kept in the keychain as before — a site mid-registration never gets
a failure because of the vault. A write that reports a failure (a timeout, say)
is checked first: when the vault already holds the new passkey, no second copy
goes to the keychain. A write that reports success is read back too: if the
vault doesn't hold the passkey (a CLI that drops `fido2Credentials`), it goes
to the keychain, and a login Copper created for it is moved to the trash. `excludeCredentials` is checked against both.

**Agents.** An agent signs in with a Bitwarden passkey under the same rule as a
Bitwarden password (Settings › Passwords › Agent access: a per-item toggle,
share-everything, the `Agents` folder, `copper-agent: deny` always wins), and
never receives key material — the result is the site's own sign-in. A login
with Bitwarden's master-password **reprompt** on is never shared with agents,
whatever the switch says: its passkey always takes the person's Touch ID. A
request counts as the agent's, and is signed with no chooser or prompt, only
when it comes from the tab's own page (its main frame, at the tab's origin —
never a frame of another origin inside it) and:

- the agent armed the tab with `browser_sign_in` `what: "passkey"` (`copper
  signin --passkey`) — one request, within 60 s, from the origin the tab showed
  when it was armed, with the named (or only) shared account — and then clicked
  the site's passkey button; or
- the tab is one only the agent can be driving: held backstage, on no screen,
  and the request's rpId is the page's own host, `www.` aside (a parent
  domain's rpId needs the arm).

A tab on screen that an agent has merely touched lately is still the person's:
a passkey request there gets the person's chooser and Touch ID. A backstage tab
never shows a chooser or Touch ID — nobody could see it — so a request there
that the agent path cannot sign (none shared, several shared, Copper's own
keychain passkey) is refused. Private tabs are never signed for an agent.

**User verification on the agent path.** Nobody verifies anything when an
agent signs, so its assertion sets **user presence only** (flags UP, BE, BS =
0x19; no UV bit), and a request that says `userVerification: "required"` is not
signed for an agent: refused in a backstage tab, handed to the person's Touch
ID in an armed tab on screen. Sites that only *prefer* UV accept the
presence-only answer.

Each refusal reason (several shared passkeys and their account names, the Agent
access hint, UV required, a frame, a locked vault) reaches the agent in its
next tool result on that tab, and the log; the page sees a bare
`NotAllowedError`.

**Where they show.** Settings › Passwords › Passkeys lists them after Copper's
own, marked *In Bitwarden* (remove them in Bitwarden). The password picker's
row for a login that also holds a passkey reads *site · passkey*.
`./bench passkeys list|count` include them (metadata only, `source:
"bitwarden"`, with the agent rule's answer); `./bench bw candidates HOST` has a
`passkey` flag.

## Passkey extensions (1Password and others)

An extension such as 1Password intercepts WebAuthn from a MAIN-world content
script (`inline/injected/webauthn-listeners.js`). At load it binds the
current `navigator.credentials.get`/`create` as its fallback, captures the
current `PublicKeyCredential` statics, then installs non-configurable
accessors. Each call asks its background whether to handle the request
(signed in, a matching passkey, the user's save/fill settings); if not, or if
the user chooses "use another method", it calls the bound fallback.

WebKit injects extension content scripts before the tab's own user scripts,
so that fallback used to be WebKit's unentitled implementation, which rejects
every request at once (`NotAllowedError: The request is not allowed by the
user agent…`). Copper's polyfill then replaced `window.PublicKeyCredential`,
dropping the extension's conditional-mediation hooks as well.

Copper therefore carries its authenticator inside the extension:
`ExtensionShims.prepare` writes `search-passkeys.js` (`Passkeys.extensionPrelude`)
and runs it right after `search-shim.js` in every `world: MAIN` content
script. It is inert unless the tab registered the `copperPasskeys` handler,
which happens exactly while Copper is the authenticator. The order is then:

1. Copper installs its `navigator.credentials` methods and statics on WebKit's
   own `PublicKeyCredential` (kept, not replaced).
2. The extension wraps them. When it handles a request, Copper is never asked;
   when it declines, its fallback is Copper's authenticator.
3. Copper's deferred reinstall restores only a method that reverted to WebKit's
   native one, never a wrapper installed after it.

A MAIN-world script an extension adds while it runs gets the same order: the
shim wraps `chrome.scripting.registerContentScripts`, `updateContentScripts`
and `executeScript`, and a `world: "MAIN"` registration or injection gets
`search-passkeys.js` first in its `js` / `files` (once; the file is written
into every extension). Registrations a worker made before (WebKit keeps them
across launches) are given it when the worker starts. Bitwarden's passkey hook
arrives only this way (below). If a hook still lands first (a `func`
injection, a script the page itself loads), Copper leaves it in place; if the
hook is an accessor with a setter (1Password's), Copper is offered through that
setter, which the hook uses whenever it is not intercepting.

Credentials Copper returns, and ones an extension builds with
`Object.setPrototypeOf(…, PublicKeyCredential.prototype)`, are instances of
WebKit's `PublicKeyCredential`, `AuthenticatorAssertionResponse` /
`AuthenticatorAttestationResponse` and `AuthenticatorResponse`, with
`getClientExtensionResults()` and `toJSON()`. A page without those classes gets
stand-ins of the same names.

## Bitwarden passkeys through Bitwarden's extension

**Bitwarden passkeys** in Settings › Passwords › Bitwarden (off by default;
`copper bitwarden` op `passkeys` with `on`, `./bench bw passkeys on|off|check`)
lets Bitwarden's own extension take a site's passkey requests the way
1Password's does: its own window, the passkeys in its own vault, its own unlock
(master password, or Touch ID through the Bitwarden desktop app over native
messaging, `com.8bit.bitwarden`). It works whether or not the extension is
Copper's Bitwarden (the **Bitwarden extension** switch above it): with the
`bw` CLI as Copper's Bitwarden, the extension still answers passkeys.

- **On** installs Bitwarden's extension the first time (the same Web Store
  download as the extension switch) and enables it, without making it
  Copper's Bitwarden, then sets Bitwarden's own **Ask to save and use
  passkeys** (vault settings `enablePasskeys`) on through the bridge in its
  worker (`passkeys` / `setPasskeys` ops, `vaultSettingsService` checked like
  every service it calls). Bitwarden then registers its page hook
  (`content/fido2-page-script.js`, world MAIN, `https://*/*` and
  `http://localhost/*`) and injects it into open tabs.
- **Off** sets Bitwarden's `enablePasskeys` off, and keeps it off: checked when
  the extension starts, every half minute while its worker runs, and on each
  status the extension switch hears. Bitwarden drops its hook; Copper's
  authenticator answers as before. The extension itself is left as it is.
  Turning the extension switch off no longer disables an extension that
  Bitwarden passkeys still uses.
- **The subtitle** says where it stands: not installed, turned off, signed out,
  locked (Bitwarden asks you to unlock in its window), or on for the account.
- **The order.** The shim puts Copper's authenticator first inside
  Bitwarden's registered and injected page script (above), so Bitwarden's
  fallback is Copper. A request Bitwarden declines (no vault account, a site in
  its excluded domains, security keys only, Bitwarden's own vault) or one you
  send elsewhere in its window falls through to Copper's passkeys.
- **Its window.** Bitwarden asks in a popup window
  (`chrome.windows.create({type: "popup"})` of `popup/index.html#/fido2`).
  Copper opens an extension's popup of its own page as a real window
  (`Fork/ExtensionPopupWindows.swift`) that WebKit knows as a window of type
  popup with that one tab: `windows.remove` closes it when the sign-in is
  done, closing it yourself is `windows.onRemoved` (Bitwarden then hands the
  request to Copper), and `window.close()` in it closes it. Before, it became a
  tab that stayed open and whose closing Bitwarden never heard of.
- **Origins.** Bitwarden only answers on `https:` pages and
  `http://localhost`; elsewhere Copper's authenticator answers.
- **The window's bounds.** Bitwarden places its window from `windows.get` of
  the browser window; with Copper in the background (or headless) there was
  no main window and no bounds, so `windows.create({left: NaN})` was refused
  and the request failed at once. The browser window is now found without
  being main, and the screen stands in when there is none.
- **One port per page or worker.** Chrome gives every `runtime.onConnect`
  listener of a context the same port; WebKit makes one per listener and
  counts each as open, so when Bitwarden's passkey listener closed the port
  of a page it won't serve (passkeys off, an excluded site), its other
  listeners' copies kept it open and the page's hook never heard
  `onDisconnect` to take itself down. The shim now puts one WebKit listener in
  front of each page's and worker's `onConnect` and gives the extension's
  listeners its port (with none, the port is closed at once, as Chrome finds
  no receiver).
- **The worker** stays up while it owes the page an answer (WebKit's pending
  reply, plus the shim's `background.keep`, five minutes at most). When WebKit
  later unloads an idle Bitwarden worker, its port to each page's hook closes
  and Bitwarden takes its hook down there (as when Chrome stops a worker);
  Bitwarden puts it back in every open tab the next time its worker starts.
- **Off in the same run.** WebKit keeps a script an extension unregistered for
  pages opened later, until Copper quits (its per-pattern injected content
  isn't pruned on unregister). Such a page still gets Bitwarden's hook, which
  connects, is refused by Bitwarden's worker and takes itself down at once
  (the port fix above); Copper's authenticator answers. After a relaunch the
  hook isn't injected at all.

## What Copper can and cannot do

- Copper makes a new passkey on each site (in the keychain, or in Bitwarden
  when that is the save target). It cannot use an existing iCloud Keychain
  passkey because WebKit does not hand that credential to an unentitled
  browser; passkeys kept in Bitwarden it can (above).
- Passkeys imported from Chrome through Flow can be stored and used by Copper
  when their private key is available to the import path.
- Keys are local to this Copper installation and its keychain. There is no
  cross-device sync, Bluetooth/hybrid hand-off, or iCloud sync in this build.
- Conditional (autofill) mediation works for sign-in. A site that calls
  `navigator.credentials.get({mediation: 'conditional'})` waits while Copper
  lists that site's passkeys first in the account list under its name or
  password box, beside the saved passwords. Picking one asks for Touch ID and
  answers the waiting request; nothing is signed until you pick. A newer
  conditional request replaces the older one, an abort or leaving the page
  lets it go, and the rows show only while the tab is still on the host that
  asked. Conditional *creation* is still refused. When an extension that
  offers passkey autofill (1Password) hooks the API, its answer is what the
  page sees; a request it passes on reaches Copper's list. A normal
  create/get ceremony always asks for user verification.
- With no credential for the relying party, `get` rejects with
  `NotAllowedError`, the same answer a platform authenticator gives when the
  user has nothing to pick; sites treat it as a cancel and offer another way.
- The authenticator supports ES256 (COSE algorithm `-7`) and discoverable
  credentials. Other algorithms are rejected rather than silently producing a
  credential a site cannot verify.

## Regression checks

```sh
node --test docs/fixtures/passkey-bridge-test.cjs
```

This runs the production page script extracted from its Swift raw string in an
isolated JavaScript context. It covers parent-domain create/get, host defaults,
operation-specific RP fields, option immutability, native error propagation,
transport reporting, non-WebAuthn fallbacks, cancellation, conditional mediation,
a missing bridge, and the extension order: a 1Password-shaped hook installed
after Copper (declines → Copper answers, accepts → Copper not asked), one
installed before it (left in place, offered Copper through its setter), the
deferred reinstall never undoing a later wrapper, and the instance/JSON shapes. It uses only synthetic data, a mock message handler and
Node's built-in test runner: no account, network, browser profile or keychain.
It does not prove a successful live Google login or native signature verification.

```sh
# Build/package the dev app and run the native smoke test:
docs/fixtures/passkey-native-e2e.sh
# Or reuse an already-built dev app:
COPPER_SKIP_BUILD=1 docs/fixtures/passkey-native-e2e.sh
```

The native fixture uses real WebKit, the Swift relay and a localhost server in
a fresh headless test world. It creates one synthetic keychain item scoped to
that world, signs an assertion, verifies its ES256 signature with WebCrypto,
checks the RP hash/user-verification flag, rejects unrelated RP ids for both
create and get, and checks internal-only transport. It then forgets the item
and verifies the count is zero; its exit trap cleans the scoped service and
test-world files on failure as well. It never replaces the installed Copper
app or uses real credentials. Approval is automated **only** in the test world;
a successful run does not validate a real Touch ID prompt or live Google login.

```sh
# A synthetic MV3 extension whose MAIN-world script wraps WebAuthn like 1Password:
COPPER_SKIP_BUILD=1 docs/fixtures/passkey-extension-e2e.sh
```

The extension fixture installs that extension into a fresh headless test world
and opens a localhost relying party. It checks that Copper's authenticator was
in place before the extension's hook ran, that the extension's
`isConditionalMediationAvailable` hook survives, that get/create the
extension accepts never reach Copper (the scoped keychain stays empty), that
declined get/create fall through to Copper and return `PublicKeyCredential` /
`Authenticator*Response` instances, and that a missing credential is a
`NotAllowedError`. It cleans up like the native fixture. It uses no real
extension, so it does not prove 1Password's own background decisions or a
live Google sign-in.

```sh
# The account list in real WebKit, keychain on the probe file stand-in:
COPPER_SKIP_BUILD=1 docs/fixtures/passkey-picker-codes-e2e.sh

# Bitwarden vault passkeys, with a mock `bw` (docs/fixtures/bw-passkey-mock/bw):
COPPER_SKIP_BUILD=1 docs/fixtures/passkey-bitwarden-e2e.sh
```

This one runs a conditional `get` that must wait until its passkey row is
picked from the list under an `autocomplete="username webauthn"` box. It then
imports a CSV login with an `otpauth` column, picks that login, and checks
that the code page's `one-time-code` box fills itself with the right TOTP.
Over SSH the login keychain refuses access ("User interaction is not
allowed"), so run the keychain-backed `passkey-native-e2e.sh` from a local
Terminal, or with `SEARCH_PROBE_KEYCHAIN=file`.


The Bitwarden fixture runs a fresh headless test world with the file stand-in
for the keychain, a loopback MCP port of its own, and `SEARCH_BW_PATH` pointed
at the mock CLI, which answers `bw`'s commands from a JSON file seeded with
synthetic P-256 `fido2Credentials` for `localhost` and logs every call's argv
(an encoded item only as its length), `BW_*` variable names and stdin size. It
checks the Settings/bench listing (metadata only; an EdDSA passkey left out; a
reprompt login not an agent's) and the picker's passkey flag; an `allowCredentials` sign-in with a non-discoverable passkey whose
ES256 signature WebCrypto verifies against the synthetic public key, with RP
hash, UP and UV; discoverable selection through the chooser (non-discoverable
left out); a non-zero counter advanced in authData and the vault (edit on
stdin) and a zero counter left alone; a refused Touch ID → `NotAllowedError`
with no `bw get item`; another RP's passkey never offered; the agent paths
(a backstage tab signs a shared passkey with the chooser and Touch ID set to
refuse, presence only; an unshared one, a UV-required request and a
cross-origin iframe's request are refused with the standard page message and
the reason in the agent's next result; Copper's own passkey in a backstage tab
is refused rather than prompted; `browser_sign_in what=passkey` arms without
reading the vault; an on-screen tab the agent holds stays the person's until
armed, an iframe neither gets nor spends the arm, and an arm is used once);
save-to-Bitwarden (a new login, joining a password-only login, never joining a
login whose fresh copy holds a passkey the cache left out or an organization's
login, a v4 GUID id, a create that lands but reports a timeout kept once, and
the keychain when the vault is locked); counters (two concurrent sign-ins get
consecutive values, UInt32.max saturates, a write-back that loses the passkey
stops further writes); and finally that no private key appears in any bench/MCP output,
calls.log, the Copper log or the world's files. It does not exercise the real
`bw` CLI, a real vault, a real Touch ID prompt or a live site.

```sh
# Bitwarden's own extension (the real one, from the Chrome Web Store) and a
# throwaway account, e.g. on a local Vaultwarden (BWSERVER=http://127.0.0.1:8222):
BW_ACCT=/tmp/acct COPPER_SKIP_BUILD=1 docs/fixtures/passkey-bitwarden-extension-e2e.sh
```

The Bitwarden-extension fixture turns **Bitwarden passkeys** on in a fresh
headless test world (the probe file for the keychain): the extension is
downloaded and enabled, Copper's Bitwarden and save target stay as they were,
and Bitwarden's `enablePasskeys` is on. It signs in once in Bitwarden's popup
(choosing the self-hosted server when `BWSERVER` is set) and checks that
Bitwarden's page hook is registered as `[search-passkeys.js,
content/fido2-page-script.js]`. A `localhost` relying party then creates a
passkey: Bitwarden's window opens as a popup window (not a tab), the passkey
is saved as a login (read back from the server with the `bw` CLI when it is
installed), the window closes and Copper's store stays empty. Signing in with
it through Bitwarden returns the same credential and user handle, and
WebCrypto verifies the ES256 signature over authData‖SHA-256(clientData), the
RP hash and UP. A second create sent elsewhere in Bitwarden's window (**Use
your device or hardware key › Just once**) closes the window and is answered by
Copper's authenticator. Switching off turns Bitwarden's setting off,
unregisters its hook, keeps it out of a new page and leaves the extension
installed; Copper's authenticator creates and signs (verified). Test-world
deviations: Copper's Touch ID sheet answers yes; headless, the page Bitwarden
hands back is sent the focus event a person's return gives it (Bitwarden's
hook waits for focus before falling back); and with an http server the
world's copy of Bitwarden has its "https only" guard (`isDev()`, which on the
fido2 path gates nothing) turned on, since the store build refuses http
servers, then Copper relaunches so the worker reads it. It does not exercise a
real Touch ID or Bitwarden-desktop unlock, an https site, or a live sign-in.

For automated QA, `./bench --world pkqa passkeys answer yes` answers the native
verification prompt in that isolated test world, and `passkeys pick NAME|N|ask`
answers the chooser (`offered` is the rows it last showed). `list`, `count`, and
`forget --id ID` expose metadata only; private key bytes are never returned.
