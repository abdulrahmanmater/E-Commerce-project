# 6. State Machines

All transitions are enforced twice: pure domain guard functions decide and refuse invalid transitions with typed errors; repository `UPDATE`s repeat the expected source state in `WHERE` and must affect exactly one row, otherwise the transaction rolls back with a conflict. Every successful transition writes a `payment_events` row in the same transaction.

Notation: **[late]** requires verified capture evidence for a terminal/closed attempt or closed order and creates a reconciliation case; **[recon]** is driven only by trusted inquiry/reconciliation or an audited admin-resolved case; **[unsupported-v1]** records the verified fact and escalates; it never performs a partial financial transition.

**v1 capture mode decision:** v1 supports **Immediate Capture Only** with an integration/account verified as immediate capture. It does not expose authorize, capture or partial-capture endpoints. Authorization-only, capture-child, capture-failure and partial-capture observations are still modelled and fail closed (stored, cased, never marked `PAID`). Revisit only after sandbox E17–E21.

## 6.1 Payment state machine

```mermaid
stateDiagram-v2
  [*] --> PENDING: checkout creates obligation
  PENDING --> PROCESSING: CARD attempt CREATED
  PENDING --> PAID: COD cash collected
  PENDING --> CANCELLED: unpaid cancellation, no active attempt
  PENDING --> EXPIRED: payment window elapsed, no active attempt
  PROCESSING --> PAID: verified immediate capture
  PROCESSING --> AUTHORIZED: verified authorization-only success
  PROCESSING --> PENDING: definitive attempt failure, reservation still valid
  PROCESSING --> EXPIRED: no active attempt, window elapsed
  PROCESSING --> CANCELLED: unpaid cancellation, no active attempt
  AUTHORIZED --> PAID: verified full capture of authorization
  AUTHORIZED --> CANCELLED: verified authorization reversal/void
  AUTHORIZED --> EXPIRED: verified authorization expiry/release
  PAID --> PARTIALLY_REFUNDED: partial REFUND succeeds
  PAID --> REFUNDED: full REFUND succeeds
  PAID --> VOIDED: CAPTURED_TRANSACTION_VOID succeeds
  PARTIALLY_REFUNDED --> REFUNDED: remaining captured amount refunded
  EXPIRED --> PAID: late verified capture
  CANCELLED --> PAID: late verified capture
  PENDING --> PAID: late verified capture
  PROCESSING --> PAID: late verified capture after attempt closed
  PAID --> PAID: duplicate capture recorded unapplied
  VOIDED --> VOIDED: duplicate capture recorded unapplied
  REFUNDED --> REFUNDED: duplicate capture recorded unapplied
```

