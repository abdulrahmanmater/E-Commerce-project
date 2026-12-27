-- =====================================================================
-- DRAFT TARGET DDL ONLY — REVISION 1.2 — NOT A MIGRATION FILE — DO NOT EXECUTE
-- Target payment-domain schema (TDD Section 13). Kept in docs/ on purpose.
-- Illustrates target definitions and constraints; it is NOT ordered as an
-- executable expand/backfill/contract migration. Every SET NOT NULL /
-- VALIDATE constraint shown becomes legal only after the backfill described
-- in Section 19 has populated and validated the column/row set.
-- Assumes PostgreSQL 18.x and the existing tables:
--   users, addresses, stores, products, carts, cart_items, orders,
--   order_items, inventory_reservations, payments
-- All *_cents columns are BIGINT minor units (EGP piastres).
-- Legacy numeric columns remain readable/writable in lockstep with cents
-- until the separately reviewed contract migration drops them.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 0. Migration bookkeeping (introduced with the migration runner)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS schema_migrations (
  version    text PRIMARY KEY,
  checksum   text NOT NULL,
  applied_at timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- 0.5 REFERENCE PRE-STEP FOR THE REAL MIGRATION (catalog discovery, not
--     name assumptions; constraints and indexes are derived from the
--     checked-in database(v2).txt dump and MUST be rediscovered and
--     verified in each target environment before any drop):
--       CHECK ((quantity > 0)) on inventory_reservations
--       CHECK ((expired_at > created_at)) on inventory_reservations
--       inventory_reservations.expired_at NOT NULL
--     The reviewed migration must run this discovery/verification first,
--     fail closed if counts differ from 1, then drop old checks and NOT NULL:
--
--     DO $$
--     DECLARE r record; n integer;
--     BEGIN
--       SELECT count(*) INTO n FROM pg_constraint
--        WHERE conrelid = 'inventory_reservations'::regclass AND contype = 'c'
--          AND pg_get_constraintdef(oid) = 'CHECK ((quantity > 0))';
--       IF n <> 1 THEN RAISE EXCEPTION 'expected one quantity > 0 check, found %', n; END IF;
--       FOR r IN SELECT conname FROM pg_constraint
--         WHERE conrelid = 'inventory_reservations'::regclass AND contype = 'c'
--           AND pg_get_constraintdef(oid) = 'CHECK ((quantity > 0))'
--       LOOP EXECUTE format('ALTER TABLE inventory_reservations DROP CONSTRAINT %I', r.conname); END LOOP;
--
--       SELECT count(*) INTO n FROM pg_constraint
--        WHERE conrelid = 'inventory_reservations'::regclass AND contype = 'c'
--          AND pg_get_constraintdef(oid) = 'CHECK ((expired_at > created_at))';
--       IF n <> 1 THEN RAISE EXCEPTION 'expected one expired_at order check, found %', n; END IF;
--       FOR r IN SELECT conname FROM pg_constraint
--         WHERE conrelid = 'inventory_reservations'::regclass AND contype = 'c'
--           AND pg_get_constraintdef(oid) = 'CHECK ((expired_at > created_at))'
--       LOOP EXECUTE format('ALTER TABLE inventory_reservations DROP CONSTRAINT %I', r.conname); END LOOP;
--     END $$;
--     ALTER TABLE inventory_reservations ALTER COLUMN expired_at DROP NOT NULL;
--
--     Also discover and drop obsolete reservation indexes (including the old
--     ACTIVE-only unique index) by catalog definition only AFTER state
--     backfill/validation. Contract phase drops old numeric legacy columns,
--     old payment indexes, and legacy enums/types using the same catalog
--     discovery rule.
--     Preflight must verify exact cent conversion and duplicate checks before
--     adding any CHECK; add existing-row constraints NOT VALID then VALIDATE.
-- ---------------------------------------------------------------------

-- ---------------------------------------------------------------------
-- 1. New enumerated types (new names so old enums can be dropped later)
-- ---------------------------------------------------------------------
CREATE TYPE payment_state AS ENUM (
  'PENDING', 'PROCESSING', 'AUTHORIZED', 'PAID', 'PARTIALLY_REFUNDED',
  'REFUNDED', 'VOIDED', 'CANCELLED', 'EXPIRED'
);

CREATE TYPE payment_attempt_state AS ENUM (
  'CREATED', 'INITIATING', 'OPEN', 'OPEN_UNRECOVERABLE', 'UNKNOWN',
  'AUTHORIZED', 'SUCCEEDED', 'FAILED', 'EXPIRED', 'CANCELLED'
);

-- Independently verified provider payability status (Revision 1.2 Finding 7).
-- Existence at the provider NEVER implies 'YES'; missing, stale, or
-- inconclusive inquiry results MUST remain 'UNKNOWN'.
CREATE TYPE provider_payability_state AS ENUM ('YES', 'NO', 'UNKNOWN');

CREATE TYPE actor_type AS ENUM ('USER', 'SYSTEM');

CREATE TYPE provider_txn_kind AS ENUM (
  'PAYMENT', 'AUTHORIZATION', 'CAPTURE', 'REFUND', 'VOID', 'UNKNOWN'
);

CREATE TYPE capture_evidence_kind AS ENUM (
  'IMMEDIATE_CAPTURE_V1', 'LEGACY_PAID_BACKFILL'
);

CREATE TYPE record_provenance AS ENUM ('LIVE', 'LEGACY_BACKFILL');

CREATE TYPE provider_claim_kind AS ENUM ('REFUND', 'VOID');

CREATE TYPE refund_channel AS ENUM ('PAYMOB', 'MANUAL_CASH');

CREATE TYPE refund_state AS ENUM (
  'AWAITING_APPROVAL', 'REQUESTED', 'SUBMITTING', 'UNKNOWN', 'ACCEPTED',
  'APPROVED', 'SUCCEEDED', 'COMPLETED', 'FAILED', 'CANCELLED'
);

CREATE TYPE refund_source_kind AS ENUM (
  'APPLIED_CAPTURE', 'DUPLICATE_CAPTURE', 'COD_COLLECTION'
);

CREATE TYPE refund_completion_evidence AS ENUM (
  'PAYMOB_VERIFIED_COMPLETION', 'CASH_HANDOVER_CONFIRMED'
);

CREATE TYPE void_kind AS ENUM (
  'AUTHORIZATION_REVERSAL', 'CAPTURED_TRANSACTION_VOID'
);

CREATE TYPE void_state AS ENUM (
  'REQUESTED', 'SUBMITTING', 'UNKNOWN', 'ACCEPTED', 'SUCCEEDED',
  'FAILED', 'CANCELLED'
);

CREATE TYPE void_completion_evidence AS ENUM ('PAYMOB_VERIFIED_VOID');

CREATE TYPE order_payment_state AS ENUM (
  'UNPAID', 'AWAITING_PAYMENT', 'AUTHORIZED', 'PAID',
  'PARTIALLY_REFUNDED', 'REFUNDED', 'VOIDED', 'CANCELLED', 'EXPIRED'
);

CREATE TYPE order_fulfillment_state AS ENUM (
  'UNFULFILLED', 'PARTIALLY_SHIPPED', 'PARTIALLY_FULFILLED',
  'FULFILLED', 'CANCELLED'
);

CREATE TYPE inventory_reservation_state AS ENUM (
  'ACTIVE', 'ALLOCATED', 'CONSUMED', 'EXPIRED', 'RELEASED'
);

CREATE TYPE webhook_inbox_status AS ENUM (
  'PENDING', 'PROCESSING', 'RETRY', 'DONE', 'DEAD_LETTER',
  'REJECTED_SIGNATURE', 'REJECTED_MALFORMED'
);

CREATE TYPE webhook_outcome AS ENUM (
  'APPLIED', 'NOOP_DUPLICATE', 'NOOP_STALE', 'PENDING_RECORDED',
  'UNMATCHED', 'NEEDS_RECONCILIATION',
  'REJECTED_INVALID_SIGNATURE', 'REJECTED_MALFORMED'
);

CREATE TYPE reconciliation_status AS ENUM (
  'OPEN', 'ACKNOWLEDGED', 'RESOLVED'
);

CREATE TYPE reconciliation_case_type AS ENUM (
  'UNMATCHED_WEBHOOK', 'AMOUNT_MISMATCH', 'CURRENCY_MISMATCH',
  'INTEGRATION_MISMATCH', 'CALLBACK_ORDER_CONFLICT',
  'PROVIDER_REFERENCE_CONFLICT', 'UNSUPPORTED_CAPTURE_FLAGS',
  'UNRECOVERABLE_ATTEMPT_SECRET',
  'LATE_CAPTURE_AFTER_EXPIRE', 'PAID_CANCELLED_ORDER',
  'DUPLICATE_CAPTURE', 'STOCK_SHORTFALL', 'AUTHORIZATION_ONLY_OBSERVED',
  'PARTIAL_CAPTURE_UNSUPPORTED', 'CAPTURE_FAILED_OBSERVED',
  'CAPTURE_EVENT_UNEXPECTED', 'UNKNOWN_ATTEMPT_AGING',
  'UNKNOWN_ATTEMPT_CONFLICT', 'REFUND_UNKNOWN_AGING',
  'VOID_UNKNOWN_AGING', 'REFUND_AMOUNT_MISMATCH',
  'REFUND_CORRELATION_AMBIGUOUS',
  'EXTERNAL_REFUND_OBSERVED', 'EXTERNAL_VOID_OBSERVED',
  'ORDER_PAYMENT_STATE_MISMATCH', 'ORDER_MISSING_PAYMENT',
  'DUPLICATE_AGGREGATE_PAYMENT', 'FINANCIAL_TOTALS_MISMATCH',
  'CAPTURE_TOTAL_MISMATCH', 'SHIPMENT_WITHOUT_PAYMENT_AUTHORITY',
  'CANCELLED_QUANTITY_DRIFT', 'DANGLING_PROVIDER_CLAIM',
  'ORPHAN_PROVIDER_PARENT', 'OVERDUE_UNREDACTED_WEBHOOK_PAYLOAD',
  'PAID_WITHOUT_CAPTURE',
  'ALLOCATED_WITHOUT_PAYMENT', 'INBOX_DEAD_LETTER',
  'WEBHOOK_PROCESSING_FAILED', 'UNCLASSIFIED_TRANSACTION_EVENT',
  'LEGACY_INTENTION_RECONCILIATION', 'LEGACY_CAPTURE_UNVERIFIED',
  'LEGACY_DATA_ANOMALY', 'REFUNDED_UNSHIPPED_ORDER',
  'FULFILLMENT_OVERDUE', 'COD_COLLECTION_OVERDUE', 'COUNTER_DRIFT',
  'REFUND_OVER_CAPACITY', 'INBOX_STUCK_PROCESSING',
  'EXTENDED_RESERVATION_HOLD', 'NEGATIVE_AVAILABLE_STOCK'
);

CREATE TYPE payment_event_source AS ENUM (
  'API', 'WEBHOOK', 'JOB', 'ADMIN', 'SYSTEM', 'MIGRATION'
);

CREATE TYPE job_run_status AS ENUM ('RUNNING', 'SUCCEEDED', 'FAILED');

-- ---------------------------------------------------------------------
-- 2. Alters to existing tables (expand phase; backfills run BEFORE
--    SET NOT NULL / VALIDATE; legacy columns dropped in a later,
--    separately reviewed contract migration after application cutover)
-- ---------------------------------------------------------------------

-- products: authoritative cents price; legacy products.price kept in lockstep
-- until contract. Every product create/update/restore path writes BOTH fields in
-- one statement; the CHECK makes one-sided writes impossible.
ALTER TABLE products ADD COLUMN price_cents BIGINT;
-- Backfill: UPDATE products SET price_cents = ROUND(price * 100)::bigint WHERE price_cents IS NULL;
ALTER TABLE products
  ADD CONSTRAINT products_price_cents_positive CHECK (price_cents > 0),
  ADD CONSTRAINT products_price_cents_matches_legacy
    CHECK (price_cents = ROUND(price * 100)::bigint),
  ALTER COLUMN price_cents SET NOT NULL;
-- Existing products_price_check (price > 0) and products_quantity_check
-- (quantity >= 0) stay during transition.

-- orders: explicit payment + fulfillment state; immutable original total in cents
ALTER TABLE orders
  ADD COLUMN total_cents BIGINT,
  ADD COLUMN payment_state order_payment_state NOT NULL DEFAULT 'UNPAID',
  ADD COLUMN fulfillment_state order_fulfillment_state NOT NULL DEFAULT 'UNFULFILLED',
  ADD COLUMN cancelled_at timestamptz,
  ADD COLUMN cancel_reason text;
-- Backfill: UPDATE orders SET total_cents = ROUND(total_price * 100)::bigint;
ALTER TABLE orders
  ADD CONSTRAINT orders_total_cents_positive CHECK (total_cents > 0),
  ADD CONSTRAINT orders_total_cents_matches_legacy
    CHECK (total_cents = ROUND(total_price * 100)::bigint),
  ADD CONSTRAINT orders_fulfillment_cancelled_consistency
    CHECK (fulfillment_state <> 'CANCELLED' OR cancelled_at IS NOT NULL),
  ADD CONSTRAINT orders_payment_cancelled_consistency
    CHECK (payment_state <> 'CANCELLED' OR cancelled_at IS NOT NULL),
  ALTER COLUMN total_cents SET NOT NULL;

-- order_items: unit price snapshot, cancellation + refund counters
ALTER TABLE order_items
  ADD COLUMN unit_price_cents BIGINT,
  ADD COLUMN cancelled_quantity INTEGER NOT NULL DEFAULT 0,
  ADD COLUMN refund_reserved_cents BIGINT NOT NULL DEFAULT 0,
  ADD COLUMN refunded_cents BIGINT NOT NULL DEFAULT 0,
  ADD COLUMN refund_reserved_quantity INTEGER NOT NULL DEFAULT 0,
  ADD COLUMN refunded_quantity INTEGER NOT NULL DEFAULT 0;
-- Backfill: UPDATE order_items SET unit_price_cents = ROUND(item_price * 100)::bigint;
ALTER TABLE order_items
  ADD CONSTRAINT order_items_unit_price_cents_positive CHECK (unit_price_cents > 0),
  ADD CONSTRAINT order_items_unit_price_cents_matches_legacy
    CHECK (unit_price_cents = ROUND(item_price * 100)::bigint),
  ADD CONSTRAINT order_items_cancelled_quantity_range
    CHECK (cancelled_quantity BETWEEN 0 AND quantity),
  ADD CONSTRAINT order_items_refund_reserved_cents_nonneg CHECK (refund_reserved_cents >= 0),
  ADD CONSTRAINT order_items_refunded_cents_nonneg CHECK (refunded_cents >= 0),
  ADD CONSTRAINT order_items_refund_cents_capacity
    CHECK (refund_reserved_cents + refunded_cents <= unit_price_cents * quantity),
  ADD CONSTRAINT order_items_refund_quantities_nonneg
    CHECK (refund_reserved_quantity >= 0 AND refunded_quantity >= 0),
  ADD CONSTRAINT order_items_refund_quantity_capacity
    CHECK (refund_reserved_quantity + refunded_quantity <= quantity),
  ADD CONSTRAINT order_items_id_order_unique UNIQUE (id, order_id),
  ALTER COLUMN unit_price_cents SET NOT NULL;

-- inventory_reservations: state enum (ACTIVE/ALLOCATED/CONSUMED/EXPIRED/RELEASED),
-- ALLOCATED has no expiry; only RELEASED rows have quantity 0. The old
-- quantity>0 / expired_at>created_at checks and expired_at NOT NULL are removed
-- by the catalog-discovery pre-step above before these target constraints.
ALTER TABLE inventory_reservations
  ADD COLUMN state inventory_reservation_state,
  ADD COLUMN allocated_at timestamptz,
  ADD COLUMN closed_at timestamptz,
  ADD COLUMN preconsumed_legacy BOOLEAN NOT NULL DEFAULT FALSE;
-- Backfill: UPDATE inventory_reservations SET state = status::text::inventory_reservation_state;
ALTER TABLE inventory_reservations
  ADD CONSTRAINT inventory_reservations_state_requires_expiry CHECK (
    state <> 'ACTIVE' OR (expired_at IS NOT NULL AND expired_at > created_at)
  ),
  ADD CONSTRAINT inventory_reservations_allocated_no_expiry CHECK (
    state <> 'ALLOCATED' OR expired_at IS NULL
  ),
  ADD CONSTRAINT inventory_reservations_expired_after_created CHECK (
    expired_at IS NULL OR expired_at > created_at
  ),
  ADD CONSTRAINT inventory_reservations_quantity_nonneg CHECK (quantity >= 0),
  ADD CONSTRAINT inventory_reservations_quantity_positive_unless_released CHECK (
    (state = 'RELEASED' AND quantity = 0)
    OR (state <> 'RELEASED' AND quantity > 0)
  ),
  ADD CONSTRAINT inventory_reservations_preconsumed_legacy_consumed CHECK (
    NOT preconsumed_legacy OR state = 'CONSUMED'
  ),
  ALTER COLUMN state SET DEFAULT 'ACTIVE',
  ALTER COLUMN state SET NOT NULL;
-- preconsumed_legacy marks legacy rows whose stock was already decremented at
-- payment capture under the old model: shipping them must not decrement again
-- and pre-shipment cancellation restores only the cancelled quantity exactly
-- once (Section 19.3). It closes to RELEASED/0/false when remainder is zero.
CREATE UNIQUE INDEX inventory_reservations_one_open_per_order_item
  ON inventory_reservations (order_item_id)
  WHERE state IN ('ACTIVE', 'ALLOCATED');
CREATE INDEX inventory_reservations_active_expiry_idx
  ON inventory_reservations (expired_at) WHERE state = 'ACTIVE';
CREATE INDEX inventory_reservations_allocated_age_idx
  ON inventory_reservations (allocated_at) WHERE state = 'ALLOCATED';
-- Migration order: create the unique open index only after state backfill and
-- duplicate check; drop old reservation indexes afterwards (listed in 0.5).

-- payments: single obligation per order, explicit state and counters.
-- open_authorized_cents (Option A) represents ONLY currently open, uncaptured,
-- unreversed authorization balance — it is ALWAYS 0 for Immediate Capture and
-- COD, and equals due_cents ONLY when state = 'AUTHORIZED'.
-- CHECK constraints make authorization-only != paid, capture full-or-zero,
-- refund capacity and void separation impossible to bypass.
ALTER TABLE payments
  ADD COLUMN state payment_state,
  ADD COLUMN amount_cents BIGINT,
  ADD COLUMN due_cents BIGINT,
  ADD COLUMN open_authorized_cents BIGINT NOT NULL DEFAULT 0,
  ADD COLUMN captured_cents BIGINT NOT NULL DEFAULT 0,
  ADD COLUMN refunded_cents BIGINT NOT NULL DEFAULT 0,
  ADD COLUMN refund_reserved_cents BIGINT NOT NULL DEFAULT 0,
  ADD COLUMN voided_cents BIGINT NOT NULL DEFAULT 0,
  ADD COLUMN capture_evidence capture_evidence_kind,
  ADD COLUMN provider_claim_kind provider_claim_kind,
  ADD COLUMN provider_claim_id BIGINT,
  ADD COLUMN closed_at timestamptz;
-- Backfill notes: amount_cents = ROUND(amount*100); due_cents = amount_cents;
-- open_authorized_cents = 0 for all Immediate Capture / COD / closed rows;
-- state mapped from legacy status (FAILED -> CANCELLED + anomaly case; never
-- paid); legacy PAID CARD => captured>0 with capture_evidence
-- LEGACY_PAID_BACKFILL only when unique provider_transaction_id was proven,
-- otherwise LEGACY_DATA_ANOMALY; legacy PAID COD => captured=due,
-- capture_evidence NULL; EXPIRED/CANCELLED/REFUNDED/VOIDED closed_at=now();
-- legacy CARD PAID creates synthetic LEGACY_BACKFILL attempt/transaction(s).
ALTER TABLE payments
  ADD CONSTRAINT payments_amount_cents_positive CHECK (amount_cents > 0),
  ADD CONSTRAINT payments_amount_cents_matches_legacy
    CHECK (amount_cents = ROUND(amount * 100)::bigint),
  ADD CONSTRAINT payments_due_cents_range
    CHECK (due_cents >= 0 AND due_cents <= amount_cents),
  ADD CONSTRAINT payments_open_authorized_cents_range
    CHECK (open_authorized_cents >= 0 AND open_authorized_cents <= due_cents),
  ADD CONSTRAINT payments_captured_cents_range
    CHECK (captured_cents >= 0 AND captured_cents <= due_cents),
  ADD CONSTRAINT payments_capture_is_full_or_zero
    CHECK (captured_cents = 0 OR captured_cents = due_cents),
  ADD CONSTRAINT payments_refunded_cents_nonneg CHECK (refunded_cents >= 0),
  ADD CONSTRAINT payments_refund_reserved_cents_nonneg CHECK (refund_reserved_cents >= 0),
  ADD CONSTRAINT payments_voided_cents_nonneg CHECK (voided_cents >= 0),
  ADD CONSTRAINT payments_refund_capacity
    CHECK (refunded_cents + refund_reserved_cents <= captured_cents),
  ADD CONSTRAINT payments_state_paid_has_capture
    CHECK (state NOT IN ('PAID','PARTIALLY_REFUNDED','REFUNDED','VOIDED')
      OR captured_cents > 0),
  ADD CONSTRAINT payments_unpaid_states_no_capture
    CHECK (state IN ('PAID','PARTIALLY_REFUNDED','REFUNDED','VOIDED')
      OR (captured_cents = 0 AND refunded_cents = 0
          AND refund_reserved_cents = 0 AND voided_cents = 0)),
  ADD CONSTRAINT payments_authorized_state
    CHECK (state <> 'AUTHORIZED'
      OR (method = 'CARD' AND due_cents > 0 AND open_authorized_cents = due_cents
          AND captured_cents = 0 AND capture_evidence IS NULL)),
  ADD CONSTRAINT payments_non_authorized_no_open_auth CHECK (
    state = 'AUTHORIZED' OR open_authorized_cents = 0
  ),
  ADD CONSTRAINT payments_capture_evidence_matches_method
    CHECK (
      (method = 'CARD' AND state IN ('PAID','PARTIALLY_REFUNDED','REFUNDED','VOIDED')
        AND capture_evidence IS NOT NULL)
      OR (method = 'CARD' AND state NOT IN ('PAID','PARTIALLY_REFUNDED','REFUNDED','VOIDED')
        AND capture_evidence IS NULL)
      OR (method = 'COD' AND capture_evidence IS NULL)
    ),
  ADD CONSTRAINT payments_paid_state_counters
    CHECK (state <> 'PAID' OR (refunded_cents = 0 AND voided_cents = 0)),
  ADD CONSTRAINT payments_partial_refund_counters
    CHECK (state <> 'PARTIALLY_REFUNDED'
      OR (refunded_cents > 0 AND refunded_cents < captured_cents AND voided_cents = 0)),
  ADD CONSTRAINT payments_refunded_counters
    CHECK (state <> 'REFUNDED'
      OR (captured_cents > 0 AND refunded_cents = captured_cents AND voided_cents = 0)),
  ADD CONSTRAINT payments_voided_counters
    CHECK (
      (state = 'VOIDED' AND voided_cents = captured_cents AND captured_cents > 0
        AND refunded_cents = 0 AND refund_reserved_cents = 0)
      OR (state <> 'VOIDED' AND voided_cents = 0)
    ),
  ADD CONSTRAINT payments_claim_pair
    CHECK ((provider_claim_kind IS NULL) = (provider_claim_id IS NULL)),
  ADD CONSTRAINT payments_claim_state
    CHECK (provider_claim_kind IS NULL
      OR state IN ('AUTHORIZED','PAID','PARTIALLY_REFUNDED','REFUNDED','VOIDED')),
  ADD CONSTRAINT payments_currency_format
    CHECK (currency = upper(currency) AND length(currency) = 3),
  ADD CONSTRAINT payments_terminal_closed_at
    CHECK (state NOT IN ('REFUNDED','VOIDED','CANCELLED','EXPIRED')
      OR closed_at IS NOT NULL),
  ALTER COLUMN amount_cents SET NOT NULL,
  ALTER COLUMN due_cents SET NOT NULL,
  ALTER COLUMN state SET NOT NULL;
-- After duplicate check and backfill:
ALTER TABLE payments
  ADD CONSTRAINT payments_order_id_unique UNIQUE (order_id),
  ADD CONSTRAINT payments_id_order_unique UNIQUE (id, order_id);
CREATE UNIQUE INDEX payments_provider_claim_unique
  ON payments (provider_claim_kind, provider_claim_id)
  WHERE provider_claim_id IS NOT NULL;
CREATE INDEX payments_state_idx ON payments (state);

-- ---------------------------------------------------------------------
-- 3. New tables
-- ---------------------------------------------------------------------

-- 3.1 Durable webhook deliveries (inbox). Rejected deliveries keep metadata
--     only (no raw body, no payload, never a stored raw signature) and can
--     never be claimed; verified deliveries keep bounded raw/payload until
--     redaction. Hints are prefixed hint_ and can never select a payment.
CREATE TABLE webhook_inbox (
  id                           BIGSERIAL PRIMARY KEY,
  provider                     TEXT NOT NULL DEFAULT 'PAYMOB',
  received_at                  timestamptz NOT NULL DEFAULT now(),
  raw_body                     BYTEA,
  payload                      JSONB,
  body_sha256                  BYTEA NOT NULL,
  body_bytes                   INTEGER NOT NULL CHECK (body_bytes BETWEEN 0 AND 1048576),
  delivery_hash                BYTEA NOT NULL,
  signature_valid              BOOLEAN NOT NULL,
  validation_error             TEXT,
  hmac_key_version             TEXT,
  outcome                      webhook_outcome,
  status                       webhook_inbox_status NOT NULL,
  hint_merchant_order_id       TEXT,
  hint_next_payment_intention  TEXT,
  hint_provider_transaction_id BIGINT,
  processing_started_at        timestamptz,
  processed_at                 timestamptz,
  leased_by                    TEXT,
  lease_expires_at             timestamptz,
  attempt_count                INTEGER NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
  next_attempt_at              timestamptz NOT NULL DEFAULT now(),
  last_error                   TEXT,
  archived_summary             JSONB,
  raw_redacted_at              timestamptz,
  raw_scrub_due_at             timestamptz,
  retention_expires_at         timestamptz NOT NULL,
  hard_retention_expires_at    timestamptz,
  created_at                   timestamptz NOT NULL DEFAULT now(),
  updated_at                   timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT webhook_inbox_provider_delivery_unique UNIQUE (provider, delivery_hash),
  CONSTRAINT webhook_inbox_hash_sizes CHECK (
    octet_length(body_sha256) = 32 AND octet_length(delivery_hash) = 32
  ),
  CONSTRAINT webhook_inbox_body_size CHECK (
    (raw_body IS NULL OR octet_length(raw_body) <= 1048576)
    AND (raw_body IS NULL OR body_bytes = octet_length(raw_body))
  ),
  CONSTRAINT webhook_inbox_raw_payload_pair CHECK (
    (raw_body IS NULL) = (payload IS NULL)
  ),
  CONSTRAINT webhook_inbox_signature_status CHECK (
    signature_valid = (status NOT IN ('REJECTED_SIGNATURE', 'REJECTED_MALFORMED'))
  ),
  CONSTRAINT webhook_inbox_rejected_no_body CHECK (
    status NOT IN ('REJECTED_SIGNATURE', 'REJECTED_MALFORMED')
    OR (raw_body IS NULL AND payload IS NULL AND archived_summary IS NULL)
  ),
  CONSTRAINT webhook_inbox_archived_summary_object CHECK (
    archived_summary IS NULL OR jsonb_typeof(archived_summary) = 'object'
  ),
  CONSTRAINT webhook_inbox_processing_requires_verified_body CHECK (
    status NOT IN ('PENDING', 'PROCESSING', 'RETRY')
    OR (signature_valid AND raw_body IS NOT NULL AND payload IS NOT NULL)
  ),
  CONSTRAINT webhook_inbox_redaction_consistency CHECK (
    raw_redacted_at IS NULL
    OR (raw_body IS NULL AND payload IS NULL AND archived_summary IS NOT NULL)
  ),
  CONSTRAINT webhook_inbox_hard_retention_after_scrub CHECK (
    hard_retention_expires_at IS NULL
    OR raw_scrub_due_at IS NULL
    OR hard_retention_expires_at >= raw_scrub_due_at
  ),
  CONSTRAINT webhook_inbox_verified_hard_retention CHECK (
    NOT signature_valid OR hard_retention_expires_at IS NOT NULL
  ),
  CONSTRAINT webhook_inbox_validation_error_present CHECK (
    (status IN ('REJECTED_SIGNATURE', 'REJECTED_MALFORMED')
      AND validation_error IS NOT NULL)
    OR (status NOT IN ('REJECTED_SIGNATURE', 'REJECTED_MALFORMED')
      AND validation_error IS NULL)
  ),
  CONSTRAINT webhook_inbox_lease_pair CHECK (
    (leased_by IS NULL) = (lease_expires_at IS NULL)
  ),
  CONSTRAINT webhook_inbox_no_lease_on_nonprocessing CHECK (
    status = 'PROCESSING' OR lease_expires_at IS NULL
  ),
  CONSTRAINT webhook_inbox_processing_lease CHECK (
    status <> 'PROCESSING'
    OR (leased_by IS NOT NULL AND lease_expires_at IS NOT NULL)
  ),
  CONSTRAINT webhook_inbox_sanitized_error CHECK (
    last_error IS NULL OR length(last_error) <= 2000
  )
);
CREATE INDEX webhook_inbox_ready_idx
  ON webhook_inbox (next_attempt_at, id) WHERE status IN ('PENDING', 'RETRY');
CREATE INDEX webhook_inbox_reclaim_idx
  ON webhook_inbox (lease_expires_at) WHERE status = 'PROCESSING';
CREATE INDEX webhook_inbox_retention_idx
  ON webhook_inbox (retention_expires_at);
CREATE INDEX webhook_inbox_scrub_due_idx
  ON webhook_inbox (raw_scrub_due_at)
  WHERE signature_valid AND raw_body IS NOT NULL;
CREATE INDEX webhook_inbox_hard_retention_idx
  ON webhook_inbox (hard_retention_expires_at)
  WHERE signature_valid AND raw_body IS NOT NULL;
CREATE INDEX webhook_inbox_hint_txn_idx
  ON webhook_inbox (hint_provider_transaction_id)
  WHERE hint_provider_transaction_id IS NOT NULL;
CREATE INDEX webhook_inbox_hint_intention_idx
  ON webhook_inbox (hint_next_payment_intention)
  WHERE hint_next_payment_intention IS NOT NULL;
CREATE INDEX webhook_inbox_received_idx ON webhook_inbox (received_at);

-- 3.2 One row per provider checkout session / intention attempt. Mandatory
--     idempotency key is scoped to authenticated owner + operation; special
--     reference is unique; provider identifiers are unique when present.
CREATE TABLE payment_attempts (
  id                          BIGSERIAL PRIMARY KEY,
  payment_id                  INTEGER NOT NULL REFERENCES payments(id) ON DELETE RESTRICT,
  initiated_by_user_id        INTEGER NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
  operation                   TEXT NOT NULL DEFAULT 'CARD_INTENTION'
                              CHECK (operation = 'CARD_INTENTION'),
  provider                    TEXT NOT NULL DEFAULT 'PAYMOB',
  method                      payment_method NOT NULL DEFAULT 'CARD'
                              CHECK (method = 'CARD'),
  idempotency_key             TEXT NOT NULL,
  request_fingerprint         TEXT NOT NULL
                              CHECK (request_fingerprint ~ '^[0-9a-f]{64}$'),
  special_reference           TEXT NOT NULL UNIQUE
                              CHECK (length(btrim(special_reference)) > 0),
  state                       payment_attempt_state NOT NULL,
  amount_cents                BIGINT NOT NULL CHECK (amount_cents > 0),
  currency                    VARCHAR(3) NOT NULL DEFAULT 'EGP'
                              CHECK (currency = upper(currency) AND length(currency) = 3),
  provider_intention_id       TEXT,
  provider_intention_order_id TEXT,
  provider_payability         provider_payability_state NOT NULL DEFAULT 'UNKNOWN',
  provider_payability_checked_at timestamptz,
  provider_client_secret_enc  TEXT,
  provider_expires_at         timestamptz,
  failure_code                TEXT,
  failure_message             TEXT,
  lease_owner                 TEXT,
  lease_expires_at            timestamptz,
  opened_at                   timestamptz,
  closed_at                   timestamptz,
  provenance                  record_provenance NOT NULL DEFAULT 'LIVE',
  legacy_snapshot             JSONB,
  created_at                  timestamptz NOT NULL DEFAULT now(),
  updated_at                  timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT payment_attempts_id_payment_unique
    UNIQUE (id, payment_id),
  CONSTRAINT payment_attempts_idempotency_unique
    UNIQUE (initiated_by_user_id, operation, idempotency_key),
  CONSTRAINT payment_attempts_key_format CHECK (
    (provenance = 'LIVE' AND idempotency_key ~ '^[A-Za-z0-9_-]{8,128}$')
    OR (provenance = 'LEGACY_BACKFILL' AND length(idempotency_key) BETWEEN 1 AND 128)
  ),
  CONSTRAINT payment_attempts_intention_nonblank CHECK (
    provider_intention_id IS NULL OR length(btrim(provider_intention_id)) > 0
  ),
  CONSTRAINT payment_attempts_intention_order_nonblank CHECK (
    provider_intention_order_id IS NULL OR length(btrim(provider_intention_order_id)) > 0
  ),
  CONSTRAINT payment_attempts_open_shape CHECK (
    state <> 'OPEN'
    OR (opened_at IS NOT NULL
        AND provider_intention_id IS NOT NULL
        AND provider_intention_order_id IS NOT NULL
        AND provider_client_secret_enc IS NOT NULL)
  ),
  CONSTRAINT payment_attempts_open_unrecoverable_shape CHECK (
    state <> 'OPEN_UNRECOVERABLE'
    OR (opened_at IS NOT NULL
        AND provider_intention_id IS NOT NULL
        AND provider_intention_order_id IS NOT NULL
        AND provider_client_secret_enc IS NULL)
  ),
  CONSTRAINT payment_attempts_state_timestamps CHECK (
    (state NOT IN ('OPEN', 'OPEN_UNRECOVERABLE') OR opened_at IS NOT NULL)
    AND (state NOT IN ('SUCCEEDED','FAILED','EXPIRED','CANCELLED')
         OR closed_at IS NOT NULL)
  ),
  CONSTRAINT payment_attempts_secret_only_open CHECK (
    provider_client_secret_enc IS NULL OR state = 'OPEN'
  ),
  -- Revision 1.2 Finding 7: provider existence NEVER implies payability.
  -- YES/NO on OPEN_UNRECOVERABLE and YES on OPEN require an explicit check
  -- timestamp; staleness further downgrades effective payability to UNKNOWN
  -- in the API response. Local timer expiry NEVER sets provider_payability='NO'.
  CONSTRAINT payment_attempts_payability_consistency CHECK (
    (state NOT IN ('CREATED', 'INITIATING', 'UNKNOWN')
      OR provider_payability = 'UNKNOWN')
    AND (state <> 'AUTHORIZED' OR provider_payability = 'NO')
    AND (state <> 'OPEN_UNRECOVERABLE'
      OR provider_payability = 'UNKNOWN'
      OR provider_payability_checked_at IS NOT NULL)
    AND (state <> 'OPEN'
      OR provider_payability <> 'YES'
      OR provider_payability_checked_at IS NOT NULL)
  ),
  CONSTRAINT payment_attempts_lease_pair CHECK (
    (lease_owner IS NULL) = (lease_expires_at IS NULL)
  ),
  CONSTRAINT payment_attempts_lease_only_initiating CHECK (
    lease_owner IS NULL OR state = 'INITIATING'
  ),
  CONSTRAINT payment_attempts_legacy_provenance CHECK (
    (provenance = 'LIVE' AND legacy_snapshot IS NULL)
    OR (provenance = 'LEGACY_BACKFILL'
        AND legacy_snapshot IS NOT NULL
        AND jsonb_typeof(legacy_snapshot) = 'object'
        AND provider_client_secret_enc IS NULL
        AND state NOT IN ('OPEN', 'OPEN_UNRECOVERABLE'))
  )
);
CREATE UNIQUE INDEX payment_attempts_intention_unique
  ON payment_attempts (provider, provider_intention_id)
  WHERE provider_intention_id IS NOT NULL;
CREATE UNIQUE INDEX payment_attempts_intention_order_unique
  ON payment_attempts (provider, provider_intention_order_id)
  WHERE provider_intention_order_id IS NOT NULL;
CREATE UNIQUE INDEX payment_attempts_one_active_per_payment
  ON payment_attempts (payment_id)
  WHERE state IN ('CREATED', 'INITIATING', 'OPEN', 'OPEN_UNRECOVERABLE', 'UNKNOWN', 'AUTHORIZED');
CREATE INDEX payment_attempts_lease_idx
  ON payment_attempts (lease_expires_at) WHERE state = 'INITIATING';
CREATE INDEX payment_attempts_unclaimed_idx
  ON payment_attempts (created_at) WHERE state = 'CREATED';
CREATE INDEX payment_attempts_state_idx ON payment_attempts (state, updated_at);
CREATE INDEX payment_attempts_payment_idx ON payment_attempts (payment_id, id);
CREATE INDEX payment_attempts_user_idx
  ON payment_attempts (initiated_by_user_id, created_at);

-- 3.3 Provider-reported transactions (faithful allowlisted mirror, not
--     authoritative business state). Unrestricted raw payloads are FORBIDDEN
--     here: verified_evidence stores an explicit Zod-validated allowlist only
--     (no billing/shipping PII, tokens, full PAN, redirect URL query tokens,
--     or HMAC signatures). capture_evidence_snapshot freezes capture-time
--     HMAC flags so later parent is_refunded/is_voided updates succeed safely.
--     Cumulative fields merge monotonically. No refund/void FK lives here:
--     refunds/voids link source and child transactions, avoiding a FK cycle.
--     Revision 1.2:
--       - Finding 1: capture_evidence_snapshot CHECK validates key existence,
--         strict jsonb_typeof, exact JSON values (no ::boolean text casts),
--         signed identity/amount/currency/integration/timestamp parity, and
--         wraps inner predicates in COALESCE(..., FALSE) so NULL never passes.
--       - Finding 4: pending/success/error_occured are nullable; LIVE rows
--         require all three NOT NULL, while LEGACY_BACKFILL rows forbid
--         fabricating any unrecorded HMAC callback flags (strictly NULL).
--       - Finding 6: v1 Immediate Capture Only is reinforced by requiring
--         kind = 'PAYMENT' for any capture_evidence / applied_as_capture.
CREATE TABLE provider_transactions (
  id                             BIGSERIAL PRIMARY KEY,
  provider                       TEXT NOT NULL DEFAULT 'PAYMOB',
  provider_transaction_id        BIGINT NOT NULL CHECK (provider_transaction_id > 0),
  kind                           provider_txn_kind NOT NULL DEFAULT 'UNKNOWN',
  parent_provider_transaction_id BIGINT,
  payment_id                     INTEGER REFERENCES payments(id) ON DELETE RESTRICT,
  attempt_id                     BIGINT,
  amount_cents                   BIGINT NOT NULL CHECK (amount_cents >= 0),
  currency                       VARCHAR(3) NOT NULL
                                 CHECK (currency = upper(currency) AND length(currency) = 3),
  provider_created_at            timestamptz,
  provider_created_at_raw        TEXT,
  pending                        BOOLEAN,
  success                        BOOLEAN,
  error_occured                  BOOLEAN,
  is_auth                        BOOLEAN,
  is_capture                     BOOLEAN,
  is_standalone_payment          BOOLEAN,
  is_voided                      BOOLEAN,
  is_refunded                    BOOLEAN,
  is_3d_secure                   BOOLEAN,
  has_parent_transaction         BOOLEAN,
  integration_id                 BIGINT,
  is_live                        BOOLEAN,
  refunded_amount_cents          BIGINT NOT NULL DEFAULT 0 CHECK (refunded_amount_cents >= 0),
  captured_amount_cents          BIGINT NOT NULL DEFAULT 0 CHECK (captured_amount_cents >= 0),
  applied_as_capture             BOOLEAN NOT NULL DEFAULT FALSE,
  capture_evidence               capture_evidence_kind,
  capture_evidence_snapshot      JSONB,
  local_refunded_cents           BIGINT NOT NULL DEFAULT 0 CHECK (local_refunded_cents >= 0),
  local_refund_reserved_cents    BIGINT NOT NULL DEFAULT 0 CHECK (local_refund_reserved_cents >= 0),
  provenance                     record_provenance NOT NULL DEFAULT 'LIVE',
  legacy_snapshot                JSONB,
  verified_evidence              JSONB NOT NULL
                                 CHECK (jsonb_typeof(verified_evidence) = 'object'),
  evidence_hash                  BYTEA CHECK (evidence_hash IS NULL OR octet_length(evidence_hash) = 32),
  first_inbox_id                 BIGINT REFERENCES webhook_inbox(id) ON DELETE RESTRICT,
  last_inbox_id                  BIGINT REFERENCES webhook_inbox(id) ON DELETE RESTRICT,
  first_seen_at                  timestamptz NOT NULL DEFAULT now(),
  updated_at                     timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT provider_transactions_identity_unique
    UNIQUE (provider, provider_transaction_id),
  CONSTRAINT provider_transactions_id_payment_unique
    UNIQUE (id, payment_id),
  CONSTRAINT provider_transactions_attempt_requires_payment
    CHECK (attempt_id IS NULL OR payment_id IS NOT NULL),
  CONSTRAINT provider_transactions_attempt_payment_fk
    FOREIGN KEY (attempt_id, payment_id)
    REFERENCES payment_attempts (id, payment_id)
    ON DELETE RESTRICT,
  -- Revision 1.2 Finding 4: separate live provider callback facts from local
  -- legacy historical records; never fabricate unknown callback flags.
  CONSTRAINT provider_transactions_flags_by_provenance CHECK (
    (provenance = 'LIVE'
      AND pending IS NOT NULL
      AND success IS NOT NULL
      AND error_occured IS NOT NULL)
    OR (provenance = 'LEGACY_BACKFILL'
      AND pending IS NULL
      AND success IS NULL
      AND error_occured IS NULL
      AND is_auth IS NULL
      AND is_capture IS NULL
      AND is_standalone_payment IS NULL
      AND is_voided IS NULL
      AND is_refunded IS NULL
      AND is_3d_secure IS NULL
      AND has_parent_transaction IS NULL
      AND integration_id IS NULL
      AND is_live IS NULL
      AND provider_created_at_raw IS NULL
      AND parent_provider_transaction_id IS NULL)
  ),
  CONSTRAINT provider_transactions_local_refund_capacity CHECK (
    local_refunded_cents + local_refund_reserved_cents <= amount_cents
  ),
  CONSTRAINT provider_transactions_local_refunds_only_duplicate CHECK (
    (local_refunded_cents = 0 AND local_refund_reserved_cents = 0)
    OR (kind = 'PAYMENT'
        AND provenance = 'LIVE'
        AND capture_evidence = 'IMMEDIATE_CAPTURE_V1'
        AND applied_as_capture IS FALSE
        AND success IS TRUE
        AND pending IS FALSE
        AND error_occured IS FALSE)
  ),
  CONSTRAINT provider_transactions_capture_snapshot_pair CHECK (
    (capture_evidence IS NULL) = (capture_evidence_snapshot IS NULL)
    AND (capture_evidence_snapshot IS NULL
         OR jsonb_typeof(capture_evidence_snapshot) = 'object')
  ),
  -- Revision 1.2 Findings 1, 4, 6:
  -- Every required field in capture_evidence_snapshot is checked for key
  -- presence (?), exact JSON type (jsonb_typeof — never ::boolean text casts),
  -- exact value, and parity with table columns. Each non-null branch is wrapped
  -- in COALESCE(..., FALSE) so a SQL NULL subexpression can NEVER silently pass
  -- the CHECK constraint. Live columns is_voided/is_refunded are intentionally
  -- excluded so subsequent parent refund/void updates succeed without weakening
  -- the frozen capture-time snapshot.
  CONSTRAINT provider_transactions_capture_evidence_rules CHECK (
    capture_evidence IS NULL
    OR COALESCE(
      kind = 'PAYMENT'
      AND (
        (capture_evidence = 'IMMEDIATE_CAPTURE_V1'
          AND provenance = 'LIVE'
          AND attempt_id IS NOT NULL
          AND amount_cents > 0
          AND integration_id IS NOT NULL AND integration_id > 0
          AND provider_created_at_raw IS NOT NULL
          AND length(btrim(provider_created_at_raw)) > 0
          AND evidence_hash IS NOT NULL AND octet_length(evidence_hash) = 32
          AND parent_provider_transaction_id IS NULL
          AND success IS TRUE
          AND pending IS FALSE
          AND error_occured IS FALSE
          AND is_standalone_payment IS TRUE
          AND has_parent_transaction IS FALSE
          AND is_auth IS FALSE
          AND is_capture IS FALSE
          AND capture_evidence_snapshot IS NOT NULL
          AND jsonb_typeof(capture_evidence_snapshot) = 'object'
          -- Schema & provenance metadata
          AND (capture_evidence_snapshot ? 'schemaVersion')
          AND jsonb_typeof(capture_evidence_snapshot->'schemaVersion') = 'number'
          AND (capture_evidence_snapshot->>'schemaVersion') = '1'
          AND (capture_evidence_snapshot ? 'evidenceKind')
          AND jsonb_typeof(capture_evidence_snapshot->'evidenceKind') = 'string'
          AND (capture_evidence_snapshot->>'evidenceKind') = 'IMMEDIATE_CAPTURE_V1'
          AND (capture_evidence_snapshot ? 'evidenceSource')
          AND jsonb_typeof(capture_evidence_snapshot->'evidenceSource') = 'string'
          AND (
            (
              (capture_evidence_snapshot->>'evidenceSource') = 'WEBHOOK_HMAC'
              AND first_inbox_id IS NOT NULL
              AND (capture_evidence_snapshot ? 'deliveryHashSha256Hex')
              AND jsonb_typeof(capture_evidence_snapshot->'deliveryHashSha256Hex') = 'string'
              AND (capture_evidence_snapshot->>'deliveryHashSha256Hex') ~ '^[0-9a-f]{64}$'
            )
            OR (
              (capture_evidence_snapshot->>'evidenceSource') = 'INQUIRY_API'
              AND (capture_evidence_snapshot ? 'deliveryHashSha256Hex')
              AND jsonb_typeof(capture_evidence_snapshot->'deliveryHashSha256Hex') = 'null'
            )
          )
          -- Signed identity & financial parity
          AND (capture_evidence_snapshot ? 'providerTransactionId')
          AND jsonb_typeof(capture_evidence_snapshot->'providerTransactionId') = 'number'
          AND (capture_evidence_snapshot->>'providerTransactionId') ~ '^[1-9][0-9]*$'
          AND (capture_evidence_snapshot->'providerTransactionId') = to_jsonb(provider_transaction_id)
          AND (capture_evidence_snapshot ? 'providerOrderId')
          AND jsonb_typeof(capture_evidence_snapshot->'providerOrderId') = 'string'
          AND length(btrim(capture_evidence_snapshot->>'providerOrderId')) > 0
          AND (capture_evidence_snapshot ? 'amountCents')
          AND jsonb_typeof(capture_evidence_snapshot->'amountCents') = 'number'
          AND (capture_evidence_snapshot->>'amountCents') ~ '^[1-9][0-9]*$'
          AND (capture_evidence_snapshot->'amountCents') = to_jsonb(amount_cents)
          AND (capture_evidence_snapshot ? 'currency')
          AND jsonb_typeof(capture_evidence_snapshot->'currency') = 'string'
          AND (capture_evidence_snapshot->>'currency') = currency
          AND (capture_evidence_snapshot ? 'integrationId')
          AND jsonb_typeof(capture_evidence_snapshot->'integrationId') = 'number'
          AND (capture_evidence_snapshot->>'integrationId') ~ '^[1-9][0-9]*$'
          AND (capture_evidence_snapshot->'integrationId') = to_jsonb(integration_id)
          AND (capture_evidence_snapshot ? 'providerCreatedAtRaw')
          AND jsonb_typeof(capture_evidence_snapshot->'providerCreatedAtRaw') = 'string'
          AND (capture_evidence_snapshot->>'providerCreatedAtRaw') = provider_created_at_raw
          -- All 9 mandatory capture-time signed booleans (strict JSON boolean)
          AND (capture_evidence_snapshot ? 'success')
          AND jsonb_typeof(capture_evidence_snapshot->'success') = 'boolean'
          AND (capture_evidence_snapshot->'success') = 'true'::jsonb
          AND (capture_evidence_snapshot ? 'pending')
          AND jsonb_typeof(capture_evidence_snapshot->'pending') = 'boolean'
          AND (capture_evidence_snapshot->'pending') = 'false'::jsonb
          AND (capture_evidence_snapshot ? 'errorOccured')
          AND jsonb_typeof(capture_evidence_snapshot->'errorOccured') = 'boolean'
          AND (capture_evidence_snapshot->'errorOccured') = 'false'::jsonb
          AND (capture_evidence_snapshot ? 'isStandalonePayment')
          AND jsonb_typeof(capture_evidence_snapshot->'isStandalonePayment') = 'boolean'
          AND (capture_evidence_snapshot->'isStandalonePayment') = 'true'::jsonb
          AND (capture_evidence_snapshot ? 'hasParentTransaction')
          AND jsonb_typeof(capture_evidence_snapshot->'hasParentTransaction') = 'boolean'
          AND (capture_evidence_snapshot->'hasParentTransaction') = 'false'::jsonb
          AND (capture_evidence_snapshot ? 'isAuth')
          AND jsonb_typeof(capture_evidence_snapshot->'isAuth') = 'boolean'
          AND (capture_evidence_snapshot->'isAuth') = 'false'::jsonb
          AND (capture_evidence_snapshot ? 'isCapture')
          AND jsonb_typeof(capture_evidence_snapshot->'isCapture') = 'boolean'
          AND (capture_evidence_snapshot->'isCapture') = 'false'::jsonb
          AND (capture_evidence_snapshot ? 'isVoided')
          AND jsonb_typeof(capture_evidence_snapshot->'isVoided') = 'boolean'
          AND (capture_evidence_snapshot->'isVoided') = 'false'::jsonb
          AND (capture_evidence_snapshot ? 'isRefunded')
          AND jsonb_typeof(capture_evidence_snapshot->'isRefunded') = 'boolean'
          AND (capture_evidence_snapshot->'isRefunded') = 'false'::jsonb)
        OR (capture_evidence = 'LEGACY_PAID_BACKFILL'
          AND provenance = 'LEGACY_BACKFILL'
          AND applied_as_capture IS TRUE
          AND attempt_id IS NOT NULL
          AND first_inbox_id IS NULL
          AND last_inbox_id IS NULL
          AND evidence_hash IS NULL
          -- Local historical snapshot only; MUST NOT claim callback verification
          -- or fabricate unrecorded provider flags.
          AND capture_evidence_snapshot IS NOT NULL
          AND jsonb_typeof(capture_evidence_snapshot) = 'object'
          AND (capture_evidence_snapshot ? 'schemaVersion')
          AND jsonb_typeof(capture_evidence_snapshot->'schemaVersion') = 'number'
          AND (capture_evidence_snapshot->>'schemaVersion') = '1'
          AND (capture_evidence_snapshot ? 'evidenceKind')
          AND (capture_evidence_snapshot->>'evidenceKind') = 'LEGACY_PAID_BACKFILL'
          AND (capture_evidence_snapshot ? 'evidenceSource')
          AND (capture_evidence_snapshot->>'evidenceSource') = 'LOCAL_LEGACY_DB'
          AND (capture_evidence_snapshot ? 'providerCallbackVerified')
          AND jsonb_typeof(capture_evidence_snapshot->'providerCallbackVerified') = 'boolean'
          AND (capture_evidence_snapshot->'providerCallbackVerified') = 'false'::jsonb
          AND (capture_evidence_snapshot ? 'legacyPaymentId')
          AND jsonb_typeof(capture_evidence_snapshot->'legacyPaymentId') = 'number'
          AND (capture_evidence_snapshot ? 'legacyStatus')
          AND (capture_evidence_snapshot->>'legacyStatus') = 'PAID'
          AND (capture_evidence_snapshot ? 'amountCents')
          AND jsonb_typeof(capture_evidence_snapshot->'amountCents') = 'number'
          AND (capture_evidence_snapshot->>'amountCents') ~ '^[1-9][0-9]*$'
          AND (capture_evidence_snapshot->'amountCents') = to_jsonb(amount_cents)
          AND (capture_evidence_snapshot ? 'currency')
          AND jsonb_typeof(capture_evidence_snapshot->'currency') = 'string'
          AND (capture_evidence_snapshot->>'currency') = currency
          AND (capture_evidence_snapshot ? 'providerTransactionId')
          AND jsonb_typeof(capture_evidence_snapshot->'providerTransactionId') = 'number'
          AND (capture_evidence_snapshot->>'providerTransactionId') ~ '^[1-9][0-9]*$'
          AND (capture_evidence_snapshot->'providerTransactionId') = to_jsonb(provider_transaction_id)
          AND (capture_evidence_snapshot ? 'legacyCreatedAt')
          AND jsonb_typeof(capture_evidence_snapshot->'legacyCreatedAt') = 'string'
          AND NOT (capture_evidence_snapshot ? 'success')
          AND NOT (capture_evidence_snapshot ? 'pending')
          AND NOT (capture_evidence_snapshot ? 'errorOccured')
          AND NOT (capture_evidence_snapshot ? 'isStandalonePayment')
          AND NOT (capture_evidence_snapshot ? 'hasParentTransaction')
          AND NOT (capture_evidence_snapshot ? 'isAuth')
          AND NOT (capture_evidence_snapshot ? 'isCapture')
          AND NOT (capture_evidence_snapshot ? 'isVoided')
          AND NOT (capture_evidence_snapshot ? 'isRefunded'))
      ),
      FALSE
    )
  ),
  CONSTRAINT provider_transactions_applied_capture_rules CHECK (
    NOT applied_as_capture
    OR (payment_id IS NOT NULL AND attempt_id IS NOT NULL
        AND kind = 'PAYMENT' AND capture_evidence IS NOT NULL)
  ),
  CONSTRAINT provider_transactions_provenance CHECK (
    (provenance = 'LIVE' AND legacy_snapshot IS NULL)
    OR (provenance = 'LEGACY_BACKFILL'
        AND legacy_snapshot IS NOT NULL
        AND jsonb_typeof(legacy_snapshot) = 'object'
        AND first_inbox_id IS NULL
        AND last_inbox_id IS NULL
        AND evidence_hash IS NULL
        AND COALESCE(verified_evidence @> '{"legacyBackfill": true, "providerCallbackVerified": false, "providerFlagsObserved": false}'::jsonb, FALSE))
  )
);
-- Note on parent_provider_transaction_id: intentionally NOT a hard FK because
-- child callbacks (refund/void/capture) can arrive out of order before their
-- parent row exists. Unresolved parent links past grace are surfaced by drift
-- detection query ORPHAN_PROVIDER_PARENT.

-- Protect immutable capture-time evidence once capture_evidence is recorded
-- (both applied captures and unapplied DUPLICATE_CAPTURE rows), while still
-- allowing monotonic post-capture parent updates (is_refunded false->true,
-- is_voided false->true, refunded_amount_cents/captured_amount_cents
-- non-decreasing, verified_evidence bounded merge, last_inbox_id, updated_at).
CREATE FUNCTION provider_transactions_protect_capture_evidence()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF OLD.applied_as_capture IS TRUE AND NEW.applied_as_capture IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'applied_as_capture cannot be reverted once TRUE';
  END IF;
  IF OLD.capture_evidence IS NOT NULL OR OLD.applied_as_capture IS TRUE THEN
    IF NEW.provider IS DISTINCT FROM OLD.provider
       OR NEW.provider_transaction_id IS DISTINCT FROM OLD.provider_transaction_id
       OR NEW.kind IS DISTINCT FROM OLD.kind
       OR NEW.parent_provider_transaction_id IS DISTINCT FROM OLD.parent_provider_transaction_id
       OR NEW.capture_evidence IS DISTINCT FROM OLD.capture_evidence
       OR NEW.capture_evidence_snapshot IS DISTINCT FROM OLD.capture_evidence_snapshot
       OR NEW.provenance IS DISTINCT FROM OLD.provenance
       OR NEW.legacy_snapshot IS DISTINCT FROM OLD.legacy_snapshot
       OR NEW.evidence_hash IS DISTINCT FROM OLD.evidence_hash
       OR NEW.first_inbox_id IS DISTINCT FROM OLD.first_inbox_id
       OR NEW.payment_id IS DISTINCT FROM OLD.payment_id
       OR NEW.attempt_id IS DISTINCT FROM OLD.attempt_id
       OR NEW.amount_cents IS DISTINCT FROM OLD.amount_cents
       OR NEW.currency IS DISTINCT FROM OLD.currency
       OR NEW.integration_id IS DISTINCT FROM OLD.integration_id
       OR NEW.provider_created_at_raw IS DISTINCT FROM OLD.provider_created_at_raw
       OR NEW.success IS DISTINCT FROM OLD.success
       OR NEW.pending IS DISTINCT FROM OLD.pending
       OR NEW.error_occured IS DISTINCT FROM OLD.error_occured
       OR NEW.is_standalone_payment IS DISTINCT FROM OLD.is_standalone_payment
       OR NEW.has_parent_transaction IS DISTINCT FROM OLD.has_parent_transaction
       OR NEW.is_auth IS DISTINCT FROM OLD.is_auth
       OR NEW.is_capture IS DISTINCT FROM OLD.is_capture THEN
      RAISE EXCEPTION 'immutable capture evidence on provider_transactions cannot be modified';
    END IF;
    -- Enforce monotonic non-regression on mutable post-capture mirror flags.
    IF OLD.is_voided IS TRUE AND NEW.is_voided IS DISTINCT FROM TRUE THEN
      RAISE EXCEPTION 'is_voided cannot regress from TRUE on captured provider_transactions';
    END IF;
    IF OLD.is_refunded IS TRUE AND NEW.is_refunded IS DISTINCT FROM TRUE THEN
      RAISE EXCEPTION 'is_refunded cannot regress from TRUE on captured provider_transactions';
    END IF;
    IF NEW.refunded_amount_cents < OLD.refunded_amount_cents THEN
      RAISE EXCEPTION 'refunded_amount_cents cannot decrease on captured provider_transactions';
    END IF;
    IF NEW.captured_amount_cents < OLD.captured_amount_cents THEN
      RAISE EXCEPTION 'captured_amount_cents cannot decrease on captured provider_transactions';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER provider_transactions_immutable_capture
  BEFORE UPDATE ON provider_transactions
  FOR EACH ROW EXECUTE FUNCTION provider_transactions_protect_capture_evidence();
CREATE UNIQUE INDEX provider_transactions_one_capture_per_payment
  ON provider_transactions (payment_id) WHERE applied_as_capture;
CREATE INDEX provider_transactions_payment_idx
  ON provider_transactions (payment_id, kind, first_seen_at);
CREATE INDEX provider_transactions_attempt_idx
  ON provider_transactions (attempt_id);
CREATE INDEX provider_transactions_parent_idx
  ON provider_transactions (provider, parent_provider_transaction_id)
  WHERE parent_provider_transaction_id IS NOT NULL;
CREATE INDEX provider_transactions_inbox_idx
  ON provider_transactions (first_inbox_id) WHERE first_inbox_id IS NOT NULL;

-- 3.4 Refunds (REFUND only; never VOID). Every refund links to exactly one
--     source capture kind; completion requires explicit verified evidence and
--     never follows HTTP 2xx alone. Collected COD uses MANUAL_CASH only.
--     Actor model (Rev 1.1): created_by_type distinguishes human USER requests
--     from SYSTEM-generated obligations (late capture, duplicate capture,
--     cancelled paid order, unresolved stock shortfall). Never fabricate a
--     dummy user ID; SYSTEM rows have requested_by_user_id IS NULL, require
--     an immutable source_event_id (FK added after payment_events), and ALWAYS
--     require human admin approval (approved_by_user_id + approved_at) before
--     leaving AWAITING_APPROVAL.
CREATE TABLE refunds (
  id                             BIGSERIAL PRIMARY KEY,
  payment_id                     INTEGER NOT NULL,
  order_id                       INTEGER NOT NULL,
  channel                        refund_channel NOT NULL,
  source_kind                    refund_source_kind NOT NULL,
  source_provider_transaction_pk BIGINT,
  source_captured_cents          BIGINT NOT NULL CHECK (source_captured_cents > 0),
  amount_cents                   BIGINT NOT NULL CHECK (amount_cents > 0),
  currency                       VARCHAR(3) NOT NULL DEFAULT 'EGP'
                                 CHECK (currency = upper(currency) AND length(currency) = 3),
  state                          refund_state NOT NULL,
  origin                         TEXT NOT NULL
                                 CHECK (origin IN (
                                   'ADMIN', 'CANCELLATION', 'RECONCILIATION',
                                   'SYSTEM_OBLIGATION', 'EXTERNAL_PROVIDER'
                                 )),
  reason                         TEXT NOT NULL CHECK (length(btrim(reason)) > 0),
  created_by_type                actor_type NOT NULL,
  actor_key                      TEXT NOT NULL
                                 CHECK (actor_key ~ '^(user:[0-9]+|system:[A-Za-z0-9:_-]+)$'),
  operation                      TEXT NOT NULL DEFAULT 'REFUND_CREATE'
                                 CHECK (operation = 'REFUND_CREATE'),
  idempotency_key                TEXT NOT NULL,
  request_fingerprint            TEXT NOT NULL
                                 CHECK (request_fingerprint ~ '^[0-9a-f]{64}$'),
  requested_by_user_id           INTEGER REFERENCES users(id) ON DELETE RESTRICT,
  source_event_id                BIGINT, -- FK refunds_source_event_fk added after payment_events
  approved_by_user_id            INTEGER REFERENCES users(id) ON DELETE RESTRICT,
  approved_at                    timestamptz,
  completed_by_user_id           INTEGER REFERENCES users(id) ON DELETE RESTRICT,
  provider_refund_transaction_id BIGINT,
  provider_refund_transaction_pk BIGINT,
  provider_error_code            TEXT,
  refund_evidence_kind           refund_completion_evidence,
  completion_reference           TEXT,
  lease_owner                    TEXT,
  lease_expires_at               timestamptz,
  attempt_count                  INTEGER NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
  submitted_at                   timestamptz,
  completed_at                   timestamptz,
  created_at                     timestamptz NOT NULL DEFAULT now(),
  updated_at                     timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT refunds_id_order_unique
    UNIQUE (id, order_id),
  CONSTRAINT refunds_payment_order_fk
    FOREIGN KEY (payment_id, order_id)
    REFERENCES payments (id, order_id)
    ON DELETE RESTRICT,
  CONSTRAINT refunds_source_txn_payment_fk
    FOREIGN KEY (source_provider_transaction_pk, payment_id)
    REFERENCES provider_transactions (id, payment_id)
    ON DELETE RESTRICT,
  CONSTRAINT refunds_child_txn_payment_fk
    FOREIGN KEY (provider_refund_transaction_pk, payment_id)
    REFERENCES provider_transactions (id, payment_id)
    ON DELETE RESTRICT,
  CONSTRAINT refunds_actor_provenance CHECK (
    (created_by_type = 'USER'
      AND requested_by_user_id IS NOT NULL
      AND actor_key = 'user:' || requested_by_user_id::text
      AND source_event_id IS NULL
      AND origin = 'ADMIN')
    OR (created_by_type = 'SYSTEM'
      AND requested_by_user_id IS NULL
      AND actor_key LIKE 'system:%'
      AND source_event_id IS NOT NULL
      AND origin IN ('CANCELLATION', 'RECONCILIATION', 'SYSTEM_OBLIGATION', 'EXTERNAL_PROVIDER'))
  ),
  CONSTRAINT refunds_approval_pair CHECK (
    (approved_by_user_id IS NULL) = (approved_at IS NULL)
  ),
  CONSTRAINT refunds_system_requires_approval CHECK (
    created_by_type <> 'SYSTEM'
    OR state IN ('AWAITING_APPROVAL', 'CANCELLED')
    OR (approved_by_user_id IS NOT NULL AND approved_at IS NOT NULL)
  ),
  CONSTRAINT refunds_source_channel CHECK (
    (channel = 'PAYMOB'
      AND source_kind IN ('APPLIED_CAPTURE', 'DUPLICATE_CAPTURE')
      AND source_provider_transaction_pk IS NOT NULL)
    OR (channel = 'MANUAL_CASH'
      AND source_kind = 'COD_COLLECTION'
      AND source_provider_transaction_pk IS NULL)
  ),
  CONSTRAINT refunds_amount_within_source
    CHECK (amount_cents <= source_captured_cents),
  CONSTRAINT refunds_state_channel CHECK (
    (channel = 'PAYMOB' AND state IN (
      'AWAITING_APPROVAL', 'REQUESTED', 'SUBMITTING', 'UNKNOWN',
      'ACCEPTED', 'SUCCEEDED', 'FAILED', 'CANCELLED'))
    OR (channel = 'MANUAL_CASH' AND state IN (
      'AWAITING_APPROVAL', 'REQUESTED', 'APPROVED', 'COMPLETED', 'CANCELLED'))
  ),
  CONSTRAINT refunds_key_format CHECK (
    idempotency_key ~ '^[A-Za-z0-9_-]{8,128}$'
    OR created_by_type = 'SYSTEM'
  ),
  CONSTRAINT refunds_idempotency_unique
    UNIQUE (actor_key, operation, idempotency_key),
  CONSTRAINT refunds_terminal_completed_at CHECK (
    state NOT IN ('SUCCEEDED', 'COMPLETED', 'FAILED', 'CANCELLED')
    OR completed_at IS NOT NULL
  ),
  CONSTRAINT refunds_completion_evidence CHECK (
    state NOT IN ('SUCCEEDED', 'COMPLETED')
    OR (
      completed_at IS NOT NULL
      AND completion_reference IS NOT NULL
      AND length(btrim(completion_reference)) > 0
      AND (
        (channel = 'PAYMOB' AND state = 'SUCCEEDED'
          AND refund_evidence_kind = 'PAYMOB_VERIFIED_COMPLETION'
          AND provider_refund_transaction_id IS NOT NULL
          AND provider_refund_transaction_pk IS NOT NULL)
        OR (channel = 'MANUAL_CASH' AND state = 'COMPLETED'
          AND refund_evidence_kind = 'CASH_HANDOVER_CONFIRMED'
          AND approved_by_user_id IS NOT NULL
          AND approved_at IS NOT NULL
          AND completed_by_user_id IS NOT NULL)
      )
    )
  ),
  CONSTRAINT refunds_evidence_only_when_complete CHECK (
    (refund_evidence_kind IS NULL AND state NOT IN ('SUCCEEDED', 'COMPLETED'))
    OR (refund_evidence_kind IS NOT NULL AND state IN ('SUCCEEDED', 'COMPLETED'))
  ),
  CONSTRAINT refunds_manual_cash_approval CHECK (
    channel <> 'MANUAL_CASH'
    OR state NOT IN ('APPROVED', 'COMPLETED')
    OR (approved_by_user_id IS NOT NULL AND approved_at IS NOT NULL)
  ),
  CONSTRAINT refunds_provider_fields CHECK (
    (provider_refund_transaction_id IS NULL OR channel = 'PAYMOB')
    AND (provider_refund_transaction_pk IS NULL OR channel = 'PAYMOB')
    AND (provider_refund_transaction_pk IS NULL OR provider_refund_transaction_id IS NOT NULL)
    AND (provider_error_code IS NULL OR channel = 'PAYMOB')
    AND (provider_refund_transaction_id IS NULL
         OR provider_refund_transaction_id > 0)
  ),
  CONSTRAINT refunds_lease_pair CHECK (
    (lease_owner IS NULL) = (lease_expires_at IS NULL)
  ),
  CONSTRAINT refunds_lease_only_submitting CHECK (
    lease_owner IS NULL OR (channel = 'PAYMOB' AND state = 'SUBMITTING')
  )
);
-- Note on provider_refund_transaction_id vs provider_refund_transaction_pk:
-- provider_refund_transaction_id may be persisted immediately from Paymob's
-- HTTP ACCEPTED response before the child webhook/inquiry row arrives; once
-- verified in provider_transactions, provider_refund_transaction_pk links to
-- it (owned by the same payment_id) and is REQUIRED for SUCCEEDED.
-- Subject to sandbox verification E18 confirming distinct child txn IDs.
CREATE UNIQUE INDEX refunds_provider_refund_txn_unique
  ON refunds (provider_refund_transaction_id)
  WHERE provider_refund_transaction_id IS NOT NULL;
CREATE UNIQUE INDEX refunds_provider_refund_txn_pk_unique
  ON refunds (provider_refund_transaction_pk)
  WHERE provider_refund_transaction_pk IS NOT NULL;
CREATE UNIQUE INDEX refunds_one_inflight_provider_per_payment
  ON refunds (payment_id)
  WHERE channel = 'PAYMOB' AND state IN ('SUBMITTING', 'UNKNOWN', 'ACCEPTED');
CREATE INDEX refunds_payment_idx ON refunds (payment_id, id);
CREATE INDEX refunds_state_idx ON refunds (state, updated_at);
CREATE INDEX refunds_lease_idx
  ON refunds (lease_expires_at)
  WHERE channel = 'PAYMOB' AND state = 'SUBMITTING';
CREATE INDEX refunds_order_idx ON refunds (order_id);
CREATE INDEX refunds_source_txn_idx
  ON refunds (source_provider_transaction_pk)
  WHERE source_provider_transaction_pk IS NOT NULL;
CREATE INDEX refunds_source_event_idx
  ON refunds (source_event_id)
  WHERE source_event_id IS NOT NULL;

CREATE UNIQUE INDEX refunds_source_event_unique
  ON refunds (source_event_id)
  WHERE source_event_id IS NOT NULL;

-- Cross-table trigger (Revision 1.2 Findings 2A, 3, 4):
--   - Declarative composite FKs guarantee (payment_id, order_id) and source/
--     child transaction payment ownership; deferred composite FK
--     refunds_source_event_payment_order_fk enforces source_event ownership.
--   - This trigger enforces non-key invariants that declarative FKs cannot:
--     1) immutability of identity/source/amount/currency/actor/source_event_id;
--     2) payment currency & method parity;
--     3) source_captured_cents matches actual source amount & currency;
--     4) APPLIED_CAPTURE/DUPLICATE_CAPTURE require LIVE IMMEDIATE_CAPTURE_V1
--        source (LEGACY_PAID_BACKFILL blocked until verified);
--     5) child txn kind/amount/currency/success/parent match;
--     6) no incompatible void overlap on APPLIED_CAPTURE insert.
--   - Uses plain non-locking SELECTs because services lock in canonical order
--     (orders -> payments -> provider_transactions -> refunds -> voids).
--   - Cumulative refund capacity across rows is enforced transactionally under
--     the payment/source lock (backed by counter CHECKs & drift query 4.7).
CREATE FUNCTION refunds_validate_provider_txns()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  pay payments%ROWTYPE;
  src provider_transactions%ROWTYPE;
  chd provider_transactions%ROWTYPE;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    IF NEW.payment_id IS DISTINCT FROM OLD.payment_id
       OR NEW.order_id IS DISTINCT FROM OLD.order_id
       OR NEW.channel IS DISTINCT FROM OLD.channel
       OR NEW.source_kind IS DISTINCT FROM OLD.source_kind
       OR NEW.source_provider_transaction_pk IS DISTINCT FROM OLD.source_provider_transaction_pk
       OR NEW.source_captured_cents IS DISTINCT FROM OLD.source_captured_cents
       OR NEW.amount_cents IS DISTINCT FROM OLD.amount_cents
       OR NEW.currency IS DISTINCT FROM OLD.currency
       OR NEW.created_by_type IS DISTINCT FROM OLD.created_by_type
       OR NEW.requested_by_user_id IS DISTINCT FROM OLD.requested_by_user_id
       OR NEW.source_event_id IS DISTINCT FROM OLD.source_event_id
       OR NEW.origin IS DISTINCT FROM OLD.origin
       OR NEW.actor_key IS DISTINCT FROM OLD.actor_key
       OR NEW.operation IS DISTINCT FROM OLD.operation
       OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
       OR NEW.request_fingerprint IS DISTINCT FROM OLD.request_fingerprint THEN
      RAISE EXCEPTION 'immutable refund provenance/source/amount fields cannot be modified';
    END IF;
  END IF;

  SELECT * INTO pay FROM payments WHERE id = NEW.payment_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'payment % not found for refund', NEW.payment_id;
  END IF;
  IF NEW.currency <> pay.currency THEN
    RAISE EXCEPTION 'refund currency (%) must match payment currency (%)', NEW.currency, pay.currency;
  END IF;

  IF NEW.source_kind = 'COD_COLLECTION' THEN
    IF pay.method <> 'COD' THEN
      RAISE EXCEPTION 'COD_COLLECTION refund requires COD payment';
    END IF;
    IF pay.captured_cents <= 0 OR NEW.source_captured_cents <> pay.captured_cents THEN
      RAISE EXCEPTION 'COD_COLLECTION refund source_captured_cents (%) must match payment captured_cents (%)',
        NEW.source_captured_cents, pay.captured_cents;
    END IF;
    IF TG_OP = 'INSERT' AND pay.state NOT IN ('PAID', 'PARTIALLY_REFUNDED') THEN
      RAISE EXCEPTION 'COD_COLLECTION refund requires payment in PAID or PARTIALLY_REFUNDED state';
    END IF;
  ELSIF NEW.source_provider_transaction_pk IS NOT NULL THEN
    SELECT * INTO src FROM provider_transactions
     WHERE id = NEW.source_provider_transaction_pk;
    IF NOT FOUND OR src.payment_id IS DISTINCT FROM NEW.payment_id THEN
      RAISE EXCEPTION 'refund source provider transaction must exist and belong to payment %', NEW.payment_id;
    END IF;
    IF pay.method <> 'CARD' THEN
      RAISE EXCEPTION '% refund requires CARD payment', NEW.source_kind;
    END IF;
    IF src.provenance <> 'LIVE' OR src.capture_evidence <> 'IMMEDIATE_CAPTURE_V1' THEN
      RAISE EXCEPTION '% refund requires verified LIVE IMMEDIATE_CAPTURE_V1 source (unverified legacy rows blocked)',
        NEW.source_kind;
    END IF;
    IF src.currency <> NEW.currency THEN
      RAISE EXCEPTION 'refund currency (%) must match source transaction currency (%)',
        NEW.currency, src.currency;
    END IF;
    IF NEW.source_captured_cents <> src.amount_cents THEN
      RAISE EXCEPTION 'refund source_captured_cents (%) must match source transaction amount_cents (%)',
        NEW.source_captured_cents, src.amount_cents;
    END IF;

    IF NEW.source_kind = 'APPLIED_CAPTURE' THEN
      IF src.applied_as_capture IS NOT TRUE OR src.kind <> 'PAYMENT'
         OR src.success IS NOT TRUE OR src.pending IS NOT FALSE OR src.error_occured IS NOT FALSE THEN
        RAISE EXCEPTION 'APPLIED_CAPTURE refund must reference live applied successful PAYMENT transaction';
      END IF;
      IF TG_OP = 'INSERT' THEN
        IF pay.state NOT IN ('PAID', 'PARTIALLY_REFUNDED') THEN
          RAISE EXCEPTION 'APPLIED_CAPTURE refund requires payment in PAID or PARTIALLY_REFUNDED state';
        END IF;
        IF EXISTS (
          SELECT 1 FROM voids v
           WHERE v.source_provider_transaction_pk = NEW.source_provider_transaction_pk
             AND v.state IN ('REQUESTED', 'SUBMITTING', 'UNKNOWN', 'ACCEPTED', 'SUCCEEDED')
        ) THEN
          RAISE EXCEPTION 'APPLIED_CAPTURE refund conflicts with active or succeeded void on same source transaction';
        END IF;
      END IF;
    ELSIF NEW.source_kind = 'DUPLICATE_CAPTURE' THEN
      IF src.applied_as_capture IS NOT FALSE OR src.kind <> 'PAYMENT'
         OR src.success IS NOT TRUE OR src.pending IS NOT FALSE OR src.error_occured IS NOT FALSE THEN
        RAISE EXCEPTION 'DUPLICATE_CAPTURE refund must reference live unapplied successful PAYMENT transaction';
      END IF;
    END IF;
  END IF;

  IF NEW.provider_refund_transaction_pk IS NOT NULL THEN
    SELECT * INTO chd FROM provider_transactions
     WHERE id = NEW.provider_refund_transaction_pk;
    IF NOT FOUND OR chd.payment_id IS DISTINCT FROM NEW.payment_id THEN
      RAISE EXCEPTION 'refund child provider transaction must belong to payment %', NEW.payment_id;
    END IF;
    IF NEW.source_provider_transaction_pk IS NOT NULL
       AND chd.id = NEW.source_provider_transaction_pk THEN
      RAISE EXCEPTION 'provider_refund_transaction_pk cannot equal source_provider_transaction_pk';
    END IF;
    IF chd.provider_transaction_id <> NEW.provider_refund_transaction_id THEN
      RAISE EXCEPTION 'provider_refund_transaction_pk must match provider_refund_transaction_id';
    END IF;
    IF chd.kind <> 'REFUND' OR chd.provenance <> 'LIVE'
       OR chd.success IS NOT TRUE OR chd.pending IS NOT FALSE OR chd.error_occured IS NOT FALSE THEN
      RAISE EXCEPTION 'provider_refund_transaction_pk must reference verified live successful REFUND transaction';
    END IF;
    IF chd.amount_cents <> NEW.amount_cents OR chd.currency <> NEW.currency THEN
      RAISE EXCEPTION 'refund child transaction amount/currency must match refund row';
    END IF;
    IF NEW.source_provider_transaction_pk IS NOT NULL
       AND chd.parent_provider_transaction_id IS NOT NULL
       AND chd.parent_provider_transaction_id <> src.provider_transaction_id THEN
      RAISE EXCEPTION 'refund child parent_provider_transaction_id must match source transaction provider_transaction_id';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;
