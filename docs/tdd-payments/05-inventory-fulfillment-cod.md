# 9. Inventory, COD, and Fulfillment Policy

## 9.1 The problem in the current system

Checkout places a 15-minute ACTIVE reservation for both CARD and COD. On payment capture or COD confirmation, reservations become CONSUMED and `products.quantity` is decremented. In the current design, ACTIVE reservations can already be past `expired_at`, legacy CONSUMED reservations can exist for paid orders with no delivered items, and ACTIVE orders can exist without a payable payment. Consequences:

- Capture after expiry consumes an expired/missing reservation; stock may already be sold elsewhere.
- Stock leaves inventory at capture and cancellation/refund has no restock path.
- COD holds expire in 15 minutes while fulfillment takes days; sellers can ship CARD orders unpaid; COD stock is decremented only after delivery, overstating availability during fulfillment.

## 9.2 Chosen Approach B — hold, allocate, decrement only at shipment

Checkout creates `ACTIVE` reservations for CARD and COD. Verified CARD capture or COD seller acceptance moves a hold to `ALLOCATED` without physical decrement. `SHIPPED` atomically moves `ALLOCATED → CONSUMED` and decrements `products.quantity` once. Pre-shipment cancellation releases/reduces the hold with no stock change. Late capture after expired/released hold attempts a fresh allocation if `Available` covers it; otherwise payment remains money-truth `PAID` and `STOCK_SHORTFALL` blocks shipment. Returns/restocking after delivery remain out of scope.

## 9.3 Definitions and Available formula

- **OnHand** = `products.quantity`: physical units not yet shipped.
- **Reserved** = `SUM(inventory_reservations.quantity)` for `ACTIVE` rows with `expired_at > now()`. (Expired-but-unswept holds are not sellable and are swept; they are not ignored stock.)
- **Allocated** = `SUM(inventory_reservations.quantity)` for `ALLOCATED` rows (verified captured CARD or accepted COD, awaiting shipment).
- **Available = OnHand - Reserved - Allocated**, must be `>= 0` under the product row lock whenever stock is offered or shipped.
- `CONSUMED`, `EXPIRED`, and `RELEASED` rows do not count in Reserved/Allocated.

## 9.4 Every reservation/allocation transition