| From → To | Trigger | Guard / effect |
|---|---|---|
| (new) → PENDING | Checkout transaction | One payment per order; `due_cents = amount_cents`; both methods start here |
| PENDING → PROCESSING | Create CARD attempt | No active attempt (incl. `OPEN_UNRECOVERABLE`); order ACTIVE, reservation valid/unexpired; same transaction inserts `CREATED` attempt |
| PENDING → PAID | `confirm-cod` | COD only; all remaining ordered quantities DELIVERED; `captured_cents = due_cents`, `open_authorized_cents = 0`; no stock change |
| PENDING/PROCESSING → CANCELLED | Order cancellation | Allowed only when **no attempt** is in `CREATED/INITIATING/OPEN/OPEN_UNRECOVERABLE/AUTHORIZED/UNKNOWN` (a CARD attempt may still be payable); reservations released; payment has zero capture |
| PENDING/PROCESSING → EXPIRED | Expiry sweeper | No active attempt and TTL elapsed; COD unaccepted quantities become CANCELLED, not card EXPIRED |
| PROCESSING → PAID | Verified immediate-capture evidence (§10.4) | Signed amount equals correlated attempt `amount_cents` and payment current `due_cents` (normally equals original `amount_cents`); currency, integration and signed `order.id` match persisted attempt order id (unsigned `is_live` is never evidence); no capture applied; `capture_evidence=IMMEDIATE_CAPTURE_V1`; **`open_authorized_cents = 0`**, `captured_cents = attempt.amount_cents`; immutable `capture_evidence_snapshot` frozen; allocate under all-or-nothing policy (see §9.4.1) |
| PROCESSING → AUTHORIZED | Verified authorization-only success (`is_auth=true`) **[unsupported-v1]** | **`open_authorized_cents = due_cents`** (= attempt `amount_cents`; normally original `amount_cents`), `captured_cents = 0`; **never PAID**, no allocation, no shipment; attempt `AUTHORIZED`; case `AUTHORIZATION_ONLY_OBSERVED` |
| PROCESSING → PENDING | Attempt terminal `FAILED` (definitive) with no capture | No active attempt remains; order ACTIVE, reservation valid/unexpired |
| AUTHORIZED → PAID | Verified full capture child for the stored authorization **[recon unless capture support added]** | `open_authorized_cents = 0`, `captured_cents = due_cents`; capture transaction `applied_as_capture`; allocate reservations; attempt `SUCCEEDED` |
| AUTHORIZED → CANCELLED | Verified void/reversal of the authorization | `open_authorized_cents = 0`; captured remains 0; release reservations; attempt `CANCELLED` |
| AUTHORIZED → EXPIRED | Verified authorization expiry/release **[recon]** | `open_authorized_cents = 0`; captured 0; release reservations; attempt `EXPIRED` |
| PAID → PARTIALLY_REFUNDED | Verified REFUND success, `0 < refunded_cents < captured_cents` | Counters updated atomically; `voided_cents = 0`, `open_authorized_cents = 0` |
| PAID → REFUNDED | Verified full REFUND success for `captured_cents` | Refund reserved→refunded counters; `voided_cents = 0`, `open_authorized_cents = 0` |
| PAID → VOIDED | Verified `CAPTURED_TRANSACTION_VOID` success for full captured amount | `voided_cents = captured_cents`; refund counters zero; `open_authorized_cents = 0`; no partial void |
| PARTIALLY_REFUNDED → REFUNDED | Additional verified refund reaches `captured_cents` | Counters atomic; void not allowed after any refund |
| PENDING/PROCESSING/EXPIRED/CANCELLED → PAID **[late]** | Verified capture evidence arrives after attempt terminal/order closure | Apply capture once at payment level using the correlated attempt amount: set `due_cents = captured_cents = attempt.amount_cents` and **`open_authorized_cents = 0`** (restoring any earlier unpaid-cancellation reduction to actual collected obligation; never creating an authorization balance), create `LATE_CAPTURE_AFTER_EXPIRE` or `PAID_CANCELLED_ORDER` case; order `payment_state=PAID`; never auto-fulfil. If order is `CANCELLED`, create `AWAITING_APPROVAL` system-generated refund obligation (`created_by_type='SYSTEM'`, `requested_by_user_id=NULL`, `source_event_id=...`) for full captured amount; if active with previously cancelled quantities, create refund obligation for cancelled value and allocate only remaining live quantities (all-or-nothing, else `STOCK_SHORTFALL`) |
| `PAID`/`PARTIALLY_REFUNDED`/`REFUNDED`/`VOIDED` + extra successful PAYMENT | Distinct second successful provider transaction | Store with `applied_as_capture=false`, `capture_evidence=IMMEDIATE_CAPTURE_V1`; counters unchanged; `DUPLICATE_CAPTURE` case; refund must link to that duplicate transaction |
| `AUTHORIZED` + capture success partial (`0 < amount < open_authorized_cents`) | Verified partial capture **[unsupported-v1]** | Store `CAPTURE` transaction with `applied_as_capture=false`, do **not** set `captured_cents`, remain `AUTHORIZED` with `open_authorized_cents` unchanged; case `PARTIAL_CAPTURE_UNSUPPORTED` |
| `AUTHORIZED` + capture failure | Verified failed capture child | Store transaction; no counters/state change; case `CAPTURE_FAILED_OBSERVED`; attempt stays `AUTHORIZED` or is resolved by evidence |
| `PROCESSING` + authorization failure/decline | Verified failed authorization or decline | Store transaction; a decline does not prove no other attempt inside the same Paymob intention; keep `OPEN` unless provider closure/expiry evidence |
| Any non-voided state + captured-void success while not fully captured | Invalid provider evidence | No state change; case `UNCLASSIFIED_TRANSACTION_EVENT` |
| PAID/PARTIALLY_REFUNDED/REFUNDED/VOIDED → any | — | Forbidden except refund/void/duplicate rules above |

