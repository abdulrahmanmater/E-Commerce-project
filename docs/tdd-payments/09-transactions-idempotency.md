# 14. Transaction Boundaries, Lock Ordering, and Idempotency

## 14.1 Transaction discipline

- **Isolation:** `READ COMMITTED`; correctness from explicit row locks, guarded `UPDATE ... WHERE state = expected` (must affect one row), unique constraints and checks, not serializable retries.
- **No provider I/O in a transaction.** Claim/lease is committed before the provider call; provider result is applied in a short new transaction. Crashes/timeouts become `UNKNOWN`, not lost outcomes.
- **One aggregate scope per transaction:** one order, its payment, attempts, items, reservations, products, refunds, voids, provider transactions, cases, events. Checkout is a special case (no existing order; locks products first).
- **Timeouts:** each transaction `SET LOCAL lock_timeout='3s'`, `statement_timeout='5s'`, `idle_in_transaction_session_timeout='15s'`. Config/validation/rate-limit/body parsing occur before DB transactions. A `55P03`/timeout is retryable for API (`503`) or inbox `RETRY`; provider I/O is outside so no ambiguous external effect is retried.

## 14.2 Global lock order

Lock existing rows in this table order; rows in a table by ascending `id` (`ORDER BY id FOR UPDATE` or sorted `id=ANY(...)`). Joins never determine lock scope. Subsets allowed; reordering not.

| Order | Table | Why |
|---|---|---|
| 0 | `webhook_inbox` row (worker claim only) | Claimed before business transaction; fenced by lease/status re-check |
| 1 | `orders` | Order lifecycle, cancellation, fulfilment/payment gates; serialises order operations |
| 2 | `payments` | Money invariant root, counters, provider claim, payment state |
| 3 | `payment_attempts` | Attempt transitions/leases/correlation |
| 4 | `order_items` (ascending) | Status, cancellation/refund counters |
| 5 | `inventory_reservations` (ascending) | Hold/allocation/consume/release |
| 6 | `products` (ascending) | Availability, shipment decrement, guarded legacy restock |
| 7 | `provider_transactions` (by provider/id/upsert key) | Source capture/authorization/refund/void mirror and local duplicate-capture capacity |
| 8 | `refunds` (ascending) | Refund state/claim/evidence/source link |
| 9 | `refund_items` (ascending) | Allocations |
| 10 | `voids` (ascending) | Void state/evidence/source link |
| 11 | `reconciliation_cases` (by dedupe/id) | Case upsert/lifecycle |
| — | `payment_events`, `order_cancellations`, `order_item_cancellations`, `job_runs` | Insert-only/append-only, no lock contention; events immutable. **Acyclic system-refund provenance insert order (Rev 1.1):** (1) insert triggering `payment_events` row (`refund_id=NULL`) → (2) insert `refunds` row referencing `source_event_id` → (3) insert `REFUND_OBLIGATION_CREATED` event referencing `refund_id` (zero UPDATE on `payment_events`). |
| — | `order_cancellations`/`order_item_cancellations` rows | Insert after all referenced rows; idempotency lookup under order lock |

**Why this order is acyclic:** `provider_transactions` references payments/attempts/webhook_inbox (earlier); refunds/voids reference provider_transactions (earlier) and payments (earlier); refund_items reference refunds; cases reference any earlier row; events reference all earlier. `provider_transactions` has **no** refund_id/void_id FK; refund/void child links live on `refunds`/`voids` (`provider_refund_transaction_id`/`provider_void_transaction_id`), avoiding a cycle. Worker claims: select candidate ids without locks, then open a transaction and lock in canonical order before re-checking state/claim; only inbox may be claimed directly with `SKIP LOCKED` because it is first. Admin identity is read/verified before transaction; actor id immutable.

## 14.3 Transaction boundary catalogue

