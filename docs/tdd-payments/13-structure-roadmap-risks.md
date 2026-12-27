# 20. Proposed Folder and Module Structure

The structure extends the existing `src/{config,constants,controllers,dtos,errors,interfaces,middlewares,providers,repositories,routes,schemas,services,types,utils}` layout. New code is grouped by payment concern; no ORM, DI container or framework is added. `providers/` hosts the external adapter; pure rules live under `domain/payments/` with no `pg`/Express/`fetch` imports.

```text
src/
  config/
    paymob.ts                     # validated Paymob config (HMAC, secret, integration, live mode)
    payments.ts                   # TTLs, SLA hours, horizons, backoff, encryption key, feature flags
  constants/
    status.ts                     # existing enums/status codes (extend as needed)
    payment-states.ts             # new state enums/labels/transition tables
  errors/
    error-codes.ts                # populate currently empty file with stable codes
    payment-errors.ts             # typed AppError subclasses (400/401/409/413/429/503)
    not-found-error.ts, conflict-error.ts, ... (existing)
  domain/payments/
    money.ts                      # bigint cents parse/format, exact legacy conversion, no floats
    idempotency.ts                # key validation, actor/operation scope, canonical SHA-256 fingerprint
    payment-state.ts              # §6.1 guards, authorized-vs-captured predicates, counters
    attempt-state.ts              # §6.2 guards and active-state definition (includes AUTHORIZED)
    fulfillment-state.ts          # §6.3–9.6 gates, order payment/fulfillment derivation
    reservation-state.ts          # ACTIVE/ALLOCATED/CONSUMED/EXPIRED/RELEASED rules, Available formula
    refund-state.ts               # §6.6 refund channel/source/evidence/guards
    void-state.ts                 # §6.7 separate void guards/evidence
    webhook-envelope.ts           # strict envelope extraction + trusted-vs-unsigned field classification
    capture-evidence.ts           # exact IMMEDIATE_CAPTURE_V1 predicate (signed fields only)
  providers/payments/
    payment-provider.port.ts      # PaymentProvider interface + provider-neutral DTOs/error kinds
    paymob/
      paymob.provider.ts          # implements PaymentProvider; composes client/mapper/hmac
      paymob.client.ts            # fetch wrapper, auth headers, timeouts, no mutation retries
      paymob.mapper.ts            # Paymob JSON <-> internal DTOs
      paymob.schemas.ts           # tolerant response parsing/validation (sandbox-verified)
      paymob.hmac.ts              # SHA-512 ordered 20-field verification (fail-closed)
      paymob.errors.ts            # classification REJECTED vs ambiguous (never 2xx=completed)
  repositories/
    payment.repository.ts         # target columns, guarded updates, provider claim slot
    paymentAttempt.repository.ts
    providerTransaction.repository.ts
    webhookInbox.repository.ts
    paymentEvent.repository.ts
    paymob-webhook.repository.ts  # existing; retired in favour of webhookInbox.repository
    refund.repository.ts
    refundItem.repository.ts
    void.repository.ts
    orderCancellation.repository.ts
    orderItemCancellation.repository.ts
    reconciliationCase.repository.ts
    inventoryReservation.repository.ts # target states/preconsumed_legacy
    checkout.repository.ts, order.repository.ts, orderItems.repository.ts, product.repository.ts (cents-aware, dual-field writes)
    jobRun.repository.ts
    withTransaction.ts / locks.ts  # timeouts, sorted FOR UPDATE, error classification
  services/
    payment.service.ts            # thin facade / exports for existing imports
    payments/
      payment-initiation.service.ts   # mandatory key, attempt claim, UNKNOWN, active-attempt retrieval
      payment-capture.service.ts      # shared verified capture/auth/duplicate/late apply
      cod.service.ts                  # acceptance, confirm-cod, manual cash refunds support
      webhook-ingest.service.ts
      webhook-processor.service.ts
      attempt-reconciler.service.ts
    orders/
      cancellation.service.ts         # item/order cancellations with keys/snapshots
      fulfillment.service.ts          # gates, ALLOCATED→CONSUMED + stock once
      expiry.service.ts               # unpaid reservation/COD TTL only
    refunds/
      refund.service.ts               # create/approve/cancel/claim/manual-complete
      refund-reconciler.service.ts
    voids/
      void.service.ts
      void-reconciler.service.ts
    reconciliation/
      case.service.ts
      drift-detector.service.ts
    checkout.service.ts               # cents totals + payment/reservation creation
  controllers/
    payment.controller.ts, order.controller.ts, ... (existing, updated)
    paymob-webhook.controller.ts      # raw body + hmac -> ingest -> status mapping
    cancellation.controller.ts, refund.admin.controller.ts, void.admin.controller.ts,
    reconciliation.admin.controller.ts (new)
  routes/
    payment.routes.ts, paymob.routes.ts, orders.routes.ts (existing, updated)
    admin.refunds.routes.ts, admin.voids.routes.ts, admin.reconciliation.routes.ts (new)
  schemas/
    payments/*.ts, refunds/*.ts, voids/*.ts, admin/*.ts, orders/cancellation.schema.ts
    paymob/paymob-webhook.schema.ts
  middlewares/
    auth.middleware.ts, authorize.middleware.ts (existing; JWT claims extended)
    require-db-admin.middleware.ts
    request-id.middleware.ts, raw-webhook-body.middleware.ts, rate-limit.middleware.ts
  utils/
    logger.ts                     # structured JSON logs + redaction helpers
    secret-box.ts                 # AES-256-GCM versioned envelope for client secrets
  jobs/payments/
    runtime.ts                    # start/stop loops, graceful shutdown, config checks
    webhook.processor.job.ts
    inbox.recovery.job.ts
    attempt.reconciler.job.ts
    expiry.sweeper.job.ts
    refund.worker.job.ts
    void.worker.job.ts
    refund.reconciler.job.ts
    fulfillment.sla.job.ts
    cod.collection.job.ts
    drift.detector.job.ts
    escalation.monitor.job.ts
    retention.job.ts
  app.ts / server.ts              # mount raw webhook route; start/stop worker runtime
tests/
  unit/ integration/ concurrency/ fixtures/paymob/ helpers/
scripts/
  migrate.ts, validate-migration.ts, backfill-payments.ts, reconcile-legacy.ts
database/
  migrations/00X_*.sql            # real versioned migrations (not draft-ddl.sql)
  baselines/                      # reviewed schema baseline snapshot
docs/tdd-payments/                # this design (not runtime code)
```

