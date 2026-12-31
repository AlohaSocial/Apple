# 03 — Authentication and accounts

## 1. The problem this solves

Mastodon's client protocol has no way to be told about a non-root API base.
Every client builds `https://<host>/api/v1/…` from the host a person types.

Nextcloud registers its routes under the app prefix, so they live at
`https://<host>/index.php/apps/social/api/v1/…`. Nextcloud's merged
PR #2250 ships Apache and nginx rules that internally proxy `/api` and `/oauth`
to the app — internally rather than by redirect, so the `Authorization` header
survives — plus a setup check that warns an administrator when the rules are
missing.

Those rules are **administrator-configured**. Many instances will not have them.
Aloha Social therefore **probes for the API base and stores it per account.**

This is the single most important thing to get right, because it is the
difference between "works with my Nextcloud" and "doesn't".

## 2. API base discovery

Given what a person typed (`cloud.example.com`, `https://cloud.example.com/`,
`cloud.example.com/nextcloud`, or `@alice@cloud.example.com`):

1. **Normalise.** Strip a leading `@handle@`. Strip whitespace. Lowercase the
   host. Default the scheme to `https`. Keep any path the person typed as a
   *hint* but do not assume it. Reject anything that is not a valid host.

2. **Candidate bases**, tried in order:

   | # | Candidate | Why |
   |---|---|---|
   | 1 | `https://<host>/` | Root. Real Mastodon, and Nextcloud with the rewrite rules. |
   | 2 | `https://<host>/index.php/apps/social/` | Nextcloud, no rewrite. |
   | 3 | `https://<host>/apps/social/` | Nextcloud with pretty URLs and no rewrite. |
   | 4 | `https://<host><typed path>/` | If the person typed a path, e.g. a Nextcloud in a subdirectory. |
   | 5 | `https://<host><typed path>/index.php/apps/social/` | Both of the above. |
   | 6 | user-entered override | Advanced field, see §3. |

3. **Probe** each candidate with `GET {candidate}api/v2/instance`, falling back
   to `api/v1/instance/` on 404. A candidate qualifies when the response is 200
   **and** decodes as an Instance entity with a non-empty `uri`/`domain`.
   Probes run **concurrently** with a 5-second per-candidate timeout; the
   lowest-numbered success wins. Total discovery budget: 10 seconds.

4. **Cross-check** with `GET https://<host>/.well-known/nodeinfo/2.1`
   (falling back to `2.0`), which Nextcloud serves at the true domain
   root regardless of the rewrite. This gives `software.name` and
   `software.version` and is what sets `ServerCapabilities.softwareName`.
   A nodeinfo failure is not fatal.

5. **Store** the winning base on the account. Every request for that account is
   built against it. Nothing in the app ever assumes the root.

6. **Re-probe** if any request against the stored base returns 404 for a route
   that should exist — an administrator may have added or removed the rewrite.
   Re-probe at most once per hour per account, and never in a loop.

### WebFinger

For "open this handle" flows, `https://<host>/.well-known/webfinger?resource=acct:user@host`
is served at the true root on Nextcloud. Use it to resolve a handle to a
profile URL before falling back to `/api/v2/search?resolve=true`.

### Failure UI

If no candidate answers, the sign-in screen says so in one line under the
field ("No Nextcloud or Mastodon server answered at that address.") and keeps
what was typed. Under it, small and muted: **Copy setup instructions for the
admin** — the Apache/nginx snippet from Nextcloud's own documentation, for
whoever runs the server — and the **Advanced** disclosure (§3). The candidates
that were tried go to the log (`signin` category), not the screen, and there is
no "Try again": Continue tries again. This is a genuine outcome for a
self-hoster and must not read like a crash.

## 3. Advanced: manual base override

Behind a small "Advanced" disclosure that appears with a sign-in failure: a
single text field, "API address". Typing a value skips discovery and uses the
base the instance answers under (normalised to end in `/`), then goes on to
the web login like Continue does. Stored with the account. Documented as
unsupported.