Notes:
- **Financial aggregate definitions (Revision 1.1 — Option A chosen, no ambiguous/redundant columns):**
  - `amount_cents`: immutable original order payment obligation at checkout (`> 0`).
  - `due_cents`: current collectible obligation (`0 <= due_cents <= amount_cents`); reduced by unpaid cancellations and restored to `attempt.amount_cents` on verified late capture.
  - `open_authorized_cents`: **currently open, uncaptured, unreversed authorization balance only** (`0 <= open_authorized_cents <= due_cents`). Under Immediate Capture (`IMMEDIATE_CAPTURE_V1`) and COD collection, `open_authorized_cents` is **always `0`** (no authorization balance is created). It equals `due_cents` strictly while `state = 'AUTHORIZED'`, and returns to `0` on full capture, authorization reversal, or expiry. Every non-`AUTHORIZED` state has `open_authorized_cents = 0` (enforced by SQL CHECK).
  - `captured_cents`: cumulative applied captured funds (`0` or `due_cents`; excludes duplicate unapplied captures).
  - `refunded_cents`: cumulative verified refunded funds against applied capture / COD collection.
  - `refund_reserved_cents`: active reserved capacity for pending/in-flight refunds against applied capture / COD collection.
  - `voided_cents`: cumulative voided captured funds (full-amount only; `captured_cents` when `VOIDED`, `0` otherwise).
  - *Derived (not stored, avoids drift):* `remaining_refundable_cents = captured_cents - refunded_cents - refund_reserved_cents - voided_cents` (in `PAID`/`PARTIALLY_REFUNDED`, else `0`). Historical cumulative authorizations and reversed authorizations are NOT stored as extra columns in v1 (Immediate Capture Only); full audit history lives in `provider_transactions(kind='AUTHORIZATION')`, `voids(kind='AUTHORIZATION_REVERSAL')`, and append-only `payment_events`.
  - **Worked example (partial cancellation + late capture):** Order `amount_cents = 50000` (500 EGP). Attempt 1 created for `50000`, expires/closes without payment; customer then cancels 200 EGP unpaid → `due_cents = 30000`, `open_authorized_cents = 0`. Late verified immediate capture arrives for Attempt 1 (`50000`) → `due_cents = 50000`, `captured_cents = 50000`, **`open_authorized_cents = 0`**, `state = 'PAID'`; system refund obligation of `20000` created (`refund_reserved_cents = 20000`), leaving derived `remaining_refundable_cents = 50000 - 0 - 20000 - 0 = 30000`.
  - **Worked example (auth-only, unsupported-v1):** Auth-only arrives for `50000` → `state = 'AUTHORIZED'`, `open_authorized_cents = 50000`, `captured_cents = 0`, derived `remaining_refundable_cents = 0` (cannot refund uncaptured auth; must reverse via `voids`).
- No target `FAILED` payment state. Legacy `FAILED` maps to `EXPIRED`/`CANCELLED` in migration.
- `AUTHORIZED`, `VOIDED` are distinct from `PAID`/`REFUNDED`. Order payment state mirrors the distinction (note `orders.payment_state = 'AWAITING_PAYMENT'` legitimately corresponds to `payments.state IN ('PENDING','PROCESSING')`; `UNPAID` allowed when CARD `PENDING` has no attempt).
- A card payment in `PROCESSING` cannot be cancelled while an attempt is active/payable (including `OPEN_UNRECOVERABLE`); an `AUTHORIZED` payment can only be released by verified authorization reversal, not local cancellation.
- Capture-after-cancellation/expiry never reopens a terminal attempt; it applies at payment level with a case.