**Dependency rules:** `domain` imports only types/constants; repositories import `pg`/domain types only; services import domain, repositories, provider port, utils; adapter imports only its own files and provider port; controllers/routes import services/schemas/middlewares. `providers/payments/paymob/*` is the only Paymob-aware code (paths, field names, HMAC order, response shapes). Existing `services/paymob.service.ts`, `services/paymob-webhook.service.ts` and inline `fetch` are removed/replaced; `services/payment.service.ts` exports remain thin wrappers during transition.

# 21. Phased Implementation Roadmap and Acceptance Gates

All phases are proposed only; no phase starts before separate explicit implementation approval. Estimates are planning-only (S ≤ 1–2 days, M ≈ 3–5 days, L ≈ 1–2 weeks). Every phase includes `tsc --noEmit`, new tests and review of lock-order/idempotency impact.

| Phase | Effort | Deliverables | Exit / acceptance gate |
|---|---|---|---|
| **0. Baseline, sandbox, and test harness** | M | Migration runner + baseline snapshot/preflight; test DB harness (`node --test` + `tsx`); run §8.4 sandbox experiments E1–E22; record redacted fixtures and close/fallback A1–A18 | Runner applies baseline to clean/copy DB; sandbox report resolves or explicitly falls back for each assumption; **E17 immediate-capture pattern proven before card capture is enabled**; E18/E19/E20 confirm refund/void/inquiry evidence; no production change |
| **1. Pure domain, money, config, logging** | M | `domain/payments/*` incl. capture predicate/auth-vs-capture/void/refund/source rules, error codes/types, validated config, structured logger, provider adapter unit-tested against fixtures, DB admin guard, request-id/rate-limit middleware | Unit tests pass; `tsc` passes; empty/invalid secrets fail startup; no float math; transition tables peer-reviewed; no secret/PAN/PII log assertion passes |
| **2. Expand schema and backfills (staging)** | M | Versioned expand migration implementing `draft-ddl.sql` target + catalog-discovery constraint replacement; repositories/constraints; idempotent price/state/provenance backfills + validation; rehearsal with legacy snapshot; legacy `LEGACY_BACKFILL` attempts/transactions/snapshots/cases | Expand applied to copy; backfill reruns cleanly; validation classifies every anomaly as cases (`LEGACY_INTENTION_RECONCILIATION`, `LEGACY_CAPTURE_UNVERIFIED`, `LEGACY_DATA_ANOMALY`); legacy `preconsumed_legacy` preserved; old columns intact; restore drill passes; no fabricated inbox/callback |
| **3. Card initiation, webhooks, capture core** | L | Initiation service with mandatory key/attempt/UNKNOWN/active retrieval; inbox ingest (limits/rate-limit/metadata-only rejected); processor (signed correlation/no hints/auth-only fail-closed/exact capture predicate/late/duplicate); capture service; read-only status; adapter; worker runtime | Integration/concurrency/security tests for §18.2–18.3 pass; E17 gate open; sandbox card flow; webhook HTTP matrix and constraints verified; provider call counts asserted; auth-only never PAID |
| **4. Inventory policy, fulfilment, COD, cancellation** | L | `ALLOCATED`/consume at `SHIPPED`; payment gates; COD TTL/acceptance/`confirm-cod`; item/order cancellation with mandatory keys/snapshots/refund obligation; expiry sweeper; SLA monitors; legacy preconsumed handling | Invariant/concurrency tests pass; no negative stock; fulfils/COD cases escalations only; cancellation lost-response exactly one unit; active-attempt block; generic route rejects CANCELLED; customer flow regressions pass |
| **5. Refunds, voids, reconciliation, admin APIs** | L | Separate refund/void tables/lifecycles/events; source links/capacity; provider shared claim; worker/reconciler; manual cash COD lifecycle; drift detector/SLA/case admin; retention/redaction; admin endpoints/audit | E18–E22 results applied; refund/void completion evidence tests pass; ambiguous mutations never resent; source/capacity/idempotency races pass; DB guard rejects deleted/non-admin/stale-token; all cases resolvable; manual cash never calls Paymob |
| **6. Cutover, soak, contract** | M | Maintenance-window quiesce + final backfill/validate + deploy; drain legacy queue; staged feature flags; runbooks/dashboards/alerts; post-soak contract migration | Zero unexplained failures/cases for agreed soak; legacy queue resolved/accepted; dual-field equality; business sign-off; backup/PITR confirmed; contract migration separately reviewed and applied only after sign-off |