## 4. OAuth 2 with PKCE

Nextcloud implements the authorisation-code grant with PKCE
(`code_verifier` on the token exchange), advertises
`/.well-known/oauth-authorization-server`, supports both
`client_secret_post` and `client_secret_basic`, and stores authorisations in a
table of their own — so **one registered app can hold many tokens**, and a
second person signing in no longer revokes the first. Revoking one token no
longer signs everybody out. Aloha Social relies on all of this.

### Flow

1. **Discover** `GET {base}.well-known/oauth-authorization-server` where
   available; use its `authorization_endpoint`, `token_endpoint`,
   `revocation_endpoint` and `code_challenge_methods_supported`. Fall back to
   `{base}oauth/authorize`, `{base}oauth/token`, `{base}oauth/revoke` and assume
   `S256`.

2. **Register** once per instance:
   ```
   POST {base}api/v1/apps
     client_name    = "Aloha Social"
     redirect_uris  = "alohasocial://oauth-callback"
     scopes         = "read write follow push"
     website        = "https://github.com/<owner>/AlohaSocial"
   ```
   The response carries `client_id`, `client_secret`, `redirect_uri` and an
   empty `vapid_key` (there is no Web Push here — that empty string is the
   server telling the client not to ask).

   Cache `client_id`/`client_secret` **per instance host** in the Keychain and
   reuse them for every subsequent account on that host. Re-register on a 401
   from the token endpoint.

   Note `redirect_uris` accepts several, newline-separated in one field, and
   Nextcloud splits on newlines. Send one.

3. **Authorise** via `ASWebAuthenticationSession` (iOS, iPadOS, macOS and
   visionOS; tvOS has no web authentication session and signs in with an
   out-of-band code, and the watch app never authenticates on its own — see §7):
   ```
   GET {authorization_endpoint}
     ?response_type=code
     &client_id=…
     &redirect_uri=alohasocial://oauth-callback
     &scope=read+write+follow+push
     &state=<32 bytes base64url>
     &code_challenge=<S256(verifier)>
     &code_challenge_method=S256
   ```
   `prefersEphemeralWebBrowserSession = false` so an existing Nextcloud session
   is reused — this is the difference between one tap and typing a password.

4. **Exchange**:
   ```
   POST {token_endpoint}
     grant_type    = authorization_code
     code          = …
     client_id     = …
     client_secret = …
     redirect_uri  = alohasocial://oauth-callback
     code_verifier = …
   ```
   Note there is deliberately **no `scope` parameter** on this request — RFC
   6749 §4.1.3 has none, and Nextcloud refuses requests that send one
   against a stale app row. Do not send it.

   A code is spent in the same statement that writes the token, so a duplicated
   exchange fails safely. Never retry an exchange automatically.

5. **Verify** with `GET {base}api/v1/accounts/verify_credentials` to get the
   account entity, and `GET {base}api/v1/apps/verify_credentials` to confirm the
   token names this app.

6. **Store** and run capability detection.

### Scopes

Request `read write follow push` always. `push` costs nothing on a server with
no Web Push and is needed on servers that have it. Nextcloud checks
granular scopes on several routes (`read:lists`, `read:notifications`,
`write:notifications`, `read:stories`, `write:stories`), all of which are
covered by the coarse grants.

### Revocation

Signing out calls `POST {revocation_endpoint}` with `client_id`,
`client_secret` and `token`, then deletes everything local for that account —
Keychain entry, SwiftData rows, cached media, drafts, widget timeline entries.
A revocation failure does not block local sign-out, but is retried once on next
launch.

## 5. Token storage

- Access tokens, client ids and client secrets live in the **Keychain**,
  `kSecClassGenericPassword`, access group
  `$(AppIdentifierPrefix)social.aloha.app` so the share extension and
  widgets can read them.