## 6.2 Payment attempt state machine

```mermaid
stateDiagram-v2
  [*] --> CREATED: insert committed before provider call
  CREATED --> INITIATING: claim with lease
  CREATED --> CANCELLED: no I/O possible; stale/unpaid cancel
  INITIATING --> OPEN: valid 201 id + order id + secret
  INITIATING --> AUTHORIZED: verified authorization-only success
  INITIATING --> SUCCEEDED: verified capture before response
  INITIATING --> FAILED: definitive rejection/no send
  INITIATING --> UNKNOWN: timeout/network/5xx/429/malformed/crash
  UNKNOWN --> OPEN_UNRECOVERABLE: recon - inquiry finds intention, secret lost
  UNKNOWN --> AUTHORIZED: recon - verified auth evidence
  UNKNOWN --> SUCCEEDED: recon - verified capture evidence
  UNKNOWN --> FAILED: recon - expiry horizon + inquiry + evidence
  OPEN --> OPEN_UNRECOVERABLE: secret missing/undecryptable while payable
  OPEN --> AUTHORIZED: verified authorization-only success
  OPEN --> SUCCEEDED: verified capture for this attempt
  OPEN --> FAILED: reconciled closure with no capture
  OPEN --> EXPIRED: expiry/reconciliation closure, no capture
  OPEN --> CANCELLED: local closure (only after provider expiry/evidence)
  OPEN_UNRECOVERABLE --> AUTHORIZED: verified auth-only for old intention
  OPEN_UNRECOVERABLE --> SUCCEEDED: customer completed old intention
  OPEN_UNRECOVERABLE --> EXPIRED: provider expiry horizon + inquiry no txn
  OPEN_UNRECOVERABLE --> CANCELLED: confirmed closed/non-payable at provider
  AUTHORIZED --> SUCCEEDED: verified full capture
  AUTHORIZED --> CANCELLED: verified authorization reversal
  AUTHORIZED --> EXPIRED: verified authorization expiry
  SUCCEEDED --> [*]
  FAILED --> [*]
  EXPIRED --> [*]
  CANCELLED --> [*]
```