CREATE TRIGGER refunds_validate_provider_txns_trg
  BEFORE INSERT OR UPDATE
  ON refunds
  FOR EACH ROW EXECUTE FUNCTION refunds_validate_provider_txns();

CREATE TABLE refund_items (
  id            BIGSERIAL PRIMARY KEY,
  refund_id     BIGINT NOT NULL,
  order_id      INTEGER NOT NULL,
  order_item_id INTEGER,
  quantity      INTEGER CHECK (quantity IS NULL OR quantity > 0),
  amount_cents  BIGINT NOT NULL CHECK (amount_cents > 0),
  created_at    timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT refund_items_refund_order_fk
    FOREIGN KEY (refund_id, order_id)
    REFERENCES refunds (id, order_id)
    ON DELETE RESTRICT,
  CONSTRAINT refund_items_order_item_order_fk
    FOREIGN KEY (order_item_id, order_id)
    REFERENCES order_items (id, order_id)
    ON DELETE RESTRICT,
  CONSTRAINT refund_items_refund_item_unique UNIQUE NULLS NOT DISTINCT (refund_id, order_item_id),
  CONSTRAINT refund_items_quantity_requires_item
    CHECK (quantity IS NULL OR order_item_id IS NOT NULL)
);
CREATE INDEX refund_items_order_item_idx ON refund_items (order_item_id);
CREATE INDEX refund_items_order_idx ON refund_items (order_id);

