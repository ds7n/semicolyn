# Semicolyn

[![CI](https://github.com/ds7n/semicolyn/actions/workflows/ci.yml/badge.svg)](https://github.com/ds7n/semicolyn/actions/workflows/ci.yml)
[![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0--only-blue.svg)](LICENSE)
![Platform: iOS / iPadOS](https://img.shields.io/badge/platform-iOS%20%7C%20iPadOS-lightgrey.svg)

**An iOS SSH / mosh terminal client built for touch.** Semicolyn's wager is that
terminal work can feel native on a phone: a customizable key bar with macros,
gestures that drive plain tmux windows and panes on every transport, an
on-device predictor that learns your vocabulary, and security-first credential
handling. Syncing hosts between devices is planned, not built yet.

> The name **semicolyn** is a respell of *semicolon*, the `;` that chains one
> shell command into the next. The everyday punctuation of the command line,
> reimagined for touch.

**Status:** on TestFlight, working toward 1.0. SSH and mosh connections (password,
public-key and keyboard-interactive sign-in), plain tmux driven by gestures, a
customizable key bar, themes, an on-device predictor and VoiceOver support are
built. The protocol and logic tiers are Linux-tested; the app shell is validated
by macOS CI, which also archives, signs and uploads each TestFlight build.
→ **Architecture:** [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)

## What makes it different

- **Touch-native terminal UX**, a customizable key bar (Esc pill, arrow pad,
  sticky and lockable modifiers, macros, swipe-for-second-character keys),
  iOS-native selection, and a space-bar trackpad for moving the cursor.
- **Gesture-driven tmux**: plain tmux on SSH and Mosh, driven
  by swipes, taps, long-presses and hardware-keyboard shortcuts through private
  key bindings (your own tmux keys stay untouched), with a raw-shell fallback
  when tmux is missing or turned off.
  While the app shows a light theme it lists its tmux client in the
  `@semicolyn_light` option, so a config shared with a dark desktop can pick
  colors per client: `#{?#{m:*|#{client_pid}|*,#{@semicolyn_light}},light,dark}`.
- **On-device predictor**, learns your command vocabulary with Count-Min Sketch
  + Bloom filters (a lossy frequency fingerprint, never recoverable text),
  ranks it with bundled English and command dictionaries, and harvests just-seen
  tokens from command output. Write-time privacy filter keeps secrets out of the model.
- **Security-first, zero-telemetry**, no analytics, crash reporting, ads, or
  third-party SDKs. Saved hosts are encrypted on the device, and keys and
  passwords live in the Keychain. Erase All Data removes everything the app stores on the device; iCloud Keychain items are kept unless you choose to delete them too.
- **Post-quantum SSH**, `mlkem768x25519` PQC key exchange in the Tier-1 allowlist.
- **Open source**, GPL-3.0. Planned Supporter extras (themes and icons) are cosmetic only, with no feature paywall.

## Architecture

A Rust SSH core (`crates/semicolyn-ssh-core`, russh) is exposed to Swift through a
UniFFI XCFramework. The Swift splits into a **platform-agnostic, Linux-tested**
tier (`Sources/SemicolynKit/`: model, storage, tmux launch and gestures, predictor) and
a **thin Apple-gated** tier (`App/`, SwiftUI, SwiftTerm, Keychain),
so the maximum surface stays testable off-Mac. Full diagram, rationale, repo
layout, and the spec/plan map: **[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)**.

## Quickstart

The platform-agnostic tier runs in a Docker dev image (Swift 6.1 + Rust), no
Mac required:

```bash
docker compose build dev
docker compose run --rm dev swift test                 # SemicolynKit + SeedKit
docker compose up -d sshd sshd-legacy                   # SSH fixtures for integration tests
docker compose run --rm dev cargo test -p semicolyn-ssh-core
```

The Apple-gated tier (XCFramework + iOS app) needs macOS + Xcode and is also run
in CI on macOS runners; see [docs/mvp-app-testing.md](docs/mvp-app-testing.md) to build and run the app.

## Contributing

Early-stage solo project with a locked, spec-driven design. To get oriented:
read this README, then [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and
[docs/brainstorming-decisions.md](docs/brainstorming-decisions.md) before any code. The platform-agnostic tier (`crates/`,
`Sources/SemicolynKit/`) is fully buildable and testable on Linux via the
quickstart above, start there. Please open an issue before a large PR so it can be
checked against the locked design.

## Privacy

Semicolyn collects no data: no accounts, analytics or tracking. See the
[privacy policy](PRIVACY.md).

## License

[GPL-3.0-only](LICENSE), copyright **True Positive LLC**, plus an
[`LICENSE.IOS`](LICENSE.IOS) App Store covenant (so the GPL app can be distributed
on the App Store, following Blink's precedent). Source files carry SPDX headers and the
project is REUSE-compliant.