| From → To | Trigger | Guard / effect |
|---|---|---|
| (new) → CREATED | Initiation API transaction | Mandatory `Idempotency-Key` + fingerprint stored; unique scope `(actor_user_id, operation, key)`; `special_reference = att_<uuid>`; attempt amount/currency snapshot; commit before I/O |
| CREATED → INITIATING | Claim | Lease owner/expiry 30 s; payment already `PROCESSING`; commit before provider call |
| CREATED → CANCELLED | Stale unclaimed after claim window | No provider I/O could have occurred; payment returns PENDING when order ACTIVE and reservation valid, else expiry/cancel path |
| INITIATING → OPEN | Valid 2xx creation response | Requires `provider_intention_id`, `provider_intention_order_id` and `client_secret`; any missing identifier is ambiguous (`UNKNOWN`); persist encrypted secret (NOT NULL enforced in `OPEN`), expiry; clear lease |
| INITIATING → SUCCEEDED/AUTHORIZED | Verified callback/inquiry races ahead of response | Apply capture/auth under payment lock; clear secret; initiation persistence sees terminal/authorized state, never reopens; returns `409 ATTEMPT_TERMINAL` |
| INITIATING → FAILED | Definitive 4xx that guarantees no creation, or never sent | Store `failure_code`/`failure_http_status`; return payment to PENDING only if no capture/active attempt and reservation valid |
| INITIATING → UNKNOWN | Timeout, network error, 5xx, 429, malformed 2xx, missing required identifier, crash/lease expiry | No automatic retry; blocks new attempts; reconciliation required |
| UNKNOWN → OPEN_UNRECOVERABLE **[recon]** | Trusted inquiry confirms intention/order id exists at Paymob, but `client_secret` was never persisted | Persist recovered `provider_intention_id` / `provider_intention_order_id`, keep `provider_client_secret_enc = NULL`, raise `UNRECOVERABLE_ATTEMPT_SECRET` case; **blocks replacement attempt** because provider session is still payable; never implies customer-resumable checkout |
| OPEN → OPEN_UNRECOVERABLE **[recon]** | Stored secret unexpectedly lost/undecryptable (e.g. key loss) while intention still open | Clear `provider_client_secret_enc = NULL`, raise `UNRECOVERABLE_ATTEMPT_SECRET`; blocks replacement until provider expiry/closure |
| UNKNOWN/OPEN/OPEN_UNRECOVERABLE → AUTHORIZED **[recon]** | Verified auth-only evidence | Payment `AUTHORIZED` (`open_authorized_cents = due_cents`), not PAID; no allocation; case `AUTHORIZATION_ONLY_OBSERVED`; attempt clears secret |
| UNKNOWN/OPEN/OPEN_UNRECOVERABLE/INITIATING → SUCCEEDED **[recon]** | Verified immediate-capture evidence | Same capture predicate as §10.4; unique applied capture; `open_authorized_cents = 0`; attempt terminal |
| UNKNOWN → FAILED **[recon]** | After provider expiry horizon + grace and inquiry/evidence shows no transaction | Otherwise remains UNKNOWN; admin case required |
| OPEN/OPEN_UNRECOVERABLE → FAILED/EXPIRED | Provider expiry horizon + grace + inquiry/evidence showing no paid/authorized txn | Never from local timer/silence alone; payment PENDING/EXPIRED per rules; only after this terminal closure may a replacement attempt be created |
| OPEN/OPEN_UNRECOVERABLE/AUTHORIZED → CANCELLED | Local closure | For AUTHORIZED only with verified authorization reversal; for OPEN/OPEN_UNRECOVERABLE only after confirmed provider expiry/no-payable evidence (no documented cancel-intention API) |
| AUTHORIZED → SUCCEEDED | Verified full capture | Capture applied; `open_authorized_cents → 0`, `captured_cents = due_cents`; attempt terminal |
| terminal → any | — | Forbidden; late capture on a terminal attempt is applied at payment level and does not reopen the attempt |

An authorization-only success is terminal for customer checkout but tracked as active blocker/`AUTHORIZED`, not paid. **`OPEN` guarantees a persisted encrypted `client_secret` (SQL CHECK); `OPEN_UNRECOVERABLE` explicitly separates provider existence/payability from missing customer checkout credentials.** `OPEN_UNRECOVERABLE → OPEN` is forbidden unless a sandbox-verified inquiry contract safely recovers the original `client_secret` (currently unverified — `A17/E20`). A failed individual transaction inside `OPEN`/`OPEN_UNRECOVERABLE` keeps the attempt active where Paymob permits retry within the same intention (A6 sandbox-verify); multiple `provider_transactions` may reference one attempt.

## 6.3 Order payment state machine (materialised on `orders.payment_state`)

| Order payment state | Meaning | Transitions |
|---|---|---|
| `UNPAID` | No payment attempt/funds | → `AWAITING_PAYMENT` on attempt; → `CANCELLED` before capture |
| `AWAITING_PAYMENT` | CARD attempt in progress or COD cash due | → `UNPAID` if attempt fails and payment returns PENDING with no capture; → `PAID` on verified capture/COD collection; → `AUTHORIZED` on auth-only; → `CANCELLED` on cancellation without capture |
| `AUTHORIZED` | Card authorized, not captured | → `PAID` on full capture; → `CANCELLED` on verified reversal; → `EXPIRED` on verified expiry; never shippable |
| `PAID` | `captured_cents > 0`, no refund/void | → `PARTIALLY_REFUNDED` / `REFUNDED` / `VOIDED`; in-flight refund reservations do not change state |
| `PARTIALLY_REFUNDED` | `0 < refunded_cents < captured_cents` | → `REFUNDED`; stays on further partial refunds |
| `REFUNDED` | `refunded_cents = captured_cents > 0`, voided 0 | terminal for payment state |
| `VOIDED` | `voided_cents = captured_cents > 0`, refunded 0 | terminal for payment state |
| `CANCELLED` | Closed with zero captured | → `PAID` only via late-capture reconciliation; order status remains CANCELLED plus case |