-- 3.5 Voids (separate from refunds): admin-only authorization reversal or full
--     captured-transaction void. No partial void; full amount enforced by the
--     service/state machine against source transaction/traced counters.
CREATE TABLE voids (
  id                             BIGSERIAL PRIMARY KEY,
  payment_id                     INTEGER NOT NULL,
  order_id                       INTEGER NOT NULL,
  kind                           void_kind NOT NULL,
  source_provider_transaction_pk BIGINT NOT NULL,
  amount_cents                   BIGINT NOT NULL CHECK (amount_cents > 0),
  currency                       VARCHAR(3) NOT NULL DEFAULT 'EGP'
                                 CHECK (currency = upper(currency) AND length(currency) = 3),
  state                          void_state NOT NULL,
  reason                         TEXT NOT NULL CHECK (length(btrim(reason)) > 0),
  actor_key                      TEXT NOT NULL
                                 CHECK (actor_key ~ '^(user:[0-9]+|system:[A-Za-z0-9:_-]+)$'),
  operation                      TEXT NOT NULL DEFAULT 'VOID_CREATE'
                                 CHECK (operation = 'VOID_CREATE'),
  idempotency_key                TEXT NOT NULL,
  request_fingerprint            TEXT NOT NULL
                                 CHECK (request_fingerprint ~ '^[0-9a-f]{64}$'),
  requested_by_user_id           INTEGER NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
  provider_void_transaction_id   BIGINT,
  provider_void_transaction_pk   BIGINT,
  provider_error_code            TEXT,
  void_evidence_kind             void_completion_evidence,
  completion_reference           TEXT,
  lease_owner                    TEXT,
  lease_expires_at               timestamptz,
  attempt_count                  INTEGER NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
  submitted_at                   timestamptz,
  completed_at                   timestamptz,
  created_at                     timestamptz NOT NULL DEFAULT now(),
  updated_at                     timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT voids_id_order_unique
    UNIQUE (id, order_id),
  CONSTRAINT voids_payment_order_fk
    FOREIGN KEY (payment_id, order_id)
    REFERENCES payments (id, order_id)
    ON DELETE RESTRICT,
  CONSTRAINT voids_source_txn_payment_fk
    FOREIGN KEY (source_provider_transaction_pk, payment_id)
    REFERENCES provider_transactions (id, payment_id)
    ON DELETE RESTRICT,
  CONSTRAINT voids_child_txn_payment_fk
    FOREIGN KEY (provider_void_transaction_pk, payment_id)
    REFERENCES provider_transactions (id, payment_id)
    ON DELETE RESTRICT,
  CONSTRAINT voids_actor_matches_user CHECK (
    actor_key = 'user:' || requested_by_user_id::text
  ),
  CONSTRAINT voids_key_format CHECK (
    idempotency_key ~ '^[A-Za-z0-9_-]{8,128}$'
  ),
  CONSTRAINT voids_idempotency_unique
    UNIQUE (actor_key, operation, idempotency_key),
  CONSTRAINT voids_terminal_completed_at CHECK (
    state NOT IN ('SUCCEEDED', 'FAILED', 'CANCELLED') OR completed_at IS NOT NULL
  ),
  CONSTRAINT voids_completion_evidence CHECK (
    state <> 'SUCCEEDED'
    OR (
      completed_at IS NOT NULL
      AND completion_reference IS NOT NULL
      AND length(btrim(completion_reference)) > 0
      AND void_evidence_kind = 'PAYMOB_VERIFIED_VOID'
      AND provider_void_transaction_id IS NOT NULL
      AND provider_void_transaction_pk IS NOT NULL
    )
  ),
  CONSTRAINT voids_evidence_only_when_succeeded CHECK (
    (void_evidence_kind IS NULL AND state <> 'SUCCEEDED')
    OR (void_evidence_kind IS NOT NULL AND state = 'SUCCEEDED')
  ),
  CONSTRAINT voids_provider_field_values CHECK (
    (provider_void_transaction_id IS NULL OR provider_void_transaction_id > 0)
    AND (provider_void_transaction_pk IS NULL OR provider_void_transaction_id IS NOT NULL)
  ),
  CONSTRAINT voids_lease_pair CHECK (
    (lease_owner IS NULL) = (lease_expires_at IS NULL)
  ),
  CONSTRAINT voids_lease_only_submitting CHECK (
    lease_owner IS NULL OR state = 'SUBMITTING'
  )
);
CREATE UNIQUE INDEX voids_provider_void_txn_unique
  ON voids (provider_void_transaction_id)
  WHERE provider_void_transaction_id IS NOT NULL;
