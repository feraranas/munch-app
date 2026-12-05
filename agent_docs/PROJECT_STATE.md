# Munch — Project State Briefing (2026-12-04)

Written for the project owner (IC5 owning eng + product + design + GTM).
Read alongside: `agent_docs/FOLLOWUP_PLAN.md` (what's done), `agent_docs/IOS_APP_PLAN.md` (iOS plan),
beads tracker (open work). This doc reflects **main @ 2026-10-21** plus the `ios/` work.

---

## 1. The product in one paragraph

Munch replaces the legacy restaurant POS. **What we sell to restaurants: the
waiter experience** — staff log in, manage table QR sessions, build orders from
the DB-priced catalog, and (future) take orders from their phones. **What the
commensal gets: a web app** — scan the table QR, no login, live shared check,
claim items, pay their own share by card (Stripe). Pricing is always
server-side (MXN centavos); the client never computes amounts.

## 2. The three surfaces

| Surface | Stack | State |
|---|---|---|
| **Backend** | Go/Gin (flat `package main`), GORM, Postgres/SQLite, WS hub, Stripe PaymentIntents + webhook, Datadog APM, zerolog | Core flows work locally; money-path has open P0s; not deployed anywhere |
| **Web app** | React 18 CRA + TS + Tailwind, TanStack Query v5, react-router v7 | All diner + staff flows implemented; **zero tests**; CRA is unmaintained (audit backlog) |
| **iOS app** | Swift 6 / SwiftUI / Tuist TMA (`ios/`) | Phase 1–2 done: login + Keychain session, table sessions, QR create. **Order-taking (the product core) not started.** |

## 3. Feature matrix

### Working end-to-end locally (verified via tests + verify harness)
- Staff JWT auth (`/api/auth/login`, bcrypt, 24h HS256) + web `ProtectedRoute`
- Menu as data: `menu_items` table, seed, staff CRUD API + `/admin/menu` UI
- QR sessions: create via API/`/admin/qr`, permanent table QRs, `checkUrl` per session
- POS: `/admin/pos` + `/admin/table/:tableId/pos`, server-priced orders
- Diner flow: `/check/:orderId` live check over WS, durable item claims (45m TTL,
  reclaim on disconnect), split pay via Stripe PaymentIntents
- Payments: client_secret from DB amount, webhook (verified, idempotent),
  `$10 MXN` min, local mock path when keys absent
- iOS: login → tables → QR create (live-verified against the Go backend)

### Partially there
- Observability: Datadog/Grafana/Loki wired in **dev compose only**
- Verification: ~1.1kL backend tests (payments/claims/menu), 1 of ~5 Playwright
  journeys, opt-in Stagehand smoke on an **unmerged** branch
- Apple Pay: designed (`agent_docs/APPLE_PAY.md`), deferred until Stripe cutover is live

### Missing (blocks selling)
- **HTTPS + domain** — the QR diner flow cannot work on phones over plain HTTP
- **Production deployment story** — `docker-compose.prod.yml` is not viable
  (hardcoded `localhost:8080` build arg, no DB service/volume, no restart policy)
- **CI/CD** — no pipelines at all (bead `zya`, `iga`)
- **Multi-tenancy / restaurant onboarding** — one DB, no tenant scoping, no signup
- **Order lifecycle ops** — refunds, receipts, RBAC tiers, audit trail (bead `866`)
- **iOS order-taking loop** — the actual product for waiters

## 4. Engineering health

**Payments/money-path bugs (open, someone already triaged):**
- `3k4` P0 — payments not safely idempotent (needs unique constraint + webhook reconciliation)
- `40c` P0 — bill split does not match the charge (server-authoritative allocations)
- `rki` P0 — WS hub concurrent map race
- `g9h`/`ukt`/`izx` P1 — order totals ignore qty, paid lines deletable, duplicate-line deletion wipes all
- `84a` P1 — migrations need consolidation; POS order creation not transactional; payment constraints

**Debt/platform:**
- `zya` P1 — broken prod Docker image + no CI
- `iga` P1 — automated tests (backend/frontend/one e2e) as a gate
- `2th` P2 — CRA (`react-scripts`) is unmaintained; migration deferred (do not start without a decision)
- `mev` P2 — Docker bootstrap users schema mismatch
- Security: leaked Openpay/JWT material in git history — `agent_docs/SECRET_ROTATION.md`
  rotation still pending; Openpay keys to revoke now that Stripe landed

**iOS backend gaps:** `ahw` P1 order idempotency (double-send on offline retry),
`3t7` P2 JWT refresh (waiter logged out mid-shift), `zms` P2 WS origin policy for native clients.

**Doc drift (fix cheap, do early):** `AGENTS.md` and `STRIPE_MIGRATION.md` say Stripe
is "in progress on `feat/stripe-payment-element`" — it **merged** (#48, #49) on 2026-10-21;
that branch no longer exists.

## 5. Business / GTM state (the honest page)

- **Nothing is deployed.** No domain, no TLS, no hosting, no pipeline. The product
  works on laptops in docker-compose, full stop.
- **No pilot customer, no pricing, no branding/design system.** Landing page exists
  (Spanish copy) but is local-only.
- **Stripe ops prerequisites** (per `STRIPE_MIGRATION.md`): MX account KYC, live
  keys, webhook endpoint config, then Apple Pay enablement in the Dashboard.
- **The sales pitch depends on two things that don't exist yet:** a URL a
  restaurant can be shown, and an iOS app that actually takes orders.

## 6. Suggested next asks (priority order)

1. **P0 money-path fixes** (`3k4`, `40c`, `rki`) — trust before any demo; these are
   also the highest-quality test targets we have.
2. **Deploy decision** — domain + TLS + a real prod compose (or PaaS). This is a
   product decision (which host? which region?) plus engineering. Without it, no
   restaurant can ever scan a QR.
3. **CI pipeline** (`zya`) — go test + frontend build + `ios-test` + verify journeys;
   becomes the gate for everything after.
4. **Stripe ops** — KYC/live keys/webhook (calendar work, not code).
5. **iOS Phase 3: order-taking loop** — after `ahw` (idempotency) lands.
6. **Doc drift cleanup** (30 min): AGENTS.md / STRIPE_MIGRATION.md headers.
7. Later: `2th` CRA migration decision, `866` ops features, accessibility pass.

## 7. Where the code lives (map)

```
backend/          Go API: main.go (router), handlers.go, auth.go, stripe_handlers.go,
                  hub.go/client.go (WS), models.go, migrations/, tests
frontend/         React CRA: src/App.tsx (routes), src/views/*, src/hooks/useQueries.ts,
                  src/config/environment.ts, contexts/AuthContext.tsx
ios/              Tuist TMA: App/ shell, Packages/{CoreKit,AuthFeature,TablesFeature},
                  xcconfigs Dev/QA/Prod, make ios-{generate,build,test}
skills/verify-munch-app/   isolated backend+frontend + Playwright journeys (munchctl)
scripts/stagehand/         opt-in Stripe payment smoke (unmerged branch)
agent_docs/                plans: FOLLOWUP_PLAN, STRIPE_MIGRATION, IOS_APP_PLAN, APPLE_PAY,
                           SECRET_ROTATION
beads (`bd`)               all task tracking; 16 open issues as of this writing
```