COD order payment state is `AWAITING_PAYMENT` at placement and becomes `PAID` only via `confirm-cod`; partial cancellation reduces `due_cents`; all items cancelled → `CANCELLED`. Authorized card orders never pass fulfillment or COD rules.

## 6.4 Order fulfillment state machine (materialised on `orders.fulfillment_state`)

```mermaid
stateDiagram-v2
  [*] --> UNFULFILLED: order created
  UNFULFILLED --> PARTIALLY_SHIPPED: first item SHIPPED
  UNFULFILLED --> PARTIALLY_FULFILLED: first item DELIVERED
  PARTIALLY_SHIPPED --> PARTIALLY_FULFILLED: item DELIVERED
  PARTIALLY_FULFILLED --> FULFILLED: all remaining active quantities DELIVERED
  PARTIALLY_SHIPPED --> FULFILLED: all remaining active quantities DELIVERED
  UNFULFILLED --> CANCELLED: all quantities cancelled before shipment
```

- Order cancellation is legal only from `UNFULFILLED` (all quantities cancelled before shipment); any shipped/delivered quantity blocks item and order cancellation for that line (`409 ORDER_PARTIALLY_SHIPPED`).
- Lines use existing `PENDING → CONFIRMED → PROCESSING → SHIPPED → DELIVERED`; `CANCELLED` only through cancellation service. Partial quantity cancellation is tracked by `cancelled_quantity`; a line is `CANCELLED` only when all quantity is cancelled before shipment. Partial-quantity shipment is not supported in v1 (line-level shipment only).
- `CONFIRMED`/`PROCESSING` for CARD pass only the payment gate; COD `CONFIRMED` is seller acceptance (allocates within COD TTL). `SHIPPED` atomically consumes the `ALLOCATED` reservation and decrements physical stock once. `DELIVERED` requires `SHIPPED` and changes no stock/reservation.
- **CARD payment gate:** `payments.state IN ('PAID','PARTIALLY_REFUNDED')` and `captured_cents - refunded_cents - refund_reserved_cents - voided_cents >= sum(unit_price_cents × unshipped non-cancelled quantity)`. `AUTHORIZED`, `VOIDED`, and insufficient/refund-reserved funds block with `409 PAYMENT_NOT_CAPTURED` / `409 PAYMENT_FUNDS_RESERVED`.
- **COD gate:** allowed while `payments.state IN ('PENDING','PAID')` (only after delivery is it PAID); it writes `COD_FULFILLMENT_ALLOWED` and is the only unpaid-fulfillment exception.
- **Delayed shipment:** `ALLOCATED` reservations have no expiry and are never auto-released. A detector raises `FULFILLMENT_OVERDUE` after `FULFILLMENT_SLA_HOURS`; seller/admin must ship or cancel (creating refund obligation for paid CARD); customer sees unchanged truthful status. Escalation never cancels/refunds automatically.

## 6.5 Inventory reservation state machine and Available formula

```mermaid
stateDiagram-v2
  [*] --> ACTIVE: checkout hold with expired_at
  ACTIVE --> ALLOCATED: verified CARD capture or COD seller acceptance
  ACTIVE --> EXPIRED: sweeper after no capture and no active attempt
  ACTIVE --> RELEASED: cancellation before allocation
  ALLOCATED --> CONSUMED: SHIPPED (stock decremented once)
  ALLOCATED --> RELEASED: pre-shipment cancellation (no stock change)
  CONSUMED --> [*]
  CONSUMED --> RELEASED: legacy preconsumed cancellation to zero
  EXPIRED --> [*]
  RELEASED --> [*]
```