CREATE UNIQUE INDEX voids_provider_void_txn_pk_unique
  ON voids (provider_void_transaction_pk)
  WHERE provider_void_transaction_pk IS NOT NULL;
CREATE UNIQUE INDEX voids_one_inflight_per_payment
  ON voids (payment_id)
  WHERE state IN ('SUBMITTING', 'UNKNOWN', 'ACCEPTED');
CREATE INDEX voids_payment_idx ON voids (payment_id, id);
CREATE INDEX voids_state_idx ON voids (state, updated_at);
CREATE INDEX voids_lease_idx
  ON voids (lease_expires_at) WHERE state = 'SUBMITTING';
CREATE INDEX voids_source_txn_idx ON voids (source_provider_transaction_pk);

-- Cross-table trigger (Revision 1.2 Findings 3, 4, 6):
--   - Declarative composite FKs guarantee (payment_id, order_id) and source/
--     child transaction payment ownership.
--   - This trigger enforces non-key invariants:
--     1) immutability of identity/source/kind/amount/currency/actor fields;
--     2) CARD payment method, currency parity, and exact full-amount match
--        against the source transaction and open_authorized_cents / captured_cents;
--     3) LIVE verified source (LEGACY_PAID_BACKFILL blocked until verified);
--     4) no incompatible refund/void overlap on INSERT;
--     5) child txn kind/amount/currency/success/parent match.
--   - Note (Finding 6): AUTHORIZATION_REVERSAL is schema-modeled for observed
--     auth-only reconciliation and gated off by default until E19/E21 pass.
CREATE FUNCTION voids_validate_provider_txns()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  pay payments%ROWTYPE;
  src provider_transactions%ROWTYPE;
  chd provider_transactions%ROWTYPE;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    IF NEW.payment_id IS DISTINCT FROM OLD.payment_id
       OR NEW.order_id IS DISTINCT FROM OLD.order_id
       OR NEW.kind IS DISTINCT FROM OLD.kind
       OR NEW.source_provider_transaction_pk IS DISTINCT FROM OLD.source_provider_transaction_pk
       OR NEW.amount_cents IS DISTINCT FROM OLD.amount_cents
       OR NEW.currency IS DISTINCT FROM OLD.currency
       OR NEW.requested_by_user_id IS DISTINCT FROM OLD.requested_by_user_id
       OR NEW.actor_key IS DISTINCT FROM OLD.actor_key
       OR NEW.operation IS DISTINCT FROM OLD.operation
       OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
       OR NEW.request_fingerprint IS DISTINCT FROM OLD.request_fingerprint THEN
      RAISE EXCEPTION 'immutable void source/kind/amount/currency/actor fields cannot be modified';
    END IF;
  END IF;

  SELECT * INTO pay FROM payments WHERE id = NEW.payment_id;
  IF NOT FOUND OR pay.method <> 'CARD' THEN
    RAISE EXCEPTION 'void requires existing CARD payment';
  END IF;
  IF NEW.currency <> pay.currency THEN
    RAISE EXCEPTION 'void currency (%) must match payment currency (%)', NEW.currency, pay.currency;
  END IF;

  SELECT * INTO src FROM provider_transactions
   WHERE id = NEW.source_provider_transaction_pk;
  IF NOT FOUND OR src.payment_id IS DISTINCT FROM NEW.payment_id THEN
    RAISE EXCEPTION 'void source provider transaction must belong to payment %', NEW.payment_id;
  END IF;
  IF src.provenance <> 'LIVE' THEN
    RAISE EXCEPTION 'void requires LIVE verified source transaction (unverified legacy rows blocked)';
  END IF;
  IF src.currency <> NEW.currency THEN
    RAISE EXCEPTION 'void currency (%) must match source transaction currency (%)', NEW.currency, src.currency;
  END IF;
  IF NEW.amount_cents <> src.amount_cents THEN
    RAISE EXCEPTION 'void must be full source transaction amount: void (%) <> source (%)',
      NEW.amount_cents, src.amount_cents;
  END IF;

  IF NEW.kind = 'AUTHORIZATION_REVERSAL' THEN
    IF src.kind <> 'AUTHORIZATION' OR src.success IS NOT TRUE
       OR src.pending IS NOT FALSE OR src.error_occured IS NOT FALSE THEN
      RAISE EXCEPTION 'AUTHORIZATION_REVERSAL void must reference live successful AUTHORIZATION transaction';
    END IF;
    IF TG_OP = 'INSERT' THEN
      IF pay.state <> 'AUTHORIZED' OR NEW.amount_cents <> pay.open_authorized_cents THEN
        RAISE EXCEPTION 'AUTHORIZATION_REVERSAL requires AUTHORIZED payment and full open_authorized_cents';
      END IF;
    END IF;
  ELSIF NEW.kind = 'CAPTURED_TRANSACTION_VOID' THEN
    IF src.applied_as_capture IS NOT TRUE OR src.kind <> 'PAYMENT'
       OR src.capture_evidence <> 'IMMEDIATE_CAPTURE_V1'
       OR src.success IS NOT TRUE OR src.pending IS NOT FALSE OR src.error_occured IS NOT FALSE THEN
      RAISE EXCEPTION 'CAPTURED_TRANSACTION_VOID must reference live applied IMMEDIATE_CAPTURE_V1 PAYMENT transaction';
    END IF;
    IF TG_OP = 'INSERT' THEN
      IF pay.state <> 'PAID' OR pay.refunded_cents <> 0
         OR pay.refund_reserved_cents <> 0 OR pay.voided_cents <> 0
         OR NEW.amount_cents <> pay.captured_cents THEN
        RAISE EXCEPTION 'CAPTURED_TRANSACTION_VOID requires PAID payment with zero refunds/reservations and full captured_cents';
      END IF;
      IF EXISTS (
        SELECT 1 FROM refunds r
         WHERE r.source_provider_transaction_pk = NEW.source_provider_transaction_pk
           AND r.state IN (
             'AWAITING_APPROVAL', 'REQUESTED', 'APPROVED', 'SUBMITTING',
             'UNKNOWN', 'ACCEPTED', 'SUCCEEDED', 'COMPLETED'
           )
      ) THEN
        RAISE EXCEPTION 'CAPTURED_TRANSACTION_VOID conflicts with existing or completed refund on same source transaction';
      END IF;
    END IF;
  END IF;

  IF TG_OP = 'INSERT' AND EXISTS (
    SELECT 1 FROM voids v
     WHERE v.source_provider_transaction_pk = NEW.source_provider_transaction_pk
       AND v.state IN ('REQUESTED', 'SUBMITTING', 'UNKNOWN', 'ACCEPTED', 'SUCCEEDED')
  ) THEN
    RAISE EXCEPTION 'another active or succeeded void already exists for source transaction %',
      NEW.source_provider_transaction_pk;
  END IF;

  IF NEW.provider_void_transaction_pk IS NOT NULL THEN
    SELECT * INTO chd FROM provider_transactions
     WHERE id = NEW.provider_void_transaction_pk;
    IF NOT FOUND OR chd.payment_id IS DISTINCT FROM NEW.payment_id THEN
      RAISE EXCEPTION 'void child provider transaction must belong to payment %', NEW.payment_id;
    END IF;
    IF chd.id = NEW.source_provider_transaction_pk THEN
      RAISE EXCEPTION 'provider_void_transaction_pk cannot equal source_provider_transaction_pk';
    END IF;
    IF chd.provider_transaction_id <> NEW.provider_void_transaction_id THEN
      RAISE EXCEPTION 'provider_void_transaction_pk must match provider_void_transaction_id';
    END IF;
    IF chd.kind <> 'VOID' OR chd.provenance <> 'LIVE'
       OR chd.success IS NOT TRUE OR chd.pending IS NOT FALSE OR chd.error_occured IS NOT FALSE THEN
      RAISE EXCEPTION 'provider_void_transaction_pk must reference verified live successful VOID transaction';
    END IF;
    IF chd.amount_cents <> NEW.amount_cents OR chd.currency <> NEW.currency THEN
      RAISE EXCEPTION 'void child transaction amount/currency must match void row';
    END IF;
    IF chd.parent_provider_transaction_id IS NOT NULL
       AND chd.parent_provider_transaction_id <> src.provider_transaction_id THEN
      RAISE EXCEPTION 'void child parent_provider_transaction_id must match source transaction provider_transaction_id';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;
