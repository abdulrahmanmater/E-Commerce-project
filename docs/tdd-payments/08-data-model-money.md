# 13. Data Model, Money Strategy, and Draft SQL DDL

Complete target DDL is in [`draft-ddl.sql`](./draft-ddl.sql), a design artefact only: **not** under `database/migrations/`, not executed. It targets PostgreSQL 18.x and existing tables `users, addresses, stores, products, carts, cart_items, orders, order_items, inventory_reservations, payments`. Actual migration is split into expand/backfill/validate/cutover/contract (§19).

## 13.1 Money and price consistency across every path

- **Storage:** `BIGINT` minor units (EGP piastres, exponent 2) in `*_cents` columns; TypeScript `bigint`; API cents are JSON safe integers where exposed. `orders.total_cents` and item snapshots are immutable; `payments.amount_cents` is the original obligation; `due_cents` is current collectible after unpaid cancellations; normal CARD capture must equal `due_cents` (paid/refund states do not require `captured=amount` when unpaid items were removed). A verified late capture after closure restores `due_cents = captured_cents = correlated attempt.amount_cents` (actual collected obligation) and creates refund obligation for cancelled value/order; DB checks still enforce `captured_cents <= due_cents <= amount_cents` and full-or-zero capture.
- **Exact conversion:** parse decimal strings with regex `^\d+(\.\d{1,2})?$` and string arithmetic to cents; format cents to major units by integer division; no `parseFloat`, `Number * 100` or float multiplication in payment/cart/order paths. Existing numeric API fields are emitted from cents by exact conversion when within safe integer range.
- **Legacy dual-field consistency & complete verified path audit (Rev 1.1):** while legacy columns exist, **`*_cents` is the sole authoritative representation** for reads, filtering, arithmetic, and snapshots; legacy numeric columns are write-synchronized compatibility mirrors updated in the same SQL statement and enforced by DB CHECK constraints (no silent copy-trigger crutch — missed writers fail loudly with `23514`):
  - `products.price` ↔ `products.price_cents` (`price_cents = ROUND(price*100)::bigint`). Verified code paths:
    - **Create:** `product.service.ts::addProduct` → `product.repository.ts::addProduct` (writes both).
    - **Update:** `product.service.ts::updateProduct` → `product.repository.ts::updateProduct` (when `price !== undefined`, writes both in one `SET`). Note: `updateProductVisibility` and `deleteProduct` do not alter price; no `restoreProduct` exists in the current repo (if added later, must follow the same rule).
    - **Reads & filters:** `product.repository.ts::{getProductById, findProductByStoreIdAndName, getMyProducts, countMyProducts, getAllProducts, countAllProducts, getProductsByIdsForUpdate}` (migrate `minPrice`/`maxPrice` filters from `p.price` to `p.price_cents` using exact decimal-to-cents parsing).
  - **Cart:** `cart.repository.ts::{getCartItems, getCartItemByProductId, sumTotal}` and `cart.service.ts::getCartItems` (currently SQL `p.price * ci.quantity` and `Number(...)`! Replace with `p.price_cents` + `bigint` arithmetic; derive legacy decimal display fields from cents). Cart mutations never alter product price fields.
  - **Checkout:** `checkout.service.ts::checkout` → `checkout.repository.ts::{lockProducts, createOrder, createOrderItems}` (locks products, verifies `Available`, computes `total_cents` in `bigint`, writes `total_cents`+`total_price`, `unit_price_cents`+`item_price`, and payment `amount_cents`+`amount` in one transaction/statement per table).
  - **Orders & snapshots:** `order.repository.ts::{getOrdersByUserId, countAllOrders, getOrderByOrderIdAndUserId}`, `orderItems.repository.ts::{getOrderItemsByOrderId, countAllOrderItems}` (migrate `minTotalPrice`/`maxTotalPrice`/`minItemPrice`/`maxItemPrice` filters to `*_cents`).
  - **Payments:** `payment.repository.ts::{createPayment, getPaymentCheckoutData}` writes `amount_cents`+`amount` together; `due_cents`/counters/attempts/provider transactions/refunds/voids/cancellations are cents-only. `payments.amount_cents = ROUND(amount*100)::bigint`. Paymob adapter receives integer `amount_cents`.
  - **Staged migration:** (1) Expand nullable `*_cents`, (2) Preflight (>2 decimal values abort) + backfill, (3) `NOT VALID` CHECKs → `VALIDATE` → `SET NOT NULL`, (4) Maintenance-window cutover deploying dual-write/cents-authoritative code, (5) Soak with zero `23514` violations, (6) Separately approved contract drop of legacy numeric columns and mirror CHECKs together.