- **`OnHand`** = `products.quantity`: physical units not yet shipped; decremented only at `SHIPPED`.
- **`Reserved`** = sum of `ACTIVE` reservations with `expired_at > now()`.
- **`Allocated`** = sum of `ALLOCATED` reservations (paid/COD accepted, awaiting shipment).
- **`Available` = `OnHand - Reserved - Allocated`**, must be `>= 0` when checkout/shipment actions run. Expired-but-unswept `ACTIVE` rows are not `Reserved` (not sellable hold) and are never converted to `ALLOCATED`; treat them as expired (close to `EXPIRED`) and follow late-capture fresh-allocation/shortfall rules.
- `ACTIVE` requires `expired_at`; `ALLOCATED` has `expired_at = NULL` and no expiry. Partial cancellation reduces quantity; zero moves to `RELEASED` with quantity 0. `CONSUMED` has quantity > 0.
- Capture with no valid unexpired hold closes any expired-but-unswept `ACTIVE` row and evaluates availability for **all remaining non-cancelled lines (all-or-nothing policy, recommended v1 — see §9.4.1)**: if all lines cover `Available`, allocate all; if any line lacks stock, allocate none, payment stays `PAID` (money truth), and `STOCK_SHORTFALL` (P1, deadline-tracked) blocks fulfilment with customer notification and automatic `AWAITING_APPROVAL` refund obligation at SLA breach. Never negative stock, never consume expired/released rows.
- Legacy `preconsumed_legacy` `CONSUMED` rows keep original meaning: shipment does not decrement again; pre-shipment cancellation restores exactly cancelled quantity once under product lock and the row closes to `RELEASED`/0 when remainder is zero.

## 6.6 Refund state machine (REFUND only; separate from voids)

```mermaid
stateDiagram-v2
  [*] --> AWAITING_APPROVAL: cancellation obligation / manual cash obligation
  [*] --> REQUESTED: admin create (Paymob or manual cash)
  AWAITING_APPROVAL --> REQUESTED: admin approves
  AWAITING_APPROVAL --> APPROVED: admin approves manual cash
  REQUESTED --> APPROVED: admin approves manual cash
  AWAITING_APPROVAL --> CANCELLED: rejected
  REQUESTED --> CANCELLED: admin cancels before submission
  REQUESTED --> SUBMITTING: worker claims PAYMOB refund
  APPROVED --> COMPLETED: admin confirms cash handover (MANUAL_CASH only)
  SUBMITTING --> ACCEPTED: provider accepted/processing
  SUBMITTING --> UNKNOWN: timeout/5xx/429/protocol/crash
  SUBMITTING --> FAILED: definitive rejection
  SUBMITTING --> SUCCEEDED: explicitly verified completion
  UNKNOWN --> ACCEPTED: verified accepted/processing
  UNKNOWN --> SUCCEEDED: verified completed
  UNKNOWN --> FAILED: verified not processed
  ACCEPTED --> SUCCEEDED: verified completion
  ACCEPTED --> FAILED: verified failure
  APPROVED --> COMPLETED: admin verifies cash handed over
  APPROVED --> CANCELLED: before cash handover
  SUCCEEDED --> [*]
  COMPLETED --> [*]
  FAILED --> [*]
  CANCELLED --> [*]
```

`PAYMOB` refunds use `AWAITING_APPROVAL/REQUESTED → SUBMITTING → UNKNOWN/ACCEPTED → SUCCEEDED|FAILED|CANCELLED`. `MANUAL_CASH` refunds (collected COD only) use `AWAITING_APPROVAL/REQUESTED → APPROVED → COMPLETED|CANCELLED`. States are mutually constrained by channel in SQL. System-generated refund obligations (`created_by_type='SYSTEM'`, `requested_by_user_id=NULL`, immutable `source_event_id`) **always** enter `AWAITING_APPROVAL` and require human admin approval (`approved_by_user_id`, `approved_at`) before leaving `AWAITING_APPROVAL`. A provider 2xx response only proves `ACCEPTED` unless an explicit verified callback/inquiry confirms completion; `SUCCEEDED` requires `refund_evidence_kind`, `provider_refund_transaction_id`, payment-owned `provider_refund_transaction_pk`, and reference, incrementing counters exactly once. `COMPLETED` requires audited admin handover confirmation/reference and increments counters once. Every refund links to one source capture (`APPLIED_CAPTURE`/`DUPLICATE_CAPTURE` provider transaction, or `COD_COLLECTION`) and capacity is reserved atomically (`refund_reserved_cents` on payment or source transaction, plus item counters). No `TODO` state or silent completion path exists.