CREATE TRIGGER voids_validate_provider_txns_trg
  BEFORE INSERT OR UPDATE
  ON voids
  FOR EACH ROW EXECUTE FUNCTION voids_validate_provider_txns();

-- 3.6 Cancellation idempotency + stored response snapshots. Scope is
--     (actor_key, operation, idempotency_key); system actors cover TTL sweeps.
CREATE TABLE order_cancellations (
  id                   BIGSERIAL PRIMARY KEY,
  order_id             INTEGER NOT NULL UNIQUE REFERENCES orders(id) ON DELETE RESTRICT,
  reason               TEXT CHECK (reason IS NULL OR length(btrim(reason)) > 0),
  cancelled_by_user_id INTEGER REFERENCES users(id) ON DELETE RESTRICT,
  actor_key            TEXT NOT NULL
                       CHECK (actor_key ~ '^(user:[0-9]+|system:[A-Za-z0-9:_-]+)$'),
  operation            TEXT NOT NULL DEFAULT 'ORDER_CANCELLATION'
                       CHECK (operation = 'ORDER_CANCELLATION'),
  idempotency_key      TEXT NOT NULL,
  request_fingerprint  TEXT NOT NULL
                       CHECK (request_fingerprint ~ '^[0-9a-f]{64}$'),
  response_snapshot    JSONB NOT NULL
                       CHECK (jsonb_typeof(response_snapshot) = 'object'),
  created_at           timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT order_cancellations_key_format CHECK (
    idempotency_key ~ '^[A-Za-z0-9_-]{8,128}$' OR actor_key LIKE 'system:%'
  ),
  CONSTRAINT order_cancellations_actor CHECK (
    (actor_key LIKE 'system:%' AND cancelled_by_user_id IS NULL)
    OR (cancelled_by_user_id IS NOT NULL AND actor_key = 'user:' || cancelled_by_user_id::text)
  ),
  CONSTRAINT order_cancellations_idempotency_unique
    UNIQUE (actor_key, operation, idempotency_key)
);