| Operation | Locks (canonical) | Guards/writes | Provider I/O |
|---|---|---|---|
| Checkout | products ascending; inserts | Verify `Available`; insert order (`total_cents`+legacy), items (`unit_price_cents`+legacy), payment (`PENDING` + `amount_cents`/legacy + due), reservations `ACTIVE`, event | None |
| Card attempt create (step 1) | orders → payments | Owner, CARD, PENDING, order ACTIVE, reservation valid, no active attempt; idempotency scope/key/fingerprint lookup under locks; insert attempt `CREATED` (`amount=due`, actor/op/key/fingerprint/provenance LIVE, special ref) or replay/conflict; payment `PENDING→PROCESSING`; event | None |
| Attempt claim (step 2) | orders → payments → payment_attempts | `CREATED→INITIATING` + lease; commit before I/O | None |
| Create intention | none | `PaymentProvider.createIntention` with timeouts | Yes |
| Persist outcome (step 3) | orders → payments → payment_attempts | Re-read; `INITIATING→OPEN` persist IDs/secret/expiry; or `FAILED` + payment PENDING only if no active attempt/capture and order/reservation valid; or `UNKNOWN`; if callback already terminal/auth, don't reopen/store secret; events | None |
| Active-attempt retrieval | none (read-only) | Owner/payment lookup and eligibility evaluation; never mutates or expires | None |
| Webhook ingest | none | Bounds/HMAC/parse; insert verified inbox or rejected metadata row; unique delivery hash; respond after commit | None |
| Webhook processing | claimed inbox → orders → payments → attempts → items → reservations → products → provider_transactions → refunds/refund_items → voids → cases | Signed correlation/amount/currency/integration; capture/authorization/refund/void/duplicate/late rules; guarded updates; events + inbox DONE/outcome same tx | None |
| COD item acceptance | orders → payments → items → reservations | `PENDING→CONFIRMED`: within COD TTL, `ACTIVE→ALLOCATED` (`expired_at=NULL`, no stock change); no active attempt | None |
| Fulfilment/shipment | orders → payments → items → reservations → products | Gate; `SHIPPED` consumes `ALLOCATED→CONSUMED` and decrements stock atomically once; legacy preconsumed no second decrement | None |
| `confirm-cod` | orders → payments → items | COD, all remaining non-cancelled quantities DELIVERED, `due_cents` captured → PAID; idempotent replay; no stock/reservation change | None |
| Item/order cancellation | orders → payments → attempts → items → reservations → products (legacy restock only) → provider_transactions (captured source) → refunds/refund_items | Mandatory key/fingerprint under order/payment lock; block active CARD attempt (incl. `OPEN_UNRECOVERABLE`); validate qty/status; reservation release/reduce; captured CARD inserts triggering `payment_events` row → system-generated `AWAITING_APPROVAL` refund obligation (`requested_by_user_id=NULL`, `source_event_id`) + reserve capacity/link; order cancel closes no-active-attempt payment; store response snapshot + event | None |
| Refund create/auto-create | orders → payments → provider_transactions(source) → refunds → refund_items | Required actor/op/key; `created_by_type='USER'` (`ADMIN`) or `'SYSTEM'` (`source_event_id`, `requested_by_user_id=NULL`); source capture link (composite FK + kind trigger); capacity reserve on payment or duplicate source; item counters (`order_id` composite FK); event; cancellation link | None |
| Refund approve/cancel | orders → payments → refunds | `AWAITING_APPROVAL→REQUESTED/APPROVED`; cancel pre-submit releases reserved; replay snapshot | None |
| Refund claim/submit | orders → payments → provider_transactions → refunds | Claim requires `REQUESTED`, no provider claim for payment, channel PAYMOB; set `SUBMITTING`, lease, payment `provider_claim_kind='REFUND', provider_claim_id`; commit before I/O | Yes |
| Refund outcome | orders → payments → items → provider_transactions → refunds → cases | 2xx → `ACCEPTED` not `SUCCEEDED`; `UNKNOWN` keeps reservation/claim; verified completion → `SUCCEEDED`, release reserve/add refunded once, payment/order state, event; verified failure releases; malformed/mismatch case | None |
| Manual cash refund complete | orders → payments → refunds | Admin `APPROVED→COMPLETED` with reference/evidence; counters once; event; no Paymob | None |
| Void create/claim/outcome | orders → payments → provider_transactions → voids → cases | Required key/source/full-amount; one payment claim; `REQUESTED→SUBMITTING→UNKNOWN/ACCEPTED→SUCCEEDED/FAILED`; verified evidence; captured void sets VOIDED, auth reversal sets CANCELLED; separate events | Yes |
| Reconciler attempt/refund/void | claimed inbox if applicable → orders → payments → attempts → items → reservations → products → provider_transactions → refunds → refund_items → voids → cases | Apply only trusted inquiry/signed evidence with same guards; persist recovered IDs only on unique match; never resend mutations | Inquiry read only |
| Case resolve | orders → payments → affected rows → cases | Resolver/note/time; optional audited domain action under own guards; no raw SQL counter edits | None |
| Inbox requeue | webhook_inbox row | Admin rechecks raw present, `DEAD_LETTER→PENDING`, clears lease, audit event | None |

