# Munch iOS — Waiter POS App Plan (2026 H2)

Status: proposal, pivot v2. Supersedes the earlier "companion app" framing.
Scope note: written at explicit request (Ferdinand); FOLLOWUP_PLAN's "don't invent scope"
applies until this doc is approved.

## The business (stated 2026-12)

- **What we sell to restaurants: the waiter POS app.** Waiters take orders on their
  phones, logged in with restaurant credentials. This replaces the legacy POS terminals
  restaurants use today.
- **The commensal experience stays a web app** — the QR → live check → claim → pay
  flow we already have. No native diner app.
- The enterprise/staff side is the least mature part of the product today; the client
  (web) experience got the investment so far. The iOS app is where that investment moves.

## Product shape (native app = staff only)

- **Login** with restaurant/staff credentials → JWT (`POST /api/auth/login`, HS256, 24h).
- **Table sessions**: create permanent table QR sessions (`POST /api/qr/create`), see
  active sessions (`GET /api/admin/sessions`).
- **Order taking (the core loop)**: pick table → build order from menu catalog → send
  (`POST /api/pos/order` / `POST /api/orders`, `PUT /api/orders/update` to amend).
  Pricing is server-side from `menu_items` — the app never prices.
- **Menu management** (CRUD `GET/POST/PUT/DELETE /api/menu/items[...]`).
- Live awareness of tables: claims and `payment_confirmed` flow over the existing WS hub;
  admin web views poll today — the native app should join sessions over WS instead.

## Recommended stack (unchanged from research, priorities reordered)

| Layer | Choice | Rationale |
|---|---|---|
| Project generation | **Tuist** | Swift-defined manifests, no pbxproj conflicts; TMA is official |
| Modularity | **Tuist TMA** (feature modules + interface targets) | Feature changes don't recompile dependents |
| Language | **Swift 6, strict concurrency complete**, warnings-as-errors | Compile-time data-race safety |
| UI | **SwiftUI only**, built against the **iOS 26 SDK** | Liquid Glass on system controls for free; glass = navigation layer only |
| Min deployment | **iOS 17** (>90% adoption) | SwiftData; iOS 26 visuals still apply via Xcode 26 build |
| State | **`@Observable` MVVM** (not TCA) | Right size; revisit if order-flow state grows hair |
| Navigation | `NavigationStack` + typed route enums | Deep links (table push, menu deep links) and tests |
| Networking (REST) | **`swift-openapi-generator`** ← needs an OpenAPI spec (see Gaps) | Typed client in sync with the Go API |
| Networking (realtime) | `URLSessionWebSocketTask` on the existing hub protocol | Live table/payment awareness without polling |
| Persistence | **SwiftData for offline order queue + menu cache**; Keychain for JWT | Restaurant Wi-Fi is unreliable — orders must survive it |
| Testing | **Swift Testing** | Suite runs with no network/DB/Keychain |
| Schemes | `Dev` / `QA` / `Prod` via xcconfig, no `#if DEBUG` URLs | Matches `frontend/src/config/environment.ts` convention |

## The POS-specific requirements (this is the product, not polish)

1. **Offline-first order entry.** Build orders locally; queue sends with retry when the
   network returns; UI stays fully navigable offline via cached menu. SwiftData as the
   queue; sends idempotent or dedupable (backend gap, below).
2. **Speed is the feature.** A waiter is standing at a table: order entry must be
   one-thumb-fast — big hit targets, no modal ceremony, menu cached, "send" always
   visible. Measure taps-per-order as a design metric.
3. **Session persistence.** JWT expires in 24h with **no refresh endpoint**; waiters
   should not be logged out mid-shift. Keychain storage + graceful re-auth (Face ID
   unlock of the stored session where possible).
4. **Multi-restaurant reality.** Enterprise side is immature: one restaurant per login
   today. Keep the data model ready for multi-tenant (restaurant id scoping everywhere)
   without building onboarding UX yet.
5. **No kitchen integration exists.** Orders land in the DB; nothing consumes them on a
   ticket-printing/KDS side. Out of scope for app v1, but the order payload should not
   preclude it (course modifiers, notes, seat assignment as plain data).

## Proposed module layout (TMA)

```
ios/
├── Tuist/                      # manifests + ProjectDescriptionHelpers
├── App/                        # thin shell: composition root only
├── Packages/
│   ├── CoreKit/                # models, OpenAPI client, WS client, config, logging
│   ├── OfflineKit/             # order queue, retry policy, menu cache (SwiftData)
│   ├── DesignSystem/           # POS tokens + components (large-target styles)
│   ├── AuthFeature/            # login, session, Keychain, re-auth
│   ├── TablesFeature/          # sessions list, QR create, live table state (WS)
│   ├── OrderFeature/           # the POS order-taking loop (core)
│   ├── MenuFeature/            # catalog browse + admin CRUD
│   └── SettingsFeature/        # venue config, account
└── Tests/
```

Note: no diner modules. The commensal experience stays on the web app as-is.

## Backend gaps this product exposes

1. **No OpenAPI/Swagger spec.** Contract is implicit in `backend/main.go` +
   `handlers.go`. Recommend hand-writing `openapi.yaml` (~12 routes + WS messages) and
   feeding `swift-openapi-generator`; add spec-first lint to the backend later.
2. **Auth lacks refresh/rotation.** 24h HS256 JWT, no refresh endpoint. A waiter app
   needs session longevity: add refresh tokens or sliding expiry.
3. **Order creation is not idempotent.** `POST /api/pos/order` has no client-generated
   idempotency key; offline retry can double-send orders. Add an idempotency key or
   accept a client-generated order UUID.
4. **WS Origin check** (`backend/client.go`) is web-hardcoded; native clients need an
   allowlist/token policy.
5. **Admin reads poll via TanStack Query** (`refetchInterval`); the native app joining
   the hub is new load/behavior on the WS path — confirm the hub handles staff viewers.

## Suggested phases

1. **Scaffold**: Tuist TMA workspace, xcconfig schemes, Swift Testing wiring, CoreKit
   skeleton (config, logging, auth client).
2. **Login + tables**: JWT auth flow, Keychain session, session list, QR create.
3. **Order loop (the product)**: menu cache, offline order building, send queue, table
   live state over WS.
4. **Menu admin**: catalog CRUD screens.
5. **CI + TestFlight**; field pilot with one restaurant.
6. **Later**: Apple Pay-at-table / Stripe Terminal, kitchen/KDS integration, refresh tokens.

Track execution in **beads** (`bd`), not this doc.
