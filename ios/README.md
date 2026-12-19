# Qwenzy for iPhone

A small native app that does what the phone page does, plus the one thing the page can't do: **hands-free talk that
keeps going with the phone locked**. Safari stops a web page's microphone when the screen locks, but a native app with
iOS's background-audio mode keeps it running.

It talks to the same server and API as the phone page (`web/app.py`), so nothing changes on the server:

- **Pairing:** scan the QR from `qwen-session web` (or copy the link and tap *Paste link*). Same one-device lock as the
  page. Each new session has a new link, so you scan once per session.
- **Hands-free:** tap the mic, then lock the phone if you like. It listens, notices when you stop (same rule as the
  page: speech above the room's noise, then 1–4 s of quiet, set in the ⋯ menu), sends what you said, plays Qwen's reply
  sentence by sentence, then listens again. A beep marks each turn.
  - Echo cancelling is on, so Qwen's own voice shouldn't trigger it. Headphones work best.
  - A phone call pauses it; it picks up again after the call.
  - The lock screen's play/pause turns it on and off.
- **Billing:** in the last 10 minutes of each paid hour it beeps twice and says how long is left, as well as showing it.
- **End:** deletes the server, as on the page.
- Typing, picking a chat and switching EN/NO work as on the page.

## Building it

There's no Mac needed: GitHub builds it on a macOS runner (free for public repos). The Xcode project is generated from
`project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen), so no `.xcodeproj` is committed.

Every push that touches `ios/` runs a compile check (no signing, no secrets): `.github/workflows/ios.yml`.

### To TestFlight (one-time setup)

You need a paid Apple Developer account.

1. **App Store Connect API key** (Users and Access → Integrations → App Store Connect API, role *App Manager* or
   *Admin*). Keep the `.p8` file.
2. **A private git repo for signing** (empty is fine). `match` stores the certificate and profile there, encrypted.
   Make a fine-grained GitHub token that can read and write that repo.
3. **In this repo's GitHub settings** (Settings → Secrets and variables → Actions):

   | Secret | Value |
   |---|---|
   | `APPLE_TEAM_ID` | your 10-character team id |
   | `APP_STORE_CONNECT_API_KEY_ID` | the key's id |
   | `APP_STORE_CONNECT_API_ISSUER_ID` | the issuer id shown above the keys |
   | `APP_STORE_CONNECT_API_KEY_CONTENT` | the whole `.p8` file, as text |
   | `MATCH_GIT_URL` | `https://github.com/<you>/<certs-repo>.git` |
   | `MATCH_GIT_BASIC_AUTHORIZATION` | base64 of `<github-user>:<token>` |
   | `MATCH_PASSWORD` | any long passphrase (it encrypts the certs repo) |

   | Variable | Value |
   |---|---|
   | `IOS_BUNDLE_ID` | your own bundle id, e.g. `com.yourname.qwenzy` |
   | `IOS_TESTFLIGHT_ENABLED` | `true` |
   | `CERTS_BRANCH` | optional: a branch of the certs repo, if it already holds another app's signing |

4. **Actions → iPhone app → Run workflow** with *bootstrap* ticked. It registers the bundle id and creates the signing
   profile.
5. **In App Store Connect**, create the app (My Apps → + → New App) with that bundle id. The name has to be unique on
   the App Store, so "Qwenzy" may be taken; anything works, it only shows in TestFlight.
6. **Run workflow** again without *bootstrap*. The build shows up in TestFlight after Apple processes it (usually
   10–30 minutes). Add yourself as an internal tester once; internal testing needs no review.

After that, each *Run workflow* puts a new build on TestFlight.

## What still needs a real test

Written without a Mac, so it has only been compile-checked by CI. Not yet tried on a phone:

- hands-free with the phone locked for a long stretch
- echo cancelling with the loudspeaker (does Qwen's voice trigger a new turn?)
- picking up again after a phone call, and Bluetooth headsets
- the spoken billing warning