CREATE TABLE order_item_cancellations (
  id                   BIGSERIAL PRIMARY KEY,
  order_id             INTEGER NOT NULL REFERENCES orders(id) ON DELETE RESTRICT,
  order_item_id        INTEGER NOT NULL,
  quantity             INTEGER NOT NULL CHECK (quantity > 0),
  amount_cents         BIGINT NOT NULL CHECK (amount_cents > 0),
  reason               TEXT NOT NULL CHECK (length(btrim(reason)) > 0),
  cancelled_by_user_id INTEGER REFERENCES users(id) ON DELETE RESTRICT,
  actor_key            TEXT NOT NULL
                       CHECK (actor_key ~ '^(user:[0-9]+|system:[A-Za-z0-9:_-]+)$'),
  operation            TEXT NOT NULL DEFAULT 'ITEM_CANCELLATION'
                       CHECK (operation = 'ITEM_CANCELLATION'),
  idempotency_key      TEXT NOT NULL,
  request_fingerprint  TEXT NOT NULL
                       CHECK (request_fingerprint ~ '^[0-9a-f]{64}$'),
  response_snapshot    JSONB NOT NULL
                       CHECK (jsonb_typeof(response_snapshot) = 'object'),
  refund_id            BIGINT,
  created_at           timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT order_item_cancellations_item_order_fk
    FOREIGN KEY (order_item_id, order_id)
    REFERENCES order_items (id, order_id)
    ON DELETE RESTRICT,
  CONSTRAINT order_item_cancellations_refund_order_fk
    FOREIGN KEY (refund_id, order_id)
    REFERENCES refunds (id, order_id)
    ON DELETE RESTRICT,
  CONSTRAINT order_item_cancellations_key_format CHECK (
    idempotency_key ~ '^[A-Za-z0-9_-]{8,128}$' OR actor_key LIKE 'system:%'
  ),
  CONSTRAINT order_item_cancellations_actor CHECK (
    (actor_key LIKE 'system:%' AND cancelled_by_user_id IS NULL)
    OR (cancelled_by_user_id IS NOT NULL AND actor_key = 'user:' || cancelled_by_user_id::text)
  ),
  CONSTRAINT order_item_cancellations_idempotency_unique
    UNIQUE (actor_key, operation, idempotency_key)
);
CREATE UNIQUE INDEX order_item_cancellations_one_per_refund
  ON order_item_cancellations (refund_id) WHERE refund_id IS NOT NULL;
