# Munch App — Follow-up plan (agent handoff)

**Tag:** `followup/2026-09-20`  
**Repo:** `feraranas/munch-app`  
**Default branch:** `main`  
**Written:** 2026-09-20 (CT)

> Coding agents: start here. Read this file (or check out tag `followup/2026-09-20`), then pick the next `/goal` below. Prefer goal-and-proof prompts. Do not invent product scope beyond this plan unless Ferdinand asks.

---

## Done (outer loop landed on main)

| PR | Goal | Notes |
|----|------|--------|
| [#39](https://github.com/feraranas/munch-app/pull/39) | README port/docs drift | Frontend `:3000`, Grafana `:3001` |
| [#40](https://github.com/feraranas/munch-app/pull/40) | Persist WS item claims | `item_claims` + ClaimStore; Codex P1/P2 addressed (payment clear, mem/DB serialize, validate, TTL/reclaim, eviction unload) |
| [#41](https://github.com/feraranas/munch-app/pull/41) | Menu as data | `menu_items` table + seed; handlers list/price from store |
| [#43](https://github.com/feraranas/munch-app/pull/43) | Menu write path | JWT staff create/update/archive; `/admin/menu`; tests |
| [#44](https://github.com/feraranas/munch-app/pull/44) | QR / POS confirm / split pay / local mock | Charge selected `item_ids`; Pago parcial; mock without Openpay keys |
| [#45](https://github.com/feraranas/munch-app/pull/45) | Handoff links + POSOrder debug cleanup | AGENTS/README → FOLLOWUP_PLAN; drop debug printfs |
| [#46](https://github.com/feraranas/munch-app/pull/46) | Apple Pay design + secret rotation docs | Later superseded by Stripe migration |

**Constraints from prior loops**
- Cloud Agents may be unavailable (plan); GitHub API (branch → push → PR) is an acceptable path for scoped work.
- Do not clone onto agent machines when remote GitHub reads/writes suffice.
- TanStack Start migration is **explicitly later** — do not start it from this plan.

---

## Next goals (2026-12-05) — current priority order

Context: see [`PROJECT_STATE.md`](PROJECT_STATE.md). Full picture: backend+web
flows work locally, nothing deployed, money path has open P0s, iOS order loop
not started. These supersede the older goals below (kept for history).

### G1. Money-path correctness (P0s) — engineering

- `3k4` payments idempotency (unique constraint + webhook reconciliation)
- `40c` server-authoritative split allocations (bill must equal charge)
- `rki` WS hub race (route session mutations through hub commands)
- P1 companions: `g9h` (qty totals), `ukt` (paid lines deletable), `izx`
  (duplicate-line deletion), `84a` (transactional POS order + constraints)

**Proof:** extended backend tests; verify harness journeys still green.

### G2. Deployable restaurant-facing URL — needs owner decisions first

Decisions (Ferdinand): domain name, hosting (self-host VPS vs PaaS), region.
Then: TLS (Caddy/nginx+certbot or PaaS edge), real prod compose with DB
volume + restart policy + env injection (no `localhost` build args), and a
webhook-reachable Stripe endpoint. **The diner QR flow does not work over
plain HTTP — this is the gating product gap.**

**Proof:** a phone scans a table QR on the deployed domain and pays a share.

### G3. CI pipeline (`zya`) — engineering

GitHub Actions: go test + frontend build/typecheck + `ios-test` + one verify
journey on PRs. Becomes the gate for G1+ work.

### G4. iOS Phase 3: order-taking loop — engineering, after `ahw`

Menu cache + offline order building + send queue. Backend prerequisite:
`ahw` (order idempotency keys) must land first. Then `3t7` (JWT refresh) and
`zms` (WS origins) before field pilots.

### G5. Cheap wins

Remove `frontend/src/components/SentryHelloWorld.tsx`; delete unused
`useWebSocket-debug.ts`; resolve stale `origin/feat/stagehand-payment-smoke`
branch (either merge the smoke or delete it — decide).

**Do not start:** TanStack Start migration (`2th` — owner decision required),
Openpay revival, multi-tenant data model (owner decision required).

---

## Next goals (2026-09-20) — historical, statuses updated

### 1. Menu write path — **DONE** (PR #43)

**Why:** Catalog is in DB, but ops still need SQL to change prices/names. Without writes, “no deploy for menu changes” is incomplete.

**/goal**  
Add authenticated staff/admin API (and a small UI if natural) to create, update, and archive/deactivate `menu_items`.

**Proof**
1. JWT-protected endpoints can create/update/archive items (soft-delete or `active` flag preferred over hard delete if orders reference ids).
2. `GET /api/menu/items` reflects changes without rebuild; POS/order pricing uses updated store prices.
3. Unauthenticated callers cannot mutate the catalog.
4. Automated tests cover create → list → update price → price helper reflects store.
5. `CLAUDE.md` documents the write path.
6. PR against `main`; no Openpay/Apple Pay/TanStack scope creep.

**Hints:** Reuse existing staff JWT auth tiers in `main.go` / `auth.go`. Keep JSON shape compatible with frontend `MenuItem` (`id`, `name`, `price`, `toppings?`). Seed remains bootstrap-only.

---

### 2. Migrate Openpay → Stripe — **DONE** (PR #48, #49 — merged 2026-10-21)

**Why:** Openpay is parked (ops overhead). Stripe is the simplest MX card rail for embedded split-check + later Apple Pay via Payment Element.

**Status:** Implementation PR — PaymentIntents + Payment Element, webhook, mock path without keys; `POST /api/payments/charge` / Openpay removed.

**Proof** — see checklist in `STRIPE_MIGRATION.md`.

**Do not** start TanStack or revive Openpay. Enable Apple Pay in Stripe Dashboard only after card cutover is live.

### 2b. Apple Pay on Openpay — **CANCELLED / superseded**

See [`APPLE_PAY.md`](APPLE_PAY.md) (points at Stripe). Enable Apple Pay in Stripe Dashboard only after card migration works.

### 2c. Apple Pay beside Openpay (archived heading)

**Context today**
- Frontend: Openpay.js card tokenize (`useOpenpay.ts`) → `POST /api/payments/charge` with `{order_id, token_id, device_session_id}`.
- Backend: amount from order DB; `openpay.go` `CreateCharge` with `method: "card"`, `source_id` = Openpay token.
- Openpay MX public docs emphasize card/store/SPEI tokens; **no clear native Apple Pay / PKPaymentToken → `source_id` path** documented.

**Plan**
1. **Confirm with Openpay support** whether MX merchants can accept Apple Pay wallet tokens (or a partner bridge). Do not stuff Apple’s token into `source_id` blindly.
2. If yes (or alternate rail chosen): introduce a **payment method adapter** (`card_token` \| `apple_pay`) so `/charge` stays order-id based and amount still comes from DB; keep card path unchanged.
3. Product gates: Apple Merchant ID, domain verification, HTTPS, MX country/network enablement, Safari/Payment Request UI, fallback to current card form.
4. Optional first PR: short design doc only (`agent_docs/APPLE_PAY.md`) + support-email draft — implement after confirmation.

**/goal (implementation, after confirmation)**  
Diner can pay their claimed share via Apple Pay on iPhone Safari; `Payment` row stored; peers see `payment_confirmed`; existing Openpay card flow unchanged.

**Proof (implementation)**
1. Adapter selects rail by method; card path regression-tested.
2. Amount never client-trusted.
3. Manual or automated smoke: Apple Pay success + decline paths documented in PR.

---

### 3. Branch hygiene — **mostly done** (2026-09-23)

Stale topic branches were deleted; after merging #44/#45 only `main` remained. Re-check `git ls-remote --heads` before deleting anything new.

**Keep:** `main`, recent work branches still useful (`feat/menu-as-data`, `persist-ws-item-claims`, `fix/readme-port-docs-drift`, `docs/followup-plan` if open).

**Delete candidates (verify no open PR first):**  
`ci-cd`, `containerized`, `datadog`, `design-system`, `farana/ux-changes`, `feat-add-jwt-auth-e41b2`, `fix/d74-credential-token-leak`, `fix-nullish-qr-sessions-backend-defensive-frontend`, `fix-websocket-frame`, `grafana-logs`, `item-claiming`, `iteration1`, `iteration2`, `iteration2-websocket-debug`, `iteration3-minimum`, `modal-sheet-improvement`, `payments-processing`, `postgres-migration`, `tanstack-query`, `toppings`, `ux-changes`, `websocket-minimum-structure`, `websocket-user-ux`.

```bash
# After gh auth login
gh api -X DELETE "repos/feraranas/munch-app/git/refs/heads/<branch>"
```

---

### 4. Explicitly later

- **TanStack Start / Router loaders** — aspirational in `frontend/AGENT.md`; do not start until product is stable and Ferdinand asks.
- **Ops:** rotate Openpay/JWT secrets that were in git history (post-`munch-app-d74`) — ops checklist, not a feature PR.

---

## How to continue (prompt stub for another agent)

```text
Repo: https://github.com/feraranas/munch-app
Read: agent_docs/FOLLOWUP_PLAN.md (or git tag followup/2026-09-20)

/goal
<pick STRIPE_MIGRATION.md implementation /goal unless Ferdinand says otherwise>

Follow the proof checklist in that section. Open a PR against main.
Prefer GitHub remote edits if Cloud Agents are unavailable.
Do not start TanStack. Do not extend Openpay. Prefer Stripe per STRIPE_MIGRATION.md; Apple Pay only after Stripe cards work.
```

---

## Stack quick ref

- Backend: Go 1.23, Gin, GORM, WS hub, Stripe PaymentIntents, Postgres (+ sqlite).
- Frontend: React 18 CRA + TS + Tailwind.
- Issue tracker: Beads (`.beads/`), not GitHub Issues.
- Ports: backend `8080`, frontend `3000`, Grafana `3001`.