- **Constraints:** money positive/nonneg, `due_cents <= amount_cents`, `open_authorized_cents <= due_cents` (and `0` outside `AUTHORIZED`), `captured_cents <= due_cents`, `captured_cents = 0 OR captured_cents = due_cents`, refund/void bounds, scalar item/reservation checks, and immutable capture-snapshot evidence checks listed in §13.4.

## 13.2 Logical table summary

| Table | Role / key constraints |
|---|---|
| `payments` (altered) | One per order `UNIQUE(order_id)`, supporting `UNIQUE(id, order_id)`; `open_authorized_cents` (Option A, 0 outside `AUTHORIZED`); counters, capture evidence, provider claim, legacy-consistency check |
| `payment_attempts` (new) | Mandatory actor/operation/key unique; `UNIQUE(id, payment_id)`; unique `special_reference`; partial unique provider intention/order id; active-state partial unique includes `OPEN_UNRECOVERABLE` and `AUTHORIZED`; `OPEN` requires non-null secret, `OPEN_UNRECOVERABLE` requires null secret; provenance/snapshot |
| `provider_transactions` (new) | Mirror keyed `(provider, provider_transaction_id)`, `UNIQUE(id, payment_id)`; composite FK `(attempt_id, payment_id)`; **allowlisted `verified_evidence JSONB` (NO raw JSONB!)**, immutable `capture_evidence_snapshot`, `evidence_hash`, trigger protecting applied capture evidence |
| `refunds` + `refund_items` (new) | `created_by_type` (`USER`/`SYSTEM`), nullable `requested_by_user_id`, `source_event_id` FK (deferred `ALTER TABLE`), mandatory approval for `SYSTEM`, `UNIQUE(id, order_id)`, composite FKs to `payments`/`provider_transactions` (source + child `provider_refund_transaction_pk`); `refund_items` adds `order_id NOT NULL` + two composite FKs |
| `voids` (new) | `UNIQUE(id, order_id)`; composite FKs to `payments`/`provider_transactions` (source + child `provider_void_transaction_pk`); separate admin-only lifecycle/evidence/events; trigger validates source kind |
| `order_cancellations`, `order_item_cancellations` (new) | Mandatory actor/operation/key/fingerprint, stored response snapshot; `order_item_cancellations` composite FKs `(order_item_id, order_id)` and `(refund_id, order_id)` |
| `webhook_inbox` (new) | Metadata-only rejected rows; bounded temporary verified raw/payload; `archived_summary` allowlisted archive, `raw_scrub_due_at`, `hard_retention_expires_at`, `raw_redacted_at`; no raw signature; hint columns; unique delivery hash; lease/retry |
| `payment_events` (new) | Append-only immutable journal via trigger; `actor_type`, `actor_key`, composite FKs (matching `MATCH SIMPLE` for unmatched webhooks) |
| `reconciliation_cases` (new) | Deduped operator-visible cases; `resolution_due_at`, `escalated_at`; composite FKs for `(payment_id, order_id)`, `(attempt_id, payment_id)`, `(refund_id, order_id)`, `(void_id, order_id)` |
| `orders`, `order_items`, `products`, `inventory_reservations` (altered) | Cents + legacy mirror checks, state/counter columns, cancellation/refund counters, reservation state/expiry/preconsumed flag, replaced indexes/constraints |

All financial foreign keys use `ON DELETE RESTRICT`; `refund_items` also RESTRICT (no cascade delete of financial evidence). No delete endpoint exists for financial rows; updates are guarded transitions.

## 13.3 Enums and defaults

New enums: `payment_state`, `payment_attempt_state` (incl. `OPEN_UNRECOVERABLE`), `actor_type` (`USER`, `SYSTEM`), `provider_txn_kind`, `capture_evidence_kind`, `record_provenance`, `provider_claim_kind`, `refund_channel`, `refund_state`, `refund_source_kind`, `refund_completion_evidence`, `void_kind`, `void_state`, `void_completion_evidence`, `order_payment_state`, `order_fulfillment_state`, `inventory_reservation_state`, `webhook_inbox_status`, `webhook_outcome`, `reconciliation_case_type`, `reconciliation_status`, `payment_event_source`, `job_run_status`.

## 13.4 Constraints beyond columns (incl. composite ownership integrity, Rev 1.1)