| Event | CARD (v1 immediate capture) | COD |
|---|---|---|
| Checkout | Insert `ACTIVE` qty, `expired_at = now() + CARD_RESERVATION_TTL` (default 15 min) | Insert `ACTIVE` qty, `expired_at = now() + COD_RESERVATION_TTL` (default 24 h; business decision) |
| Attempt `CREATED/INITIATING/OPEN/OPEN_UNRECOVERABLE/UNKNOWN/AUTHORIZED` | Hold remains `ACTIVE`; sweeper must not expire/release while an active attempt exists; payment remains `PROCESSING`/`AUTHORIZED` | No attempt |
| Attempt definitive failure / no capture and TTL elapsed | No active attempt → `ACTIVE` may `EXPIRED`; payment PENDING/EXPIRED; order CANCELLED with no charge | n/a |
| Verified immediate capture | For each remaining non-cancelled line: check unexpired `ACTIVE` (`expired_at > now()`) or fresh `Available >= qty` under ascending product lock (**all-or-nothing v1 — §9.4.1**). If ALL lines pass: convert/create `ALLOCATED` (`expired_at = NULL`). If ANY line fails: allocate **none**, close expired-but-unswept `ACTIVE` rows to `EXPIRED`, payment stays `PAID` (money truth), open `STOCK_SHORTFALL` case (P1, deadline-tracked, see §9.4.1); never consume EXPIRED/RELEASED | n/a |
| Authorization-only success | Payment `AUTHORIZED` (`open_authorized_cents = due_cents`), **no allocation**, **no shipment**; hold stays `ACTIVE` (case/blocker) | n/a |
| Seller accepts COD line (`PENDING → CONFIRMED`) | n/a | Within COD TTL and for remaining qty: `ACTIVE → ALLOCATED`; after TTL item may already be cancelled → `409 ITEM_EXPIRED` |
| COD TTL expires before acceptance | n/a | Unaccepted quantities cancelled via cancellation service: hold `RELEASED`/`EXPIRED`; reduce `due_cents`; all items cancelled → order/payment `CANCELLED`; accepted quantities untouched |
| Seller ships line (`SHIPPED`) | Requires paid gate; reservation `ALLOCATED → CONSUMED`, `products.quantity -= qty` in same transaction; optional check `products.quantity >= 0` | Requires `ALLOCATED` (COD shipment is allowed unpaid); same atomic consume/decrement |
| Seller marks `DELIVERED` | No reservation/stock change | No reservation/stock change; payment still PENDING until collection |
| Partial shipment across lines | Shipped lines CONSUMED; unshipped lines remain ALLOCATED; gate/shipment line-by-line. Partial-quantity shipment of one line is **not supported** in v1 | Same |
| Pre-shipment item/product cancellation (unpaid) | Only if no active payable attempt; reservation reduced or `RELEASED`; no stock change; payment CANCELLED if all cancelled | Reduce reservation; reduce `due_cents`; no refund row; all cancelled → payment CANCELLED |
| Cancellation of captured CARD line before shipment | Reduce/release `ALLOCATED` reservation; no stock change; atomically create `AWAITING_APPROVAL` refund obligation linked to item/cancellation; reserve capacity or rollback | n/a (not collected yet) |
| Cancellation of collected COD line before shipment | n/a | Allowed before shipment; `due_cents` was captured at collection only after all lines delivered, so no post-collection unshipped line exists. If data anomaly, case; no provider refund |
| Refund approved/executed (CARD) | Does **not** automatically release allocation or cancel an item; cancellation service is the only release path. A goodwill/in-flight refund reservation can block shipment via `PAYMENT_FUNDS_RESERVED` until refund resolves/cancels | Manual cash refund after collection does not change reservation/stock (already delivered/consumed) |
| Capture failure/decline | No allocation; attempt stays OPEN if retry allowed, else PENDING/EXPIRED per attempt rules | n/a |
| COD cash collection (`confirm-cod`) | n/a | Only when every remaining non-cancelled ordered quantity is DELIVERED; payment PENDING → PAID with `captured_cents = due_cents`; no reservation/stock change |
| Return/restock after delivery | Out of scope in v1; not triggered by refund | Out of scope; not triggered by refund |
| Legacy `preconsumed_legacy` CONSUMED | Stock was already decremented before cutover. Shipping does not decrement again; pre-shipment cancellation restores exactly cancelled qty once under product lock and closes row to `RELEASED`/0 when remainder reaches 0 | Same for legacy paid COD stock already decremented |

## 9.4.1 Inventory shortfall customer-resolution policy (`STOCK_SHORTFALL`, Revision 1.1)

A captured CARD payment MUST NEVER be silently left paid-but-unfulfilled when inventory cannot be allocated.

**Multi-product order policy (recommended v1: All-or-Nothing):**
- At verified capture, evaluate ALL remaining non-cancelled lines together under ascending product locks.
- **If every line has a valid unexpired `ACTIVE` hold or `Available >= qty`:** allocate every line (`ALLOCATED`, `expired_at = NULL`).
- **If ANY single line lacks stock:** **do NOT partially allocate or partially ship** in v1. Allocate zero lines (close expired-but-unswept holds to `EXPIRED`; leave order `UNFULFILLED`), keep `payments.state = 'PAID'` (money truth), open a P1 `STOCK_SHORTFALL` reconciliation case with `resolution_due_at`.
  - *Alternative (deferred / `REQUIRES BUSINESS DECISION`):* partial allocation + partial refund for unavailable items.
- **Substitution:** **Not supported in v1** (requires price-difference settlement, catalog equivalence, and customer consent flow; future scope if business requests it).

**Complete resolution contract (CARD `PAID` + `STOCK_SHORTFALL`):**

