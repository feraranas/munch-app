# Munch POS — iOS Waiter App

The native app **is the product**: a waiter-facing POS that replaces legacy
restaurant terminals. Waiters log in with restaurant credentials and take
orders at the table. The commensal (QR diner) experience remains the web app.

Plan & decisions: [`../agent_docs/IOS_APP_PLAN.md`](../agent_docs/IOS_APP_PLAN.md)

## Layout (Tuist TMA)

```
ios/
├── Project.swift                  # all targets + Dev/QA/Prod schemes
├── Tuist/Package.swift            # external SPM deps (empty in phase 1)
├── Tuist/ProjectDescriptionHelpers/  # Munch.library() module factory
├── App/                           # thin app shell (composition root only)
├── Packages/CoreKit/              # config, logging, auth client, JWT
├── Tests/AppTests/                # app-level smoke tests
└── xcconfigs/                     # Base + Dev/QA/Prod flavors
```

Add a feature module with `Munch.library(name: "OrderFeature")` + one
directory pair under `Packages/<name>/{Sources,Tests}`.

## Commands (from repo root)

```
make ios-generate   # tuist generate --no-open (xcodeproj is not committed)
make ios-build      # simulator build (scheme MunchPOS-Dev)
make ios-test       # Swift Testing suite on simulator
make ios-clean      # remove generated artifacts
```

Requires Tuist (`brew install --cask tuist`) and Xcode 26.

## Conventions

- **Swift 6 strict concurrency, warnings-as-errors** — enforced in
  `xcconfigs/Base.xcconfig`, plus `SWIFT_VERSION=6.0` set as Tuist *base*
  settings (Tuist's recommended defaults would otherwise pin Swift 5).
- **No backend URLs in Swift.** Flavor xcconfigs inject
  `MUNCH_API_SCHEME`/`MUNCH_API_HOST`/`MUNCH_API_PORT` into Info.plist;
  `CoreKit.AppConfig` composes the URL. (Full URLs are impossible in
  xcconfigs — `//` starts a comment.)
- **Auth** mirrors `backend/auth.go`: `POST /api/auth/login`
  `{username,password}` → `{token,username,role}` (JWT, 24h, no refresh yet).
- **Tests** are Swift Testing and run with no network/Keychain/DB
  (`AuthClientTests` stubs via `URLProtocol`).

## Live end-to-end (verified)

Login → Tables → create QR session works against the real Go backend
(`verify_admin` / seeded via the `verify-munch-app` skill's recipe; Dev
scheme rebuilt with `MUNCH_API_PORT=18080` to point at the isolated
backend). Session persists across launches via `KeychainSessionStore`.

## Gotchas learned during scaffolding (for future agents)

- **Keychain `SecItemUpdate`**: the update-attributes dict must NOT contain
  `kSecClass` (it's a search key) — securityd rejects the call with
  -25303 "attribute class not found in class genp".
- **Keychain on simulator** needs entitlements embedded in the binary:
  `application-identifier` and `keychain-access-groups` with matching
  values (see `App/MunchPOS.entitlements`; xcodebuild embeds them via the
  `-Simulated.xcent` `__TEXT` section even though the ad-hoc signature
  shows an empty dict). TODO(ios): team-signed device builds will use
  `$(AppIdentifierPrefix)`-prefixed groups instead.
- **App Transport Security**: plain `http://localhost` (Dev backend) is
  blocked unless `NSAllowsLocalNetworking` is set (Info.plist via
  `Project.swift`). QA/Prod are https and unaffected.
- **Wire-format mismatches to watch**: `GET /api/admin/sessions` wraps the
  array in `{"sessions": [...]}`; `POST /api/qr/create` uses camelCase
  (`tableNumber`, `qrId`) while admin sessions is snake_case
  (`table_number`, `has_order`). Both mirrored in `CoreKit.SessionsClient`.

## Gotchas learned during scaffolding (for future agents)

- Tuist 4.2 `sources:`/`resources:` need explicit `/**` globs; a plain
  directory path silently resolves to *zero files*.
- Xcode 26's `ENABLE_DEBUG_DYLIB` breaks TEST_HOST loading of unit test
  bundles in generated projects — disabled in `Base.xcconfig`.
- Tuist's recommended build settings override xcconfig values, hence the
  base `SWIFT_VERSION` override in `Project.swift`.
- `StubProtocol` in tests reads request bodies via `httpBodyStream`
  (URLSession moves POST bodies off `httpBody`).
- Bundle-id flavoring: Tuist's explicit `bundleId:` outranks flavor
  xcconfigs, so per-configuration overrides live in the app target's
  `settings:` (Dev/QA/Prod install side-by-side as
  `com.munch.pos.dev` / `.qa` / bare).
- In `Target.target(...)`, `dependencies:` must precede `settings:` (Swift
  argument-order rule for that init).