**Cross-phase definition of done:** every state transition has unit + real-PostgreSQL integration + `payment_events` assertion; every critical invariant has a constraint/guard and automated test; every important race has a concurrency test; no provider body/secret/PAN in logs/tests; docs changed only under `docs/tdd-payments/` until separate implementation approval. Any sandbox contradiction stops affected gates and requires a TDD revision.

# 22. Risks, Trade-offs, Open Questions, and Adversarial Self-Review

## 22.1 Final self-review: 15 real-world failure scenarios (Revision 1.2)

Each row specifies **Initial conditions → Event sequence → Transaction boundary → Resulting DB state → Customer outcome → Auto-recovery safe? → Manual reconciliation / limitation**.

| # | Scenario | Initial conditions → Event sequence | Transaction boundary | Resulting DB state | Customer outcome | Auto-recovery safe? | Manual recon / limitation |
|---|---|---|---|---|---|---|---|
| 1 | **Signed txn + manipulated unsigned hint** | Valid `OPEN` attempt A (order id X); Paymob sends valid HMAC callback for X with tampered unsigned `merchant_order_id`/`next_payment_intention` pointing to order Y | Tx2: lock inbox → order(A) → payment(A) → attempt(A) → items → reservations → products → `provider_transactions` → events | Capture applied ONLY to A; tampered values isolated in `webhook_inbox.hint_*`; Y untouched | A paid; Y unaffected | **Yes** | None; *limitation:* assumes Paymob HMAC covers `order.id`/`id`/amount/currency/integration (E14/E17) |
| 2 | **Child txn presented as independent payment** | Order A `PROCESSING`; callback arrives with `has_parent_transaction=true` (or `is_standalone_payment=false`) | Tx2: lock inbox → order → payment → `provider_transactions` → cases | Fails `IMMEDIATE_CAPTURE_V1` SQL CHECK & domain predicate; quarantined allowlisted mirror; `UNSUPPORTED_CAPTURE_FLAGS` / `CAPTURE_EVENT_UNEXPECTED`; `payments.state` stays `PROCESSING`, `captured_cents=0` | Not charged as paid; no shipment | **No auto-capture** | Operator/E17 verifies true parent & transaction kind |
| 3 | **Intention created, Client Secret lost** | Initiation sent POST intention; Paymob returned 201; app crashed before Tx3 | Reconciler: no DB tx during inquiry; short Tx locks order → payment → attempt → cases | `INITIATING → UNKNOWN → OPEN_UNRECOVERABLE`; recovered intention/order ids stored; `provider_client_secret_enc=NULL`; `UNRECOVERABLE_ATTEMPT_SECRET` | `eligibleToPay=false`, `secretAvailable=false`, `replacementAllowed=false`, no `clientSecret` | **Safe wait only** | Must wait for confirmed provider expiry + inquiry before replacement; *limitation:* if Paymob Inquiry doesn't return `client_secret` (E20), session cannot be resumed |
| 4 | **Customer retries successful refund after lost HTTP response** | Admin/API refund created with `Idempotency-Key K` committed; HTTP response dropped; client retries with K | Single Tx locks order → payment → checks `(actor_key, 'REFUND_CREATE', K)` | Returns stored snapshot (200); zero new `refunds` row, zero double capacity reservation | Same refund id/state returned | **Yes** | None; if caller uses a *new* key, remaining capacity/in-flight claim guards against over-refund |
| 5 | **Provider refund callback arrives after parent changed** | Parent capture already updated (`is_refunded=true` via earlier parent callback); delayed child refund callback arrives | Tx2: lock inbox → order → payment → `provider_transactions` → refunds → cases | Direct child ID match links `provider_refund_transaction_pk` + verifies via inquiry; immutable `capture_evidence_snapshot` unaffected by parent `is_refunded=true` | Refund transitions `SUCCEEDED` once verified; `refunded_cents` incremented once | **Yes if exact child ID matches** | Ambiguous unlinked child / equal-amount external refund → `REFUND_CORRELATION_AMBIGUOUS` |
| 6 | **Two refund requests race for same remaining capacity** | Capture 100 EGP, `remaining_refundable_cents=6000`; two requests for 5000 arrive concurrently | Both lock `orders → payments` (serializing on payment row) | Winner commits `refund_reserved_cents=5000`; loser sees `remaining=1000` and rolls back `409 REFUND_CAPACITY_EXCEEDED`; CHECK `refunded+reserved<=captured` backstops | One succeeds (201), one gets 409 | **Yes** | None |
| 7 | **System-generated refund obligation without human user** | Cancelled order receives verified late capture (or `STOCK_SHORTFALL` SLA expires) | Single Tx: insert triggering `payment_events` (`refund_id=NULL`) → insert `refunds` (`created_by_type='SYSTEM'`, `requested_by_user_id=NULL`, `source_event_id`, `state='AWAITING_APPROVAL'`) → insert `REFUND_OBLIGATION_CREATED` event | Valid row with zero fabricated user id; SQL CHECK blocks leaving `AWAITING_APPROVAL` without `approved_by_user_id` + `approved_at` | Customer notified refund pending review | **Creation yes; execution requires human approval** | Admin approves (and executes via Paymob worker) |
| 8 | **Capture succeeds, 1 of 3 items out of stock** | Multi-product order (A, B available; C out of stock after expired hold); verified capture arrives | Single Tx: lock order → payment → items → reservations → products (asc) → `provider_transactions` → cases | `payments.state='PAID'`, `open_authorized_cents=0`; **all-or-nothing v1** allocates 0 lines; expired holds → `EXPIRED`; `orders.fulfillment_state='UNFULFILLED'`; P1 `STOCK_SHORTFALL` with `resolution_due_at=now()+24h` | Customer notified of paid stock issue + SLA; no partial shipment | **Auto-creates `AWAITING_APPROVAL` refund obligation at SLA** | Admin restocks all OR cancels & approves refund; *limitation:* partial fulfillment deferred pending business decision |
| 9 | **Paid allocation remains unshipped for days** | `ALLOCATED` reservation (`expired_at=NULL`) on `ACTIVE` order past `FULFILLMENT_SLA_HOURS` (48 h) | Read-only SLA detector sweep | Hold remains `ALLOCATED` (never auto-released/expired); deduped `FULFILLMENT_OVERDUE` case + alert | Truthful status shown; not auto-cancelled | **No auto-cancel/refund** | Seller/admin must ship or cancel (creating refund obligation) |
| 10 | **Old provider payload with PII survives retention** | `webhook_inbox` verified row past `hard_retention_expires_at` (90 d) because retention job failed | Retention job batched Tx (500 rows) + drift query 4.13 | `retention.job.ts` retries: writes allowlisted `archived_summary`, sets `raw_body=NULL, payload=NULL, raw_redacted_at=now()`; `provider_transactions` never held raw PII | No customer impact | **Yes (retryable job)** | Alert `OVERDUE_UNREDACTED_WEBHOOK_PAYLOAD` pages ops if >24 h overdue; *limitation:* backup/PITR copies follow backup retention schedule |
| 11 | **Refund references another payment's provider txn** | Buggy service or SQL tries inserting `refunds` with `payment_id=P1`, `source_provider_transaction_pk=T_of_P2` | DB constraint check inside Tx | PostgreSQL **rejects** insert via composite FK `(source_provider_transaction_pk, payment_id) REFERENCES provider_transactions(id, payment_id)` | Transaction rolled back cleanly | **Prevented by DB** | None; error alerts engineering |
| 12 | **Cancellation retries after lost response** | Seller cancels qty 1 with `Idempotency-Key K`; committed; response lost; seller retries K | Single Tx locks order → payment → checks `(actor_key, 'ITEM_CANCELLATION', K)` | Returns stored `response_snapshot` (200); still exactly 1 cancelled unit & 1 refund obligation | Same cancellation shown | **Yes** | None; different payload with K → `409 IDEMPOTENCY_KEY_REUSED` |
| 13 | **Order `payment_state` disagrees with `payments.state`** | Manual DB mishap leaves `orders.payment_state='PAID'`, `payments.state='PENDING'` | Drift detector read-only `READ COMMITTED` snapshot (Query 4.1) | Creates P1 `ORDER_PAYMENT_STATE_MISMATCH` case; **never auto-syncs either column** | Fulfillment/shipment guarded by payment table checks | **No (never auto-corrected)** | Operator/engineer investigates via audited runbook |
| 14 | **Legacy transactions contain incomplete provider IDs** | Legacy `PAID` CARD row missing/duplicating `provider_transaction_id` | Backfill Tx (E3) | Synthetic `LEGACY_BACKFILL` attempt created; **no** `applied_as_capture`; `LEGACY_DATA_ANOMALY` case; cutover validation gate blocks | Cutover delayed until clean | **No** | Operator supplies verified dashboard evidence or explicitly accepts risk |
| 15 | **Expired local intention still payable at Paymob** | Local `OPEN` or `OPEN_UNRECOVERABLE` attempt passes local TTL while Paymob `expiration` is still open or unverified | Expiry sweeper + webhook late-capture Tx | Sweeper refuses closure without provider expiry horizon + grace + inquiry; if closed & customer still pays, verified capture hits payment-level late capture (`due_cents=captured_cents=attempt.amount_cents`, `open_authorized_cents=0`, `LATE_CAPTURE_AFTER_EXPIRE`/`PAID_CANCELLED_ORDER`, system `AWAITING_APPROVAL` refund obligation) | Money never silently lost; refunded after admin approval | **Partially (late capture captured durably; refund requires approval)** | *Limitation:* Paymob has no documented cancel-intention API (A3/E2); cannot remotely kill an open checkout |