| Dimension | Revision 1.1 rule |
|---|---|
| Payment state | `PAID` (money truth; never reverted to `PENDING`/`FAILED`) |
| Order fulfillment state | `UNFULFILLED` (shipment gate blocks ALL lines while `STOCK_SHORTFALL` is open) |
| Inventory allocation state | No negative stock; no partial allocation under all-or-nothing v1; expired holds closed to `EXPIRED` |
| Partial fulfillment | Not supported in v1 (requires explicit business approval + UX changes to enable) |
| Substitution | Not supported in v1 |
| Refund obligation trigger | Created immediately if admin/operator cancels before deadline, OR **automatically created as `AWAITING_APPROVAL` (`created_by_type='SYSTEM'`, `requested_by_user_id=NULL`, `source_event_id=...`, `actor_key='system:stock_shortfall:<order_id>:<payment_id>'`)** when `resolution_due_at` passes unresolved. Never auto-executes Paymob refund without human approval. |
| Responsible actor | Operations / Admin (`ADMIN` role); seller notified to confirm whether stock can be replenished |
| Customer notification | Emits durable `CUSTOMER_NOTIFICATION_REQUIRED` event at: (1) shortfall detection (paid, urgent stock review, expected update within SLA), (2) SLA escalation / refund obligation creation, (3) resolution (restocked & allocated OR refund initiated/completed) |
| Resolution deadlines | Proposed `STOCK_SHORTFALL_SLA_HOURS = 24 h` (initial decision + auto `AWAITING_APPROVAL` refund obligation if unresolved); `STOCK_SHORTFALL_ESCALATION_HOURS = 48 h` (management/finance page if refund still unapproved/unexecuted). Configurable; **`REQUIRES BUSINESS DECISION`**. |
| Unresolved escalation | P1 page, `escalated_at` stamped on `reconciliation_cases`, dashboard priority banner, unique idempotent system refund obligation created (no duplicate obligations) |
| Valid operator resolutions | (a) Stock replenished → explicit audited re-allocation attempt covering ALL remaining lines (if all succeed, resolve case & proceed to fulfillment); OR (b) Full order/item cancellation → atomic refund obligation → admin approval & Paymob completion |

**COD shortfall contrast:** COD has **not** collected funds (`payments.state = 'PENDING'`, `captured_cents = 0`). If seller acceptance (`PENDING → CONFIRMED`) fails because a hold expired and `Available < qty`, return `409 STOCK_CONFLICT` — no payment captured, no `STOCK_SHORTFALL` financial case, **no refund obligation**. Seller/admin cancels the unavailable line/order via cancellation service (reducing `due_cents`, or closing order/payment `CANCELLED`) and emits customer notification.

## 9.5 Fulfillment SLA, monitoring, and escalation

- **SLA:** `FULFILLMENT_SLA_HOURS` default proposed 48 h after verified CARD capture or COD acceptance (business decision). `COD_COLLECTION_SLA_HOURS` default proposed 24 h after all remaining quantities DELIVERED.
- **Delayed shipment detector** (read-only, periodic): finds `ALLOCATED` reservations on orders with `ACTIVE` items and age beyond SLA, creates/dedupes `FULFILLMENT_OVERDUE` case with `payment_id`, `order_id`, seller/store, age; emits alert and admin list entry. It only alerts/cases; **never auto-cancels, auto-refunds, or auto-releases paid/COD allocations**.
- **Escalation:** seller sees overdue flag in order data notified through operations; admin sees case and dashboard/alert. Customer sees truthful status (`AWAITING_PAYMENT`/`PAID` + item status); no automatic cancellation. Policy: seller/admin must either ship or cancel via cancellation endpoint; CARD cancellation creates refund obligation; COD cancellation reduces `due_cents` before collection. To abate an overdue paid line, explicit cancellation + admin refund must complete; stock returns to Available only via `RELEASED`.
- **COD collection failure:** if all quantities are DELIVERED but cash is not collected/confirmed within SLA, detector raises `COD_COLLECTION_OVERDUE`; payment remains `PENDING` (never fabricated PAID). Admin must collect/confirm via `confirm-cod` or record an investigation note; stock is already CONSUMED at shipment (goods left), no auto restock or cancellation after delivery.
- **Reconciliation policy:** stale allocations, overdue COD collection, and late capture stock shortfalls are surfaced as cases. Refunds/releases are explicit; unresolved cases block nothing silently and remain operator-visible.