- `kSecAttrAccessible = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
  **`ThisDeviceOnly` is deliberate**: tokens must not sync to iCloud Keychain
  or transfer in an encrypted backup to a different device.
- Service: `social.aloha.app.token`; account key:
  `<accountUUID>` (not the handle, which can change).
- Non-secret account metadata (handle, display name, avatar URL, API base,
  capabilities) lives in SwiftData, not the Keychain.
- Nothing is logged that contains a token, a code, or a verifier. The network
  logger redacts `Authorization`, `client_secret`, `code`, `code_verifier` and
  `access_token` unconditionally.

## 6. Multi-account

- Unlimited accounts, any mix of servers. The same handle on two servers, or
  two accounts on one server, are distinct — keyed by a client-generated UUID.
- Every model row, cache entry, draft, and widget entry carries `accountID`.
  There is no global timeline table.
- Exactly one **active account** at a time in 1.0. Switching is a first-class
  gesture: long-press the avatar in the navigation bar (iOS), a menu in the
  sidebar (iPad/Mac), the account row in Settings.
- Switching must be instantaneous from cache: the new account's cached home
  timeline paints before any network call.
- Per-account settings: default visibility, default language, default sensitive,
  NSFW/expand-media policy, autoplay preference, notification preferences,
  which modes appear and in what order.
- A background poll runs for **every** signed-in account, not only the active
  one, so the unread badge is accurate. Non-active accounts poll at a longer
  interval — see [08-notifications-sync.md](08-notifications-sync.md) §3.
- An account whose token is revoked stays in the list, marked, with its cache
  intact, until the person removes it or signs in again.

## 7. Per-platform authentication

| Platform | How |
|---|---|
| iOS / iPadOS / macOS / visionOS | `ASWebAuthenticationSession` as above. |
| tvOS | `ASWebAuthenticationSession` is not available. Use the **device-code style handoff**: show a QR code and short URL for the instance's authorise URL with the app's `client_id`, and poll `{base}api/v1/accounts/verify_credentials` against a token the phone app hands over via the shared iCloud keychain… **which is not available** (`ThisDeviceOnly`). Therefore: tvOS signs in by showing a QR code that opens the authorise page on a phone, where the person copies the resulting out-of-band code (`urn:ietf:wg:oauth:2.0:oob`, which Nextcloud's OAuth controller supports) and pastes it into the TV with the iPhone's Apple TV keyboard. The code is sixty mixed-case characters and lives ten minutes (`ClientService.php`), so typing it with the remote is not a path. A phone-to-TV relay that removes the copy step is proposed in [15-upstream-proposals.md](15-upstream-proposals.md). |
| watchOS | Never authenticates. Receives the active account's token and API base from the phone over `WatchConnectivity` on pairing and on token change, and stores it in the watch's own Keychain with the same accessibility class. |

tvOS's out-of-band path depends on Nextcloud honouring
`urn:ietf:wg:oauth:2.0:oob` as a redirect URI, which its `OAuthController`
does (`denyUrl` and `authorizing` both special-case it). Real Mastodon supports
it too. If an instance rejects it, tvOS falls back to a message asking the
person to sign in on another device — tvOS is the lowest-priority target.

## 8. Sign-in screen

One screen, then the server's own web login. That is the whole of signing in
(`SignInView`).

It used to be seven steps: two intro pages, a server step, a "found your
server" card, a terms sheet, a sign-in sheet that showed the server again
with its rules, and a feed choice after the web login. Each asked something
the address had already answered, or something better left to Settings.

**The screen.** A centred column (at most 360 pt wide) with lots of room
around it: the app's mark, one line — "A calmer client for the social web." —
a single field (placeholder `cloud.example.com or @you@cloud.example.com`;
a handle names its server) and one prominent **Continue**. Below it, small
and muted: "Works with Nextcloud and Mastodon servers.", "By continuing you
agree to the community rules." — the line is a button, with "community
rules" in the accent colour, that opens the rules read-only in a sheet — and **What's a server?**, a popover saying that a server is where
the account lives, that accounts are created on the server, and that Aloha
Social has no account of its own. Nothing else is prominent; there is no
card, server summary, server rules, "Create an account" or "Use a different
server".

**Continue** (or Return) records the terms agreement (docs/11 §1.5), probes
the address (§2) and goes straight on to the web authorisation (§4) — no
"found" stop and no second "Sign in" tap. While it works the field is
disabled and the button itself shows a spinner and "Connecting…"; there is no
separate probing screen. Continue is never shown disabled (a faded button
fails contrast); with the field empty it moves the focus there instead.

**Failures** are one line under the field, with the field kept (§2, Failure
UI); editing the address clears the line. Closing the web login is not a
failure: the screen comes back quietly with the address still filled in.

**After signing in** the app opens. Every feed the server supports is on —
there is no "Which feeds do you want?" sheet — and Settings → Feeds changes
them. (The `aloha.chosenModes` key that sheet wrote is no longer read; the
feeds themselves were always stored in the account's settings.)

**Add account** (Settings, the account menu, the Mac's Account menu) opens
the same screen as a sheet titled "Add account", with Cancel in the toolbar;
on the Mac it is a compact sheet. With no account yet the window already is
this screen, so the request opens nothing more.

**Sign in again** (an expired account) opens the same sheet, which goes
straight to the server the account signed in at and on to its web login by
itself, with one line above the field: "Sign in as @handle to continue. Your
posts and drafts are still here." If that is cancelled, Continue starts it
again.

The introduction pages (two pages with mockups) are no longer part of signing
in; they remain as the tour in Settings → About → Show the introduction
(docs/05 §11).

## 9. Finding a server in the Aloha Directory

"Don't have an account yet?" leads to a list of servers inside the app
(`DirectoryView`), from the signed list the Aloha Directory publishes for it.
There is no such entry on Apple TV or Apple Watch.

**The files.** `https://directory.aloha.social/lists/v1/keys.json` and
`…/servers.json`, both fetched when the screen opens and at no other time. The
requests carry no cookie, account, entity tag or language (`DirectorySession`).
Filtering and ordering happen on the device. Logos are not loaded; a card shows
the server's initial.