CREATE INDEX order_item_cancellations_order_idx
  ON order_item_cancellations (order_id, id);
CREATE INDEX order_item_cancellations_item_idx
  ON order_item_cancellations (order_item_id, id);

-- 3.7 Append-only payment event journal. UPDATE/DELETE/TRUNCATE are rejected
--     by trigger; production grants additionally revoke UPDATE/DELETE/TRUNCATE.
--     Revision 1.2 Finding 2:
--       - Supporting UNIQUE (id, payment_id, order_id) allows refunds to enforce
--         same-payment/same-order provenance for source_event_id declaratively.
--       - Standalone provider_transaction_pk FK guarantees existence even when
--         payment_id IS NULL (unmatched webhook); composite FK guarantees parity
--         when payment_id IS NOT NULL; BEFORE INSERT trigger enforces exact
--         IS NOT DISTINCT FROM ownership parity so a linked provider transaction
--         can NEVER bypass validation by passing payment_id = NULL.
CREATE TABLE payment_events (
  id                      BIGSERIAL PRIMARY KEY,
  event_type              TEXT NOT NULL CHECK (length(btrim(event_type)) > 0),
  source                  payment_event_source NOT NULL,
  actor_type              actor_type NOT NULL DEFAULT 'SYSTEM',
  actor_user_id           INTEGER REFERENCES users(id) ON DELETE RESTRICT,
  actor_key               TEXT,
  correlation_id          TEXT,
  payment_id              INTEGER REFERENCES payments(id) ON DELETE RESTRICT,
  order_id                INTEGER REFERENCES orders(id) ON DELETE RESTRICT,
  attempt_id              BIGINT,
  refund_id               BIGINT,
  void_id                 BIGINT,
  webhook_inbox_id        BIGINT REFERENCES webhook_inbox(id) ON DELETE RESTRICT,
  provider_transaction_pk BIGINT REFERENCES provider_transactions(id) ON DELETE RESTRICT,
  payload                 JSONB NOT NULL DEFAULT '{}'::jsonb
                          CHECK (jsonb_typeof(payload) = 'object'),
  created_at              timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT payment_events_id_payment_order_unique
    UNIQUE (id, payment_id, order_id),
  CONSTRAINT payment_events_actor_provenance CHECK (
    (actor_type = 'USER' AND actor_user_id IS NOT NULL)
    OR (actor_type = 'SYSTEM' AND actor_user_id IS NULL)
  ),
  CONSTRAINT payment_events_payment_requires_order
    CHECK (payment_id IS NULL OR order_id IS NOT NULL),
  CONSTRAINT payment_events_attempt_requires_payment
    CHECK (attempt_id IS NULL OR payment_id IS NOT NULL),
  CONSTRAINT payment_events_refund_requires_payment_order
    CHECK (refund_id IS NULL OR (payment_id IS NOT NULL AND order_id IS NOT NULL)),
  CONSTRAINT payment_events_void_requires_payment_order
    CHECK (void_id IS NULL OR (payment_id IS NOT NULL AND order_id IS NOT NULL)),
  CONSTRAINT payment_events_payment_order_fk
    FOREIGN KEY (payment_id, order_id)
    REFERENCES payments (id, order_id)
    ON DELETE RESTRICT,
  CONSTRAINT payment_events_attempt_payment_fk
    FOREIGN KEY (attempt_id, payment_id)
    REFERENCES payment_attempts (id, payment_id)
    ON DELETE RESTRICT,
  CONSTRAINT payment_events_refund_order_fk
    FOREIGN KEY (refund_id, order_id)
    REFERENCES refunds (id, order_id)
    ON DELETE RESTRICT,
  CONSTRAINT payment_events_void_order_fk
    FOREIGN KEY (void_id, order_id)
    REFERENCES voids (id, order_id)
    ON DELETE RESTRICT,
  CONSTRAINT payment_events_txn_payment_fk
    FOREIGN KEY (provider_transaction_pk, payment_id)
    REFERENCES provider_transactions (id, payment_id)
    ON DELETE RESTRICT
);
-- Close MATCH SIMPLE nullable gap for provider_transaction_pk on payment_events:
-- unmatched txn (pt.payment_id IS NULL) => event.payment_id MUST be NULL;
-- linked txn (pt.payment_id = P) => event.payment_id MUST equal P.
CREATE FUNCTION payment_events_check_txn_ownership()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  pt_payment_id INTEGER;
BEGIN
  IF NEW.provider_transaction_pk IS NOT NULL THEN
    SELECT payment_id INTO pt_payment_id
      FROM provider_transactions
     WHERE id = NEW.provider_transaction_pk;
    IF pt_payment_id IS DISTINCT FROM NEW.payment_id THEN
      RAISE EXCEPTION 'payment_events provider_transaction_pk % belongs to payment %, not %',
        NEW.provider_transaction_pk, pt_payment_id, NEW.payment_id;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER payment_events_txn_ownership_trg
  BEFORE INSERT ON payment_events
  FOR EACH ROW EXECUTE FUNCTION payment_events_check_txn_ownership();

-- Deferred composite FK resolving creation order (Revision 1.2 Finding 2A):
-- system refunds link to the immutable payment_events row belonging to the
-- SAME (payment_id, order_id). Insert order remains strictly acyclic:
-- 1) insert triggering payment_event (payment_id=P, order_id=O, refund_id=NULL)
-- 2) insert refund referencing (source_event_id, P, O)
-- 3) insert REFUND_OBLIGATION_CREATED event referencing (refund_id, P, O).
ALTER TABLE refunds
  ADD CONSTRAINT refunds_source_event_payment_order_fk
  FOREIGN KEY (source_event_id, payment_id, order_id)
  REFERENCES payment_events (id, payment_id, order_id)
  ON DELETE RESTRICT;

CREATE INDEX payment_events_payment_idx ON payment_events (payment_id, id);
CREATE INDEX payment_events_order_idx ON payment_events (order_id, id);
CREATE INDEX payment_events_refund_idx ON payment_events (refund_id, id) WHERE refund_id IS NOT NULL;
CREATE INDEX payment_events_void_idx ON payment_events (void_id, id) WHERE void_id IS NOT NULL;
CREATE INDEX payment_events_type_idx ON payment_events (event_type, created_at);

CREATE FUNCTION payment_events_reject_mutation()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  RAISE EXCEPTION 'payment_events is append-only';
END;
$$;
CREATE TRIGGER payment_events_no_update_delete
  BEFORE UPDATE OR DELETE ON payment_events
  FOR EACH ROW EXECUTE FUNCTION payment_events_reject_mutation();
CREATE TRIGGER payment_events_no_truncate
  BEFORE TRUNCATE ON payment_events
  FOR EACH STATEMENT EXECUTE FUNCTION payment_events_reject_mutation();

-- 3.8 Reconciliation cases (deduped anomalies / required decisions).
CREATE TABLE reconciliation_cases (
  id                      BIGSERIAL PRIMARY KEY,
  case_type               reconciliation_case_type NOT NULL,
  dedupe_key              TEXT NOT NULL UNIQUE CHECK (length(btrim(dedupe_key)) > 0),
  status                  reconciliation_status NOT NULL DEFAULT 'OPEN',
  severity                SMALLINT NOT NULL DEFAULT 2 CHECK (severity BETWEEN 1 AND 3),
  payment_id              INTEGER REFERENCES payments(id) ON DELETE RESTRICT,
  order_id                INTEGER REFERENCES orders(id) ON DELETE RESTRICT,
  attempt_id              BIGINT,
  refund_id               BIGINT,
  void_id                 BIGINT,
  webhook_inbox_id        BIGINT REFERENCES webhook_inbox(id) ON DELETE RESTRICT,
  provider_transaction_pk BIGINT REFERENCES provider_transactions(id) ON DELETE RESTRICT,
  details                 JSONB NOT NULL DEFAULT '{}'::jsonb
                          CHECK (jsonb_typeof(details) = 'object'),
  resolution_due_at       timestamptz,
  escalated_at            timestamptz,
  resolution_note         TEXT,
  acknowledged_by_user_id INTEGER REFERENCES users(id) ON DELETE RESTRICT,
  acknowledged_at         timestamptz,
  resolved_at             timestamptz,
  resolved_by_user_id     INTEGER REFERENCES users(id) ON DELETE RESTRICT,
  created_at              timestamptz NOT NULL DEFAULT now(),
  updated_at              timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT reconciliation_cases_payment_requires_order
    CHECK (payment_id IS NULL OR order_id IS NOT NULL),
  CONSTRAINT reconciliation_cases_attempt_requires_payment
    CHECK (attempt_id IS NULL OR payment_id IS NOT NULL),
  CONSTRAINT reconciliation_cases_refund_requires_payment_order
    CHECK (refund_id IS NULL OR (payment_id IS NOT NULL AND order_id IS NOT NULL)),
  CONSTRAINT reconciliation_cases_void_requires_payment_order
    CHECK (void_id IS NULL OR (payment_id IS NOT NULL AND order_id IS NOT NULL)),
  CONSTRAINT reconciliation_cases_payment_order_fk
    FOREIGN KEY (payment_id, order_id)
    REFERENCES payments (id, order_id)
    ON DELETE RESTRICT,
  CONSTRAINT reconciliation_cases_attempt_payment_fk
    FOREIGN KEY (attempt_id, payment_id)
    REFERENCES payment_attempts (id, payment_id)
    ON DELETE RESTRICT,
  CONSTRAINT reconciliation_cases_refund_order_fk
    FOREIGN KEY (refund_id, order_id)
    REFERENCES refunds (id, order_id)
    ON DELETE RESTRICT,
  CONSTRAINT reconciliation_cases_void_order_fk
    FOREIGN KEY (void_id, order_id)
    REFERENCES voids (id, order_id)
    ON DELETE RESTRICT,
  CONSTRAINT reconciliation_cases_txn_payment_fk
    FOREIGN KEY (provider_transaction_pk, payment_id)
    REFERENCES provider_transactions (id, payment_id)
    ON DELETE RESTRICT,
  CONSTRAINT reconciliation_cases_resolution_complete CHECK (
    status <> 'RESOLVED'
    OR (resolved_at IS NOT NULL AND resolved_by_user_id IS NOT NULL
        AND resolution_note IS NOT NULL AND length(btrim(resolution_note)) > 0)
  ),
  CONSTRAINT reconciliation_cases_ack_time CHECK (
    status = 'OPEN' OR acknowledged_at IS NOT NULL OR resolved_at IS NOT NULL
  ),
  CONSTRAINT reconciliation_cases_ack_actor CHECK (
    status <> 'ACKNOWLEDGED' OR acknowledged_by_user_id IS NOT NULL
  )
);
CREATE INDEX reconciliation_cases_open_idx
  ON reconciliation_cases (case_type, created_at) WHERE status <> 'RESOLVED';
CREATE INDEX reconciliation_cases_due_idx
  ON reconciliation_cases (resolution_due_at)
  WHERE status <> 'RESOLVED' AND resolution_due_at IS NOT NULL;
CREATE INDEX reconciliation_cases_payment_idx ON reconciliation_cases (payment_id, id);
CREATE INDEX reconciliation_cases_order_idx ON reconciliation_cases (order_id, id);
CREATE INDEX reconciliation_cases_void_idx
  ON reconciliation_cases (void_id) WHERE void_id IS NOT NULL;

-- Close MATCH SIMPLE nullable gap for provider_transaction_pk on reconciliation_cases
-- (Revision 1.2 Finding 2B): unmatched txn => case.payment_id NULL; linked txn => exact match.
CREATE FUNCTION reconciliation_cases_check_txn_ownership()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  pt_payment_id INTEGER;
BEGIN
  IF NEW.provider_transaction_pk IS NOT NULL THEN
    SELECT payment_id INTO pt_payment_id
      FROM provider_transactions
     WHERE id = NEW.provider_transaction_pk;
    IF pt_payment_id IS DISTINCT FROM NEW.payment_id THEN
      RAISE EXCEPTION 'reconciliation_cases provider_transaction_pk % belongs to payment %, not %',
        NEW.provider_transaction_pk, pt_payment_id, NEW.payment_id;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER reconciliation_cases_txn_ownership_trg
  BEFORE INSERT OR UPDATE OF provider_transaction_pk, payment_id
  ON reconciliation_cases
  FOR EACH ROW EXECUTE FUNCTION reconciliation_cases_check_txn_ownership();

-- 3.9 Optional job execution telemetry for observability dashboards.
CREATE TABLE job_runs (
  id              BIGSERIAL PRIMARY KEY,
  job_name        TEXT NOT NULL,
  status          job_run_status NOT NULL DEFAULT 'RUNNING',
  started_at      timestamptz NOT NULL DEFAULT now(),
  finished_at     timestamptz,
  processed_count INTEGER NOT NULL DEFAULT 0 CHECK (processed_count >= 0),
  error           TEXT,
  CONSTRAINT job_runs_finish_check CHECK (status = 'RUNNING' OR finished_at IS NOT NULL),
  CONSTRAINT job_runs_finish_after_start CHECK (
    finished_at IS NULL OR finished_at >= started_at
  )
);
CREATE INDEX job_runs_name_started_idx ON job_runs (job_name, started_at DESC);