**Additional self-review corrections already reflected:** removed synchronous state mutation from `GET /payments/:id`; active retrieval read-only with 5 orthogonal capability flags; `OPEN_UNRECOVERABLE` separated from `OPEN`; `open_authorized_cents` (Option A) strictly `0` outside `AUTHORIZED`; `provider_transactions` raw JSONB replaced by allowlisted `verified_evidence` + immutable `capture_evidence_snapshot`; composite FKs enforce ownership across all multi-parent tables; `refunds.requested_by_user_id` nullable with `created_by_type` + `source_event_id`; `STOCK_SHORTFALL` all-or-nothing policy with SLA/auto-obligation/notifications; 17 concrete drift-detection SQL queries.

## 22.2 Trade-offs accepted

| Trade-off | Chosen side | Why |
|---|---|---|
| PostgreSQL inbox/leases vs external broker | PostgreSQL only | No new infra; transactional coupling with domain; `SKIP LOCKED`/leases scale across instances |
| Conservative `UNKNOWN` vs automatic retries | Conservative | No documented provider idempotency for mutations; duplicate charges/refunds worse than delayed operator resolution |
| Async webhook processing | Durable insert then 200 | Fast bounded responses; retries/dead-letter independent; verified-unprocessable stays durable |
| Approach B hold/allocate, decrement at shipment | Hold + allocate | Single stock mutation point; no restock logic; COD semantics; needs SLA monitor for aging allocations |
| Early refund capacity reservation | Reserve at request/obligation | Prevents over-refunding across concurrent requests; may block fulfilment until resolved/cancelled |
| Immediate Capture Only v1 | Fail-closed narrower scope | Matches likely integration; auth/capture/partial unsupported observations cased rather than guessed; can expand after E17–E22 |
| Admin-only refunds/voids/manual cash | Human approval/evidence | Financial control; sellers/customers create cancellation obligations only |
| Manual-cash COD refunds | Separate admin handover lifecycle | Paymob cannot process cash; avoids pretending provider refund exists |
| Maintenance-window cutover with dual-field soak | Quiesce final backfill | Avoids mixed writers; old numeric columns kept consistent during soak; contract irreversible requires sign-off |
| No automatic order cancellation on refund | Explicit cancellation service | Refund is money movement not order intent; avoids releasing allocations an admin may need; monitor `REFUNDED_UNSHIPPED_ORDER` |