## 14.4 Concurrency reasoning for hard cases

- **Crash before webhook record / lost capture:** signed callback arrives only after crash; inbox insert durable, worker correlates signed order id to persisted attempt; if local attempt was `INITIATING`/`UNKNOWN` due crash, verified capture still applies under payment lock and marks attempt `SUCCEEDED` once. No dependence on the crashed HTTP request.
- **Two attempts unexpectedly succeed / duplicate captures:** every commit locks orders→payments; first capture sets applied flag/counters/PAID; second distinct success stores unapplied transaction + `DUPLICATE_CAPTURE` case and leaves counters; no second stock allocation. If two initiation requests race, one inserts attempt; second replays/409; no provider call.
- **Capture vs cancellation/expiry:** serialize on orders/payment; active-attempt cancellation is refused; if cancellation won only after terminal/no attempt, late capture uses payment-level path + case. Sweeper skips active attempts; never consumes expired/released hold.
- **Refund vs shipment/cancellation:** both lock orders→payments→items; cancellation removes quantity and reserves refund value atomically; shipment checks remaining unrefunded/unreserved captured funds. Reserved goodwill refund blocks shipment (`PAYMENT_FUNDS_RESERVED`) until resolved.
- **Two refunds / refund vs void:** all create/lock payment; one provider claim held on payment across both; partial indexes backstop. Sequential refunds use source capacity; concurrent reservations cannot exceed captured/source capacity.
- **Two cancellation retries after lost response:** actor/op/key unique + order/payment lock; first commits cancellation + response snapshot/refund; retry sees same fingerprint and returns snapshot, no second quantity/refund. Different payload → 409.
- **Webhook out-of-order/duplicates:** order of delivery never drives state; each worker re-reads under locks; monotonic mirror; pillar data with missing prerequisite retries/cases; duplicates dedupe/state guards.
- **Checkout vs last-unit shipment:** both lock products ascending; product lock serializes availability and shipment decrement, preventing oversell/negative quantity.

## 14.5 Idempotency model

| Layer | Mechanism | Protects |
|---|---|---|
| Request replay | Mandatory `Idempotency-Key`, scope `(actor_key, operation, key)` + SHA-256 canonical fingerprint + stored result snapshot (initiation attempt replay, cancellations, refunds/voids) | Client/network retries, lost responses, double clicks |
| Natural identity | `UNIQUE(payments.order_id)`, attempt `special_reference`/provider intention/order ids, `UNIQUE(provider, provider_transaction_id)`, refund/void child links, `UNIQUE(dedupe_key)` | Duplicate rows/races |
| State guards | Guarded `UPDATE ... WHERE expected_state`; zero rows means lost race/invalid | Repeated transitions/counters |
| Provider delivery | `UNIQUE(provider, delivery_hash)` inbox; state/filter on worker claim | Duplicate callbacks |
| Work claim/lease | Lease owner/expiry + fencing re-check; provider claim on payment (refund/void) | Concurrent workers/external duplicate mutations |
| Provider mutation | No automatic resend after ambiguity; evidence/inquiry before retry | Duplicate charges/refunds/voids |