## 6.7 Void state machine (authorization reversal or captured-transaction void; not a refund)

```mermaid
stateDiagram-v2
  [*] --> REQUESTED: admin creates void
  REQUESTED --> SUBMITTING: worker claims with payment slot
  REQUESTED --> CANCELLED: admin cancels before send
  SUBMITTING --> ACCEPTED: provider accepted/pending
  SUBMITTING --> UNKNOWN: timeout/5xx/429/protocol/crash
  SUBMITTING --> FAILED: definitive rejection
  SUBMITTING --> SUCCEEDED: verified completion
  UNKNOWN --> ACCEPTED: verified accepted
  UNKNOWN --> SUCCEEDED: verified completed
  UNKNOWN --> FAILED: verified not processed
  ACCEPTED --> SUCCEEDED: verified completion
  ACCEPTED --> FAILED: verified failure
  SUCCEEDED --> [*]
  FAILED --> [*]
  CANCELLED --> [*]
```

- `AUTHORIZATION_REVERSAL`: source is an `AUTHORIZATION` provider transaction; success on an `AUTHORIZED` payment reverses `open_authorized_cents` to 0 and moves payment to `CANCELLED` (release reservations).
- `CAPTURED_TRANSACTION_VOID`: full captured amount only, no refunds/reservations on the source capture; success on `PAID` moves payment to `VOIDED` (`voided_cents = captured_cents`), no stock change. Partial void is forbidden.
- At most one provider reversal (`refund` or `void`) is in flight per payment via `payments.provider_claim_kind/id`, claimed and released under the payment lock. 2xx is not completion; `SUCCEEDED` requires explicit verified void evidence.
- Separate events: `VOID_REQUESTED`, `VOID_SUCCEEDED`, `AUTHORIZATION_REVERSED`, `CAPTURED_TRANSACTION_VOIDED`, `VOID_FAILED`; never written as refund events.

## 6.8 State changes in `payment_events`

Every transition above appends one event with `event_type` (e.g., `PAYMENT_ATTEMPT_OPENED`, `PAYMENT_CAPTURED`, `AUTHORIZATION_ONLY_RECORDED`, `LATE_CAPTURE_RECORDED`, `REFUND_REQUESTED`, `REFUND_SUCCEEDED`, `CASH_REFUND_COMPLETED`, `VOID_SUCCEEDED`, `INVENTORY_ALLOCATED`, `INVENTORY_CONSUMED`, `STOCK_SHORTFALL_DETECTED`, `FULFILLMENT_OVERDUE_DETECTED`), source, actor, aggregate/void links, before/after states and amounts. Events are never updated or deleted.

## Revision 1.2 Finding 4 � Provenance and Legacy Transition Rules
Provenance values (exact DDL): LIVE, LEGACY_BACKFILL. LIVE records contain genuine verified provider evidence. LEGACY_BACKFILL records are historical inference only and never satisfy live capture evidence predicates. Legacy inferred PAID status is historical reconstruction, not a verified live capture transition. Legacy provenance cannot be changed to LIVE by local operations, manual review, or later events. Live-only transitions (PAID capture, refund/void eligibility) require LIVE provenance and verified evidence.


## Revision 1.2 Finding 8 � Reservation Expiry Policy
Reserved = SUM of ALL ACTIVE reservations, regardless of expires_at. Available = OnHand - Reserved - Allocated. expires_at makes a reservation eligible for payability evaluation but does not remove it from Reserved. Sweeper releases ACTIVE reservation only when provider payability is definitively NO; YES or UNKNOWN remain ACTIVE. Local expiry is not proof of non-payability. Late successful capture while ACTIVE follows existing fulfillment path. If released after authoritative NO then late success accepted, use STOCK_SHORTFALL/reconciliation/refund mechanisms; no oversell. Concurrency relies on existing product row locks and transaction boundaries; limitations documented where exact guarantee cannot be proven.