- **Composite referential integrity:** PostgreSQL enforces cross-parent ownership declaratively via supporting `UNIQUE` constraints (`payments(id, order_id)`, `order_items(id, order_id)`, `payment_attempts(id, payment_id)`, `provider_transactions(id, payment_id)`, `refunds(id, order_id)`, `voids(id, order_id)`) plus composite FKs paired with `NOT NULL` or required-parent `CHECK`s (closing PostgreSQL's `MATCH SIMPLE` nullable gap). Targeted triggers are used ONLY where declarative FKs cannot filter on non-key columns: `refunds_validate_provider_txns()`, `voids_validate_provider_txns()`, and `provider_transactions_protect_capture_evidence()`. Invariants that **cannot** be enforced declaratively: (1) `provider_transactions.parent_provider_transaction_id` (child callbacks may arrive before parents → drift query `ORPHAN_PROVIDER_PARENT`), (2) `SUM(order_item_cancellations.quantity) = order_items.cancelled_quantity` (→ `CANCELLED_QUANTITY_DRIFT`), (3) polymorphic `payments.provider_claim_kind/id` (→ `DANGLING_PROVIDER_CLAIM`), (4) `refunds.provider_refund_transaction_id` prior to child webhook arrival (`provider_refund_transaction_pk` composite FK required once `SUCCEEDED`).
- **Payments:** `payments_amount_cents_positive`, `payments_due_cents_range`, `payments_open_authorized_cents_range` (`<= due_cents`), `payments_captured_cents_range`, refund/reserved/void bounds, state/counter consistency, CARD capture evidence non-null/COD null, `AUTHORIZED` has `open_authorized_cents = due_cents > 0` and `captured_cents = 0`, **every non-`AUTHORIZED` state has `open_authorized_cents = 0`**, `VOIDED` has `voided_cents=captured_cents` and zero refunds/reserved, `UNIQUE(order_id)`, `UNIQUE(id, order_id)`, provider claim pair check, legacy amount match.
- **Attempts:** unique `(initiated_by_user_id, 'CARD_INTENTION', idempotency_key)`; `UNIQUE(id, payment_id)`; `special_reference` unique; partial unique `(provider, provider_intention_id)` and `(provider, provider_intention_order_id)`; one active attempt per payment for `CREATED/INITIATING/OPEN/OPEN_UNRECOVERABLE/UNKNOWN/AUTHORIZED`; `OPEN` requires non-null encrypted secret; `OPEN_UNRECOVERABLE` requires null secret + recovered provider ids; terminal states have `closed_at`; provenance snapshot check.
- **Provider transactions:** unique `(provider, provider_transaction_id)`, `UNIQUE(id, payment_id)`; composite FK `(attempt_id, payment_id)` + `attempt_requires_payment`; one `applied_as_capture` per payment; `IMMEDIATE_CAPTURE_V1` checks immutable `capture_evidence_snapshot` (incl. `is_standalone_payment=true`, `has_parent_transaction=false`, `is_auth=false`, `is_capture=false`, `is_voided=false`, `is_refunded=false`) so later parent refund/void updates never break CHECK; allowlisted `verified_evidence JSONB` (no raw payloads); `LEGACY_PAID_BACKFILL` requires `LEGACY_BACKFILL` provenance and null inbox.
- **Refunds & refund items:** `created_by_type` actor checks (`requested_by_user_id` nullable for `SYSTEM`, required `source_event_id`, mandatory approval before leaving `AWAITING_APPROVAL`); composite FKs for `(payment_id, order_id)`, source txn, and child `provider_refund_transaction_pk`; `refund_items` carries `order_id NOT NULL` + two composite FKs ensuring `order_item_id` belongs to the refund's order; `SUCCEEDED`/`COMPLETED` require matching evidence + `completed_at`.
- **Voids:** composite FKs for `(payment_id, order_id)`, source txn, and child `provider_void_transaction_pk`; mandatory idempotency; full amount enforced in service/state; one in-flight void per payment; `SUCCEEDED` requires `PAYMOB_VERIFIED_VOID` + `provider_void_transaction_pk` + `completed_at`.
- **Cancellations:** unique `(actor_key, operation, idempotency_key)`; actor matches `cancelled_by_user_id`; response snapshot NOT NULL; `order_item_cancellations` composite FKs `(order_item_id, order_id)` and `(refund_id, order_id)`.
- **Webhook inbox:** `raw_body`/`payload` nullable for rejected metadata rows AND redacted rows (`raw_redacted_at IS NOT NULL => raw_body IS NULL AND payload IS NULL AND archived_summary IS NOT NULL`); `raw_scrub_due_at`, `hard_retention_expires_at` NOT NULL for verified rows; `octet_length(raw_body) <= 1048576`; 32-byte hashes; unique `(provider, delivery_hash)`; no `signature` column; hints named `hint_*`.
- **Inventory:** `quantity >= 0`, `RELEASED` rows have `quantity = 0` and every other state has `quantity > 0`, `ACTIVE` requires non-null expiry, `ALLOCATED` requires `expired_at IS NULL`, `expired_at IS NULL OR expired_at > created_at`, `preconsumed_legacy ⇒ state='CONSUMED'`; unique open `(order_item_id) WHERE state IN ('ACTIVE','ALLOCATED')`.
- **Reconciliation/events/jobs:** unique case `dedupe_key`; `resolution_due_at`/`escalated_at`; resolved requires resolver/time/nonblank note; events immutable by trigger + composite FKs; job runs finish timestamp check.
- **Legacy validation:** all composite FKs live on newly added tables created in Expand phase, so pre-existing legacy rows never break them; synthetic `LEGACY_BACKFILL` inserts must satisfy every composite FK from creation.

## 13.5 Draft SQL and actual migration operations

`draft-ddl.sql` contains target definitions and comments, not an executable migration. The real migration must discover existing constraints rather than assume names. The checked-in schema dump defines `CHECK (quantity > 0)`, `expired_at NOT NULL`, and `CHECK (expired_at > created_at)` on `inventory_reservations`; each target environment must rediscover and verify these definitions before dropping them. The exact pre-expand operation to include in the reviewed migration is:

```sql
DO $$
DECLARE r record; n integer;
BEGIN
  SELECT count(*) INTO n FROM pg_constraint
   WHERE conrelid = 'inventory_reservations'::regclass AND contype = 'c'
     AND pg_get_constraintdef(oid) = 'CHECK ((quantity > 0))';
  IF n <> 1 THEN RAISE EXCEPTION 'expected exactly one inventory_reservations quantity > 0 check, found %', n; END IF;
  FOR r IN SELECT conname FROM pg_constraint
    WHERE conrelid = 'inventory_reservations'::regclass AND contype = 'c'
      AND pg_get_constraintdef(oid) = 'CHECK ((quantity > 0))'
  LOOP EXECUTE format('ALTER TABLE inventory_reservations DROP CONSTRAINT %I', r.conname); END LOOP;

  SELECT count(*) INTO n FROM pg_constraint
   WHERE conrelid = 'inventory_reservations'::regclass AND contype = 'c'
     AND pg_get_constraintdef(oid) = 'CHECK ((expired_at > created_at))';
  IF n <> 1 THEN RAISE EXCEPTION 'expected exactly one inventory_reservations expired_at order check, found %', n; END IF;
  FOR r IN SELECT conname FROM pg_constraint
    WHERE conrelid = 'inventory_reservations'::regclass AND contype = 'c'
      AND pg_get_constraintdef(oid) = 'CHECK ((expired_at > created_at))'
  LOOP EXECUTE format('ALTER TABLE inventory_reservations DROP CONSTRAINT %I', r.conname); END LOOP;
END $$;
ALTER TABLE inventory_reservations ALTER COLUMN expired_at DROP NOT NULL;
```

Then add `state`/timestamps/flag, backfill state from legacy `status`, add `quantity >= 0`, positive-unless-released, state/expiry checks and new `expired_at IS NULL OR expired_at > created_at`, drop old reservation indexes, and create unique open + ACTIVE expiry indexes after verifying no duplicate open rows. For price/order/payment legacy fields, preflight verifies exact cent conversion, backfill `*_cents`, add/validate consistency checks; application dual-writes both fields in the same statement until contract drop. Full rollout and reversible/irreversible steps are in §19.

## Revision 1.2 Finding 8 � Reservation Expiry Policy
Reserved = SUM of ALL ACTIVE reservations, regardless of expires_at. Available = OnHand - Reserved - Allocated. expires_at makes a reservation eligible for payability evaluation but does not remove it from Reserved. Sweeper releases ACTIVE reservation only when provider payability is definitively NO; YES or UNKNOWN remain ACTIVE. Local expiry is not proof of non-payability. Late successful capture while ACTIVE follows existing fulfillment path. If released after authoritative NO then late success accepted, use STOCK_SHORTFALL/reconciliation/refund mechanisms; no oversell. Concurrency relies on existing product row locks and transaction boundaries; limitations documented where exact guarantee cannot be proven.