**Key/result details:** keys 8–128 `[A-Za-z0-9_-]`; operations `CARD_INTENTION`, `ITEM_CANCELLATION`, `ORDER_CANCELLATION`, `REFUND_CREATE`, `VOID_CREATE`; fingerprints lowercase SHA-256 of canonical path+operation+body (order/amount/qty/reason included). Scope actor is authenticated `user:<id>` (system operations deterministic `system:<job>:<entity>`). Same key+same fingerprint returns the stored result/state:
- Card initiation: `OPEN` + stored secret → same `200 {clientSecret}`; `CREATED/INITIATING` → `409 PAYMENT_INITIATION_IN_PROGRESS`; `OPEN_UNRECOVERABLE` → `409 PAYMENT_ATTEMPT_UNRECOVERABLE`; `UNKNOWN` → `409 PAYMENT_INITIATION_UNKNOWN`; terminal/`AUTHORIZED` → `409 ATTEMPT_TERMINAL` with state; never new provider call.
- Item/order cancellation: stored response snapshot (201 first, 200 replay) even after later order changes; quantity remains cancelled once.
- Refund/void creation: stored snapshot/current resource (first 201, replay 200), never second capacity reservation; same key different fingerprint 409 `IDEMPOTENCY_KEY_REUSED`.
- Missing key except non-financial reads → `400 IDEMPOTENCY_KEY_REQUIRED`.
- State-reaching admin actions (`approve`, `cancel`, case resolve): idempotent by state guard/current state `200`; incompatible state 409.

**Failures/retries:** definitive `REJECTED` closes attempt/refund/void `FAILED`; retry with same key returns recorded outcome; new key required for new try. Ambiguous mutation leaves `UNKNOWN`, no resend; card retry returns 409 UNKNOWN; refund/void cancel in-flight returns 409; replay creation returns existing state. Only local DB transactions retry `40P01`/`40001` up to two times with jitter; never a transaction containing provider I/O. `23514` check violations roll back, log correlation, alert and map to invariant error.

## Revision 1.2 Finding 8 � Reservation Expiry Policy
Reserved = SUM of ALL ACTIVE reservations, regardless of expires_at. Available = OnHand - Reserved - Allocated. expires_at makes a reservation eligible for payability evaluation but does not remove it from Reserved. Sweeper releases ACTIVE reservation only when provider payability is definitively NO; YES or UNKNOWN remain ACTIVE. Local expiry is not proof of non-payability. Late successful capture while ACTIVE follows existing fulfillment path. If released after authoritative NO then late success accepted, use STOCK_SHORTFALL/reconciliation/refund mechanisms; no oversell. Concurrency relies on existing product row locks and transaction boundaries; limitations documented where exact guarantee cannot be proven.


## Revision 1.2 Finding 3 � Refund/Void Transaction and Locking Rules
Atomic service transaction locks payment, source provider transaction, then refund/void. Concurrent operations serialized on these locks. Capacity calculated and reserved atomically. Idempotent retries identified by idempotency key/fingerprint and do not reserve capacity twice. Failed validation rolls back without partial mutation.


## Revision 1.2 Finding 3 � Approved Transaction Protocol
Same lock order and capacity rules; idempotency uniqueness as existing constraint; rollback on failure; deadlock retry via deterministic order.


## Revision 1.2 Finding 3 � Refined Locking Protocol
Isolation READ COMMITTED. Lock payment row first (SELECT ... FOR UPDATE), then source provider transaction row (FOR UPDATE), then relevant refund/void rows in deterministic id order. Read capacity only after locks. Reserve capacity in same transaction before commit. Persist parent Refund/Void before provider call. Commit, then external call. Rollback releases reserved capacity. Deadlock retry uses same deterministic order. Provider calls occur outside DB transaction.

