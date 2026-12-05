# Agent Onboarding — Munch (iOS waiter POS + web split-check)

**Read this first, in this order, before writing any code.**

> You are joining an active project with established conventions. The owner
> (Ferdinand) is the product owner, designer, and GTM — engineering agents
> implement; they do not invent scope. When in doubt: **ask, don't assume.**

---

## 1. Orient (read in this order)

1. **`agent_docs/PROJECT_STATE.md`** — full current state: the three surfaces
   (backend Go/Gin, web React, iOS Swift), what works, what's broken, what's
   missing, and prioritized next asks. *This is your map.*
2. **`agent_docs/FOLLOWUP_PLAN.md`** — the running plan of record: what landed
   (PRs #39–#52), what's next, and hard scope exclusions (no TanStack Start
   migration, no Openpay revival).
3. **`bd ready`** (Beads tracker) — all task tracking lives in beads, NOT in
   markdown TODOs or GitHub Issues. `bd show <id>` for details, `bd update
   <id> --claim` to claim, `bd close <id> --comment "..."` when done.

## 2. The product in one paragraph

Munch replaces legacy restaurant POS systems. **What we sell: the waiter
experience** — staff log in, manage table QR sessions, build orders from the
DB-priced catalog; the iOS app (`ios/`) is the waiter POS product. **What the
commensal gets: the web app** — scan a table QR, no login, live shared check
over WebSocket, claim items, pay their share via Stripe. Pricing is ALWAYS
server-side from `menu_items` (MXN); the client never computes amounts.

## 3. Non-negotiable conventions

- **Beads for all tracking.** File issues for anything that needs follow-up.
  Conservative git policy: do not commit/push/sync unless the current task
  explicitly authorizes it.
- **Env-driven config, no hardcoded URLs.** Web: `frontend/src/config/environment.ts`.
  iOS: flavor xcconfigs → Info.plist → `CoreKit.AppConfig`. Backend: env vars
  (`backend/config/config.go`).
- **Server-side pricing.** Any change that lets a client influence an amount is
  a bug. Amounts come from the DB, Stripe PaymentIntents are created from
  order rows, webhooks reconcile.
- **Verification before claiming done.** Backend: `make test` (go test).
  Web: `make dev` + the verify harness. iOS: `make ios-test` (Swift Testing,
  Tuist; tests must run with no network/Keychain/DB — stub via URLProtocol).
- **Live end-to-end proof for UI/API changes:** use `skills/verify-munch-app/`
  (read its SKILL.md; `munchctl launch/doctor/browser journeys`). Evidence
  lands in a run directory. The isolated backend runs on :18080.

## 4. Architecture map

```
backend/       Go API: main.go (routes), handlers.go, auth.go (JWT/bcrypt),
               stripe_handlers.go, hub.go + client.go (WebSocket hub),
               models.go (GORM: users, qr_sessions, orders, payments,
               item_claims, menu_items), migrations/
frontend/      React 18 CRA + TanStack Query v5 + react-router v7:
               src/App.tsx (9 routes), src/views/*, src/hooks/useQueries.ts,
               src/hooks/useWebSocket.ts, contexts/AuthContext.tsx
ios/           Tuist TMA (see ios/README.md for commands + gotchas):
               App/ (thin shell), Packages/{CoreKit,AuthFeature,TablesFeature},
               xcconfigs Dev/QA/Prod (bundle ids com.munch.pos.dev/.qa/none)
skills/verify-munch-app/   isolated e2e harness (Playwright journeys)
scripts/stagehand/         opt-in Stripe payment smoke (unmerged branch)
agent_docs/                PROJECT_STATE (start here), FOLLOWUP_PLAN,
                           STRIPE_MIGRATION, IOS_APP_PLAN, APPLE_PAY,
                           SECRET_ROTATION
```

## 5. Open project skills (installed, use them)

`.agents/skills/` contains: `swiftui-pro`, `swift-concurrency-pro`,
`swift-testing-pro`, `swiftdata-pro`, `swiftui-ui-patterns`,
`swiftui-view-refactor`, `swiftui-performance-audit`, `swiftui-liquid-glass`,
`swift-security-expert` (Keychain/biometrics/CryptoKit — we store staff JWTs
in Keychain), `beads`, plus 3D skills (`scenekit-product-stages`,
`realitykit-product-stages`) for any future RealityView work.

## 6. Known landmines (from recent sessions)

- **Payments correctness has open P0s** (`bd`: 3k4, 40c, rki) — if you touch
  the payment path, read those first.
- **WS origin check** in `backend/client.go` is web-hardcoded; native clients
  break against it (`ihu`, `zms`).
- **iOS simulator Keychain** requires entitlements embedded in the binary
  (`application-identifier` + `keychain-access-groups` matching values) — see
  `ios/README.md` gotchas before touching signing/Keychain code.
- **Keychain `SecItemUpdate`**: never put `kSecClass` in the update-attributes
  dict (securityd -25303).
- **`docker-compose.prod.yml` is not production-grade**; no HTTPS anywhere in
  the repo. The diner QR flow does not work over plain HTTP.
- **Leaked secrets history**: pre-PR #38 material needs rotation
  (`agent_docs/SECRET_ROTATION.md`). Never commit secrets; never assume
  history is clean.

## 7. How to work here

1. `bd ready` → pick the highest-priority unclaimed issue (P0 first).
2. `bd update <id> --claim`.
3. Read the issue + the files it names; check PROJECT_STATE.md context.
4. Implement with the project's own patterns (flat backend package, TanStack
   Query in web, TMA modules in iOS). Match surrounding style.
5. Prove it: tests + verify harness (journeys) + `make ios-test` if iOS.
6. `bd close <id> --comment "what + proof"`. Report changed files and
   validation. Commit/push/PR only when the task authorizes it.

## 8. Right now, the highest-value work is (2026-12-05)

1. P0 money-path fixes: `3k4` (payment idempotency), `40c` (split vs charge),
   `rki` (WS hub race) — trust before any demo.
2. Deployment story: domain + TLS + a real prod compose/PaaS — the QR flow
   cannot work without HTTPS. This needs the owner's product decisions.
3. CI pipeline (`zya`) + automated tests gate (`iga`).
4. iOS Phase 3 (order-taking loop) — after `ahw` (order idempotency) lands.
5. Cheap wins: doc drift cleanup (Stripe marked "in progress" though #48/#49
   merged 2026-10-21), remove `SentryHelloWorld.tsx` demo component.