## 22.3 Open questions, business decisions, and blocking experiments

**Provider/sandbox-blocking (close or record explicit fallback before dependent gates):** A1–A18 and E1–E22 in §8.2/§8.4, especially:
- E17 exact immediate-capture signed flag pattern for the configured integration; if the configured integration is authorization+capture rather than immediate capture, v1 card flow stays disabled until the integration is changed or a revised scope is approved.
- E18 refund completion semantics (2xx vs accepted/pending vs child transaction/callback/inquiry evidence) and E20 inquiry recovery sufficient to resolve `UNKNOWN` attempts/refunds/voids; if inquiry by merchant reference is insufficient, fallback is callback + provider expiry horizon + operator dashboard evidence with accepted-risk note.
- E19 void completion/authorization reversal semantics and full-amount restriction; E21/E22 auth-only/partial/capture-child fixture behavior; E9/E15 inquiry auth/lookup; E3 correlation/special reference behavior; E10/A11 cumulative monotonic fields; E13/E14 void/legacy HMAC exact fields.
- No assumption has been verified by captured Revision 1 evidence; sandbox fixtures must be recorded before enabling dependent gates.

**Business/product decisions (configurable defaults proposed; need sign-off):**
1. COD acceptance TTL (default proposed 24 h), who may accept COD lines (seller/admin), and partial unaccepted COD cancellation policy.
2. Cancellation authority: seller/admin item quantities vs customer full unpaid order; confirm no customer partial-item cancellation in v1.
3. Refund policy after delivery/returns/warranty: v1 manual-cash COD goodwill refunds only via admin handover; post-delivery returns/restocking automation remains out of scope.
4. Whether refunds/voids require a second approver or single DB-checked admin (current design: single admin for direct request; cancellation obligations require approval; manual cash needs approval + completion handover).
5. Behavior when a full refund succeeds on an unshipped order: current proposal leave active quantities for explicit cancellation, block fulfilment, raise `REFUNDED_UNSHIPPED_ORDER`; alternatively auto-cancel/release would require explicit approval.
6. Retention durations: rejected webhook metadata 30 days default; verified raw/payload **30 days post-`DONE` proposed, hard cap 90 days even for open cases**; financial events/records retention and PII minimization/encryption-at-rest requirements (plus whether optional `panLast4` is retained or omitted).
7. Exact `FULFILLMENT_SLA_HOURS` (proposed 48 h), `COD_COLLECTION_SLA_HOURS` (proposed 24 h), **`STOCK_SHORTFALL_SLA_HOURS` (proposed 24 h) and `STOCK_SHORTFALL_ESCALATION_HOURS` (proposed 48 h)**; alerting channel/on-call owner and acceptable resolution SLA for P1 cases/dead letters/legacy queue.
8. Acceptance of documented breaking API changes (§15.4, incl. `openAuthorizedCents` replacing `authorizedCents` and `OPEN_UNRECOVERABLE` / `PAYMENT_ATTEMPT_UNRECOVERABLE`) and required admin logout/relogin for `token_version` DB guard.
9. Maintenance-window acceptance for cutover vs a separately designed zero-downtime dual-write migration.
10. Confirmation of Immediate Capture Only v1 scope and that authorization-only / partial capture / capture-child / non-standalone observations are acceptable as fail-closed cased blockers until a future scope.
11. **`STOCK_SHORTFALL` multi-product policy:** confirm recommended **all-or-nothing** v1 allocation vs partial allocation/partial fulfillment; confirm substitution remains out of scope for v1.