## 9.6 COD policy

- Order placement creates `payment PENDING`, `method = COD`, `amount_cents = due_cents = order total`; no Paymob call.
- Seller/admin accepts each item (`PENDING → CONFIRMED`) within `COD_RESERVATION_TTL`, allocating that line. Unaccepted quantities after TTL are cancelled by sweeper through cancellation service, reducing `due_cents`; no refund row.
- COD lines may progress `CONFIRMED → PROCESSING → SHIPPED → DELIVERED` while payment is `PENDING` (explicit exception, event `COD_FULFILLMENT_ALLOWED`). Stock decrements at `SHIPPED`, not at collection.
- **Collection authority/timing:** cash is collected from the customer at/after delivery; **only ADMIN through `PATCH /payments/:paymentId/confirm-cod`** records collection, after all remaining ordered quantities are DELIVERED. `captured_cents = due_cents`, payment `PAID`. Seller confirmation or delivery status alone never marks paid.
- Collected COD refunds use `MANUAL_CASH` refund lifecycle (`REQUESTED/AWAITING_APPROVAL → APPROVED → COMPLETED` via admin cash handover confirmation); Paymob is never called for cash. Unpaid COD cancellation only reduces `due_cents`. Ensure capacity against COD `captured_cents`; completed cash refund increments `refunded_cents` exactly once.
- If COD is shipped and collection fails/never happens, payment remains `PENDING`, `COD_COLLECTION_OVERDUE` case alerts; no provider refund, no automatic stock reversal; finance/operations follow manual collection/reconciliation.

## 9.7 Non-negotiable invariants

1. Only `SHIPPED` changes `products.quantity` (except one-time guarded legacy restock on pre-shipment cancellation of `preconsumed_legacy`). Both stock decrement and `ALLOCATED → CONSUMED` affect exactly one row or transaction rolls back.
2. `Available = OnHand - Reserved - Allocated >= 0` for checkout/shipment; no sale of expired/released hold.
3. An item cannot ship twice; `SHIPPED` requires `PROCESSING` and an `ALLOCATED` reservation (or legacy preconsumed rule) and the method payment gate.
4. CARD gate requires capture minus refunded/reserved/voided covering all remaining unshipped non-cancelled value; `AUTHORIZED` never passes.
5. Cancellation is refused for any line with shipped/delivered quantity; pre-shipment cancellation releases/reduces holds. Paid CARD cancellation creates the refund obligation atomically or rolls back.
6. `ALLOCATED` reservations have no expiry and no automatic release; only cancellation service or shipment closes them.
7. No fulfilment or refund path calls Paymob; payment capture never decrements physical stock.
8. A full refund/void leaves an active order unfillable (`PAYMENT_NOT_CAPTURED`/drift case `REFUNDED_UNSHIPPED_ORDER`); quantities must be explicitly cancelled to release stock.

## Revision 1.2 Finding 8 � Reservation Expiry Policy
Reserved = SUM of ALL ACTIVE reservations, regardless of expires_at. Available = OnHand - Reserved - Allocated. expires_at makes a reservation eligible for payability evaluation but does not remove it from Reserved. Sweeper releases ACTIVE reservation only when provider payability is definitively NO; YES or UNKNOWN remain ACTIVE. Local expiry is not proof of non-payability. Late successful capture while ACTIVE follows existing fulfillment path. If released after authoritative NO then late success accepted, use STOCK_SHORTFALL/reconciliation/refund mechanisms; no oversell. Concurrency relies on existing product row locks and transaction boundaries; limitations documented where exact guarantee cannot be proven.