**What is trusted.** The signature, not where a file came from
(`DirectoryListVerifier`, with CryptoKit's Ed25519):

1. `keys.json` has to be signed by the root key pinned in the app
   (`DirectoryRootKeys`), `servers.json` by a key `keys.json` has as active and
   whose `not_after` has not passed. The signature is checked over the exact
   payload bytes before anything in them is read. An envelope over 8 MB is
   refused.
2. A list has to have a higher serial than the one kept, so an old list with a
   server that has since been removed cannot come back. No list ships with the
   app; the first one may have any serial.
3. The signed envelopes are what is kept (`DirectoryListFiles`), and they are
   verified again on every load. A key set that revokes the key of the kept
   list therefore drops the list and its serial with it, also when it leaves no
   active key at all.
4. After a signature or serial failure both files are fetched once more. Then
   the kept list stays in use, marked as not refreshed; without one the screen
   says that the list could not be loaded. Nothing of a list that does not
   verify is shown, and the failure is not reported anywhere.
5. Past its `expires_at` a list is marked as possibly out of date. 90 days
   after it was issued it is no longer shown.

**What an entry may contain.** Its texts were written by strangers: they are
shown as plain text of limited length, without control characters. Links have
to be https. An entry whose `domain` is not a plain host name is left out.
`atproto.enabled` has to be `true` for "Works with Bluesky"; anything else is
"No Bluesky".

**The order.** Servers that can be joined now, then those that share the
device's first language, then featured ones, then `weight * balance`, then the
name. The first that can be joined is marked "Suggested". Full and closed
servers stay at the end; they can be read about, not joined.

**Choosing one** first asks that server's `/api/v2/instance` whether
`registrations.enabled` is still true (also at `index.php/apps/social/`, §2).
If not, the list says so beside the server. If so, the server's screen offers
"Create an account", which opens `registrations.url` in the browser when that
is an https page on the same host, and "I already have an account", which puts
the address in the field and continues as if it had been typed (§8).

The website and the address field are offered in every state, the empty list
included.