**Non-goals reaffirmed:** no full rewrite, ORM, multi-currency/multi-provider routing, PCI card storage, saved cards, marketplace payouts, chargeback automation, post-delivery returns automation, frontend changes, or real/sandbox payment calls during this design revision.

# 23. Final Architecture Recommendation

**Recommendation (Revision 1.2 proposed design only - not implemented):** the proposed design basis for a phased in-place payment-domain refactor (Option 1) is: layered Express/pg/Zod architecture, `BIGINT` cents + exact conversion with legacy dual-field checks until contract, attempt-based Paymob boundary with mandatory idempotency and first-class `UNKNOWN`, Immediate Capture Only v1 with fail-closed authorization/capture observations, durable PostgreSQL webhook inbox with signed-only correlation and metadata-only rejected rows, Approach B inventory/COD with no auto-release of paid allocations, separate refund/void lifecycles with verified completion evidence and admin manual-cash COD refunds, reconciliation cases/SLA monitors/drift detector, and explicitly proven legacy `LEGACY_BACKFILL` provenance.

**Why:** it preserves the existing successful checkout/order/cart flows and modules while making financial invariants explicit and testable, closes all architecture review findings at the design level (Critical 1–4, High 5–7, Additional A–C, DDL and consistency audit), and never promises external exactly-once execution. Every verified fact either applies under guarded evidence or remains durable for an operator; no silent loss or double local effect.