-- ---------------------------------------------------------------------
-- 4. Invariant-check queries for drift detector (reference implementations,
--    not triggers). Executed under READ COMMITTED read-only snapshots;
--    every domain transition updates orders, payments, reservations and
--    provider_transactions atomically so committed financial drift is NEVER
--    caused by in-flight transitions.
--    Policy legend:
--      [NEVER AUTO-FIX]  -> deduped P1 reconciliation_case; audited runbook
--      [AUTO-REPAIRABLE] -> operational lease/retention sweep only
-- ---------------------------------------------------------------------
-- 4.1 ORDER_PAYMENT_STATE_MISMATCH [NEVER AUTO-FIX]
--     Checks both "order PAID while payment is not" and "payment PAID while
--     order is not", plus full state mapping.
--     Legitimate exception: orders.payment_state = 'AWAITING_PAYMENT' maps to
--     payments.state IN ('PENDING', 'PROCESSING') (UNPAID allowed when CARD
--     PENDING with no attempt). Late capture on CANCELLED order legitimately
--     has orders.status='CANCELLED', orders.payment_state='PAID',
--     payments.state='PAID' (tracked separately by PAID_CANCELLED_ORDER case).
--   SELECT o.id AS order_id, p.id AS payment_id,
--          o.payment_state AS order_payment_state, p.state AS payment_state
--   FROM orders o
--   JOIN payments p ON p.order_id = o.id
--   WHERE (o.payment_state = 'PAID' AND p.state <> 'PAID')
--      OR (p.state = 'PAID' AND o.payment_state <> 'PAID')
--      OR (p.state IN ('AUTHORIZED','PARTIALLY_REFUNDED','REFUNDED','VOIDED','CANCELLED','EXPIRED')
--          AND o.payment_state::text <> p.state::text)
--      OR (p.state IN ('PENDING','PROCESSING')
--          AND o.payment_state NOT IN ('UNPAID','AWAITING_PAYMENT'));
--
-- 4.2 ORDER_MISSING_PAYMENT [NEVER AUTO-FIX]
--     Legitimate exception: 30 legacy orphan ACTIVE orders with
--     orders.payment_state = 'UNPAID' and no payment row (classified in E4).
--   SELECT o.id, o.status, o.payment_state
--   FROM orders o
--   LEFT JOIN payments p ON p.order_id = o.id
--   WHERE p.id IS NULL
--     AND o.payment_state NOT IN ('UNPAID', 'CANCELLED', 'EXPIRED');
--
-- 4.3 DUPLICATE_AGGREGATE_PAYMENT [NEVER AUTO-FIX]
--     Defense-in-depth behind payments_order_id_unique.
--   SELECT order_id, COUNT(*) AS payment_count
--   FROM payments
--   GROUP BY order_id
--   HAVING COUNT(*) > 1;
--
-- 4.4 FINANCIAL_TOTALS_MISMATCH [NEVER AUTO-FIX]
--     Checks order total vs payment original amount, order items sum, and
--     legacy numeric mirror parity.
--   SELECT o.id AS order_id, p.id AS payment_id,
--          o.total_cents, p.amount_cents,
--          (SELECT COALESCE(SUM(oi.unit_price_cents * oi.quantity), 0)
--             FROM order_items oi WHERE oi.order_id = o.id) AS items_sum_cents
--   FROM orders o
--   LEFT JOIN payments p ON p.order_id = o.id
--   WHERE (p.id IS NOT NULL AND o.total_cents <> p.amount_cents)
--      OR o.total_cents <> (SELECT COALESCE(SUM(oi.unit_price_cents * oi.quantity), 0)
--                             FROM order_items oi WHERE oi.order_id = o.id)
--      OR (p.id IS NOT NULL AND p.captured_cents = 0 AND p.state NOT IN ('CANCELLED','EXPIRED')
--          AND p.due_cents <> (SELECT COALESCE(SUM(oi.unit_price_cents * (oi.quantity - oi.cancelled_quantity)), 0)
--                                FROM order_items oi WHERE oi.order_id = o.id));
--
-- 4.5 PAID_WITHOUT_CAPTURE / CAPTURE_TOTAL_MISMATCH [NEVER AUTO-FIX]
--   SELECT p.id AS payment_id, p.captured_cents, pt.id AS txn_pk, pt.amount_cents
--   FROM payments p
--   LEFT JOIN provider_transactions pt
--     ON pt.payment_id = p.id AND pt.applied_as_capture
--   WHERE p.method = 'CARD'
--     AND ((p.captured_cents > 0 AND pt.id IS NULL)
--       OR (p.captured_cents = 0 AND pt.id IS NOT NULL)
--       OR (pt.id IS NOT NULL AND p.captured_cents <> pt.amount_cents));
--
-- 4.6 COUNTER_DRIFT [NEVER AUTO-FIX]
--   SELECT p.id FROM payments p
--   WHERE p.refunded_cents + p.refund_reserved_cents > p.captured_cents
--      OR p.voided_cents > p.captured_cents
--      OR (p.state = 'REFUNDED' AND p.refunded_cents <> p.captured_cents)
--      OR (p.state = 'VOIDED' AND p.voided_cents <> p.captured_cents)
--      OR (p.state = 'PAID' AND p.refunded_cents <> 0)
--      OR (p.state = 'PARTIALLY_REFUNDED'
--          AND (p.refunded_cents <= 0 OR p.refunded_cents >= p.captured_cents))
--      OR (p.method = 'CARD' AND p.captured_cents > 0 AND p.capture_evidence IS NULL)
--      OR (p.state = 'AUTHORIZED'
--          AND (p.captured_cents <> 0 OR p.due_cents <= 0 OR p.open_authorized_cents <> p.due_cents))
--      OR (p.state <> 'AUTHORIZED' AND p.open_authorized_cents <> 0);
--
-- 4.7 REFUND_TOTAL_DRIFT / REFUND_OVER_CAPACITY [NEVER AUTO-FIX]
--   -- Payment-level applied/COD refund counters vs refunds table:
--   SELECT p.id AS payment_id,
--          p.refunded_cents,
--          COALESCE(SUM(r.amount_cents) FILTER (WHERE r.state IN ('SUCCEEDED','COMPLETED')), 0) AS actual_refunded,
--          p.refund_reserved_cents,
--          COALESCE(SUM(r.amount_cents) FILTER (WHERE r.state IN ('AWAITING_APPROVAL','REQUESTED','APPROVED','SUBMITTING','UNKNOWN','ACCEPTED')), 0) AS actual_reserved
--   FROM payments p
--   LEFT JOIN refunds r
--     ON r.payment_id = p.id AND r.source_kind IN ('APPLIED_CAPTURE','COD_COLLECTION')
--   GROUP BY p.id, p.refunded_cents, p.refund_reserved_cents
--   HAVING p.refunded_cents <> COALESCE(SUM(r.amount_cents) FILTER (WHERE r.state IN ('SUCCEEDED','COMPLETED')), 0)
--       OR p.refund_reserved_cents <> COALESCE(SUM(r.amount_cents) FILTER (WHERE r.state IN ('AWAITING_APPROVAL','REQUESTED','APPROVED','SUBMITTING','UNKNOWN','ACCEPTED')), 0)
--       OR COALESCE(SUM(r.amount_cents) FILTER (WHERE r.state IN ('SUCCEEDED','COMPLETED','AWAITING_APPROVAL','REQUESTED','APPROVED','SUBMITTING','UNKNOWN','ACCEPTED')), 0) > MAX(p.captured_cents);
--   -- Duplicate-capture local counters vs duplicate-source refunds:
--   SELECT pt.id AS provider_txn_pk, pt.amount_cents,
--          pt.local_refunded_cents, pt.local_refund_reserved_cents,
--          COALESCE(SUM(r.amount_cents) FILTER (WHERE r.state = 'SUCCEEDED'), 0) AS actual_refunded,
--          COALESCE(SUM(r.amount_cents) FILTER (WHERE r.state IN ('AWAITING_APPROVAL','REQUESTED','SUBMITTING','UNKNOWN','ACCEPTED')), 0) AS actual_reserved
--   FROM provider_transactions pt
--   LEFT JOIN refunds r
--     ON r.source_provider_transaction_pk = pt.id AND r.source_kind = 'DUPLICATE_CAPTURE'
--   WHERE pt.kind = 'PAYMENT' AND NOT pt.applied_as_capture AND pt.success IS TRUE
--   GROUP BY pt.id, pt.amount_cents, pt.local_refunded_cents, pt.local_refund_reserved_cents
--   HAVING pt.local_refunded_cents <> COALESCE(SUM(r.amount_cents) FILTER (WHERE r.state = 'SUCCEEDED'), 0)
--       OR pt.local_refund_reserved_cents <> COALESCE(SUM(r.amount_cents) FILTER (WHERE r.state IN ('AWAITING_APPROVAL','REQUESTED','SUBMITTING','UNKNOWN','ACCEPTED')), 0)
--       OR pt.local_refunded_cents + pt.local_refund_reserved_cents > pt.amount_cents;
--
-- 4.8 ALLOCATED_WITHOUT_PAYMENT / INELIGIBLE_ALLOCATION [NEVER AUTO-FIX]
--     Legitimate exception: COD ALLOCATED with payments.state = 'PENDING'.
--   SELECT r.id AS reservation_id, oi.order_id, oi.status AS item_status,
--          o.status AS order_status, p.method, p.state AS payment_state
--   FROM inventory_reservations r
--   JOIN order_items oi ON oi.id = r.order_item_id
--   JOIN orders o ON o.id = oi.order_id
--   JOIN payments p ON p.order_id = o.id
--   WHERE r.state = 'ALLOCATED'
--     AND (o.status = 'CANCELLED'
--       OR oi.status = 'CANCELLED'
--       OR (p.method = 'CARD' AND p.state NOT IN ('PAID', 'PARTIALLY_REFUNDED', 'REFUNDED'))
--       OR (p.method = 'COD' AND p.state NOT IN ('PENDING', 'PAID')));
--
-- 4.9 SHIPMENT_WITHOUT_PAYMENT_AUTHORITY [NEVER AUTO-FIX]
--     Legitimate exceptions: COD shipped while PENDING; CARD delivered then
--     later REFUNDED (post-delivery goodwill refund).
--   SELECT oi.id AS order_item_id, oi.order_id, oi.status, p.method, p.state AS payment_state
--   FROM order_items oi
--   JOIN orders o ON o.id = oi.order_id
--   LEFT JOIN payments p ON p.order_id = o.id
--   WHERE oi.status IN ('SHIPPED', 'DELIVERED')
--     AND (p.id IS NULL
--       OR (p.method = 'CARD' AND p.state NOT IN ('PAID', 'PARTIALLY_REFUNDED', 'REFUNDED'))
--       OR (p.method = 'COD' AND p.state NOT IN ('PENDING', 'PAID', 'PARTIALLY_REFUNDED', 'REFUNDED'))
--       OR NOT EXISTS (
--         SELECT 1 FROM inventory_reservations r
--         WHERE r.order_item_id = oi.id AND r.state = 'CONSUMED'
--       ));
--
-- 4.10 CANCELLED_QUANTITY_DRIFT [NEVER AUTO-FIX]
--   SELECT oi.id, oi.cancelled_quantity,
--          COALESCE(SUM(c.quantity), 0) AS recorded_cancelled
--   FROM order_items oi
--   LEFT JOIN order_item_cancellations c ON c.order_item_id = oi.id
--   GROUP BY oi.id, oi.cancelled_quantity
--   HAVING oi.cancelled_quantity <> COALESCE(SUM(c.quantity), 0);
--
-- 4.11 DANGLING_PROVIDER_CLAIM [NEVER AUTO-FIX]
--   SELECT p.id, p.provider_claim_kind, p.provider_claim_id
--   FROM payments p
--   WHERE p.provider_claim_kind IS NOT NULL
--     AND ((p.provider_claim_kind = 'REFUND' AND NOT EXISTS (
--            SELECT 1 FROM refunds r
--            WHERE r.id = p.provider_claim_id AND r.payment_id = p.id
--              AND r.state IN ('SUBMITTING', 'UNKNOWN', 'ACCEPTED')))
--       OR (p.provider_claim_kind = 'VOID' AND NOT EXISTS (
--            SELECT 1 FROM voids v
--            WHERE v.id = p.provider_claim_id AND v.payment_id = p.id
--              AND v.state IN ('SUBMITTING', 'UNKNOWN', 'ACCEPTED'))));
--
-- 4.12 ORPHAN_PROVIDER_PARENT [NEVER AUTO-FIX — wait past grace]
--   SELECT pt.id, pt.provider, pt.provider_transaction_id, pt.parent_provider_transaction_id
--   FROM provider_transactions pt
--   WHERE pt.parent_provider_transaction_id IS NOT NULL
--     AND pt.first_seen_at < now() - interval '15 minutes'
--     AND NOT EXISTS (
--       SELECT 1 FROM provider_transactions parent
--       WHERE parent.provider = pt.provider
--         AND parent.provider_transaction_id = pt.parent_provider_transaction_id
--     );
--
-- 4.13 OVERDUE_UNREDACTED_WEBHOOK_PAYLOAD [AUTO-REPAIRABLE via retention job + P1 alert]
--   SELECT id, status, raw_scrub_due_at, hard_retention_expires_at
--   FROM webhook_inbox
--   WHERE signature_valid
--     AND raw_body IS NOT NULL
--     AND hard_retention_expires_at < now() - interval '24 hours';
--
-- 4.14 STUCK_PROCESSING_INBOX [AUTO-REPAIRABLE via inbox lease recovery]
--   SELECT id FROM webhook_inbox
--   WHERE status = 'PROCESSING' AND lease_expires_at < now() - interval '5 minutes';
--
-- 4.15 STALE_INITIATING_ATTEMPT [AUTO-REPAIRABLE -> UNKNOWN via attempt reconciler]
--   SELECT id FROM payment_attempts WHERE state = 'INITIATING' AND lease_expires_at < now();
--
-- 4.16 REFUNDED_UNSHIPPED_ORDER [NEVER AUTO-FIX — explicit cancellation decision]
--   SELECT p.id FROM payments p
--   JOIN orders o ON o.id = p.order_id
--   WHERE p.state = 'REFUNDED' AND o.status = 'ACTIVE'
--     AND EXISTS (
--       SELECT 1 FROM order_items oi
--       WHERE oi.order_id = o.id
--         AND oi.quantity > oi.cancelled_quantity
--         AND oi.status NOT IN ('SHIPPED', 'DELIVERED')
--     );
--
-- 4.17 LEGACY_PRECONSUMED_MISMATCH [NEVER AUTO-FIX]
--   SELECT r.id FROM inventory_reservations r
--   WHERE r.preconsumed_legacy AND r.state <> 'CONSUMED';
--
-- 4.18 EXTENDED_RESERVATION_HOLD [NEVER AUTO-FIX — escalate for Inquiry/closure]
--     ACTIVE reservations past local expired_at that remain inventory-protecting
--     under Revision 1.2 Option 2 because an active blocking attempt exists
--     beyond EXTENDED_HOLD_ESCALATION_HOURS (proposed 2 hours).
--   SELECT r.id AS reservation_id, p.id AS payment_id, pa.id AS attempt_id,
--          pa.state AS attempt_state, pa.provider_payability, r.expired_at
--   FROM inventory_reservations r
--   JOIN order_items oi ON oi.id = r.order_item_id
--   JOIN payments p ON p.order_id = oi.order_id
--   JOIN payment_attempts pa ON pa.payment_id = p.id
--     AND pa.state IN ('CREATED','INITIATING','OPEN','OPEN_UNRECOVERABLE','UNKNOWN','AUTHORIZED')
--   WHERE r.state = 'ACTIVE'
--     AND r.expired_at <= now() - interval '2 hours';
--
-- 4.19 NEGATIVE_AVAILABLE_STOCK [NEVER AUTO-FIX — P1 invariant alert]
--     Uses the canonical Revision 1.2 Option 2 Available formula:
--     Available = OnHand - Reserved - Allocated, where Reserved includes both
--     unexpired ACTIVE holds AND expired ACTIVE holds protected by an active
--     blocking attempt.
--   SELECT pr.id AS product_id, pr.quantity AS on_hand,
--          COALESCE(res.reserved_qty, 0) AS reserved_qty,
--          COALESCE(res.allocated_qty, 0) AS allocated_qty,
--          pr.quantity - COALESCE(res.reserved_qty, 0) - COALESCE(res.allocated_qty, 0) AS available_qty
--   FROM products pr
--   LEFT JOIN (
--     SELECT oi.product_id,
--            SUM(r.quantity) FILTER (
--              WHERE r.state = 'ACTIVE' AND (
--                r.expired_at > now()
--                OR EXISTS (
--                  SELECT 1 FROM payment_attempts pa
--                  JOIN payments p ON p.id = pa.payment_id
--                  WHERE p.order_id = oi.order_id
--                    AND pa.state IN ('CREATED','INITIATING','OPEN','OPEN_UNRECOVERABLE','UNKNOWN','AUTHORIZED')
--                )
--              )
--            ) AS reserved_qty,
--            SUM(r.quantity) FILTER (WHERE r.state = 'ALLOCATED') AS allocated_qty
--     FROM inventory_reservations r
--     JOIN order_items oi ON oi.id = r.order_item_id
--     WHERE r.state IN ('ACTIVE', 'ALLOCATED')
--     GROUP BY oi.product_id
--   ) res ON res.product_id = pr.id
--   WHERE pr.quantity - COALESCE(res.reserved_qty, 0) - COALESCE(res.allocated_qty, 0) < 0;

-- =====================================================================
-- END OF DRAFT DDL. No statement in this file has been executed.
-- =====================================================================