**Open prerequisites before any implementation consideration:**
1. Resolve the `REQUIRES BUSINESS DECISION` and `REQUIRES SANDBOX VERIFICATION` items documented in Section 22.3 and Sections 8.2/8.4 (especially the E17 immediate-capture gate, COD TTL/authority, refund/void approver and SLA hours); see README.md for design status.
2. Any future implementation requires separate explicit approval and would start with Phase 0 baseline/preflight/test harness/sandbox experiments; do not execute `draft-ddl.sql` directly.
3. Keep the only Paymob-aware code in the adapter; keep all provider mutations without automatic ambiguous retries; keep HMAC fail-closed and no secrets/PAN/PII in logs.
4. Treat open financial cases, invariant-check failures and unresolved legacy anomalies as release-blocking; keep `payment_events` append-only and perform contract/cutover only under the migration/backup/review gates in §19.

**Status:** Revision 1.2 proposed design only - not implemented; no implementation approval is implied or granted. No source file, migration, database row, dependency, or external Paymob endpoint has been changed or called.

## Revision 1.2 Finding 5 � Legacy Intention Cutover Readiness
Count legacy attempts missing order IDs and classify recoverable, recovered, retryable, ambiguous, unresolved. Cutover requires unresolved cases explicitly tracked and owned. Unknown payability is not safe to replace. Unresolved legacy attempts are an explicit cutover risk.


## Revision 1.2 Finding 8 � Reservation Expiry Policy
Reserved = SUM of ALL ACTIVE reservations, regardless of expires_at. Available = OnHand - Reserved - Allocated. expires_at makes a reservation eligible for payability evaluation but does not remove it from Reserved. Sweeper releases ACTIVE reservation only when provider payability is definitively NO; YES or UNKNOWN remain ACTIVE. Local expiry is not proof of non-payability. Late successful capture while ACTIVE follows existing fulfillment path. If released after authoritative NO then late success accepted, use STOCK_SHORTFALL/reconciliation/refund mechanisms; no oversell. Concurrency relies on existing product row locks and transaction boundaries; limitations documented where exact guarantee cannot be proven.

