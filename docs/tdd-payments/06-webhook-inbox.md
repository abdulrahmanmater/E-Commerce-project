# 10. Webhook Inbox Processing Pipeline

## 10.1 Goals, trust boundary, and non-goals

**Goals:** durably store only bounded, authenticated evidence; reject invalid deliveries safely; correlate only by HMAC-authenticated fields matched to persisted provider references; never redirect money via unsigned hints; preserve verified-but-unprocessable events for reconciliation; tolerate duplicates/out-of-order/retries; respond fast.

**Trust boundary:**

- **Trusted for financial mutation:** fields covered by Paymob's documented HMAC list (`amount_cents`, `created_at`, `currency`, `error_occured`, `has_parent_transaction`, `id`, `integration_id`, `is_3d_secure`, `is_auth`, `is_capture`, `is_refunded`, `is_standalone_payment`, `is_voided`, `order.id`, `owner`, `pending`, `source_data.*`, `success`) after valid HMAC, plus locally persisted provider references from authenticated initiation/inquiry (`payment_attempts.provider_intention_id`, `.provider_intention_order_id`, `provider_transactions.provider_transaction_id`). **Signed `obj.order.id` must equal the locally stored `payment_attempts.provider_intention_order_id`.** Signed transaction `id` is used only after match to the attempt/payment; signed amount, currency and integration id must match config/attempt/payment. **Important HMAC limitation (Rev 1.1):** `parent_transaction`, `is_refund`, `is_void`, `refunded_amount_cents`, and `is_live` are **NOT** in Paymob's documented 20-field HMAC list; they are advisory/unauthenticated until cross-checked against trusted authenticated Inquiry API responses (or matched to a locally persisted child ID returned by Paymob's API).
- **Never trusted for mutation:** unsigned fields including `merchant_order_id`, `payment_key_claims`, `next_payment_intention`, `order` hints outside signed `obj.order.id`, email/phone, and any provider body not covered by HMAC. They may be stored/indexed only as `hint_*` investigation fields and can never select an attempt/payment, set capture evidence, or alter counters. Altered unsigned hints on an otherwise valid signature must not redirect a payment (mandatory test).
- **Supported callback:** only `TRANSACTION` processed POST callbacks to `/payments/paymob/webhook`; transaction response (GET redirect) is not used for state; card-token callbacks rejected as unsupported (no state).

**Non-goals:** reliance on callbacks as the only truth (inquiry/reconciliation is mandatory fallback), guaranteed provider retries, or synchronous business processing.

## 10.2 End-to-end lifecycle

```mermaid
sequenceDiagram
  autonumber
  participant P as Paymob
  participant API as Webhook route/controller
  participant DB as PostgreSQL inbox
  participant W as Webhook worker
  participant DOM as Domain transaction
  participant RC as Reconciliation

  P->>API: POST /payments/paymob/webhook?hmac=...
  API->>API: rate limit; enforce 1 MiB streamed body; parse bounded JSON
  API->>API: verify HMAC fail-closed over exact documented fields
  alt DB unavailable
    API-->>P: 503 (not acknowledged)
  else invalid signature / malformed / over limit
    API->>DB: insert metadata-only rejected row (hash, reason, size, no raw/payload) OR log 413
    API-->>P: 401 / 400 / 413 / 429
  else valid signature
    API->>DB: INSERT inbox (raw body, hash, valid=true, PENDING) ON CONFLICT hash
    API-->>P: 200 {"received":true}
  end

  loop worker claim
    W->>DB: claim PENDING/RETRY with SKIP LOCKED + lease (60s)
    W->>DOM: lock inbox -> orders -> payments -> attempts -> items -> reservations -> products -> provider_transactions -> refunds/voids -> cases
    alt trusted evidence applied / duplicate
      DOM->>DB: update provider txn + domain + inbox DONE; COMMIT
    else transient error
      DOM->>DB: ROLLBACK; RETRY with backoff; DEAD_LETTER + case at max
    else verified anomaly/unprocessable
      DOM->>DB: store verified facts/quarantine + case/outcome; COMMIT (never silently drop)
    end
  end
  RC->>DB: detect stuck leases/missed callbacks/unknown attempts/refunds/voids
```

## 10.3 HTTP ingest contract, limits, and storage

1. **Body capture and size:** dedicated `express.raw` route; hard maximum **1 MiB**. Check `Content-Length` early and enforce a streaming byte counter; over limit → `413`, stop reading/buffering, no inbox row, metadata-only log (length, source bucket). Request line/header limits and server request/header timeouts bound resource use. JSON parse is limited to this route/body; `JSON.parse` depth token bounded by size; require top-level object with `type === "TRANSACTION"` and `obj` object.
2. **Rate limiting and flood protection:** reverse-proxy/edge per-IP and global rate limits are recommended; app-level fallback token buckets (defaults: 60 POST/min/source bucket, 300/min/global per instance; configurable) return `429 Retry-After` before parsing/DB write; repeated rate-limit hits emit volume metrics. Legitimate callbacks remain recoverable through Paymob retry/inquiry/reconciler even if a 429 occurs. A separate DB-backed per-minute global failure budget (or edge limiter) is required if multiple instances make in-process limits insufficient; documented as an operational prerequisite.
3. **HMAC verification:** single query string `hmac`, strict 128 hex chars, SHA-512 over the exact documented 20-field ordered concatenation (§8.5), constant-time compare; missing/multiple/invalid → `401`. Fail closed on missing/empty secret or malformed input fields. No raw signature stored (store `hmac_key_version` and validity).
4. **Rejected deliveries (metadata only):** invalid-signature and malformed deliveries are stored **without raw body or parsed payload** — only provider, `body_sha256` (32 bytes), `body_bytes`, `delivery_hash`, `signature_valid=false`, `validation_error` short code, `received_at`, optional coarse source/network bucket, and key version. This limits storage abuse and PII. Retention: rejected metadata default **30 days** (configurable), separate from verified payload retention. `401`/`400` responses are terminal for that delivery; no processing path can select rejected rows (`CHECK` + worker filter).
5. **Verified deliveries — two-stage retention & redaction (Rev 1.1):** raw body (≤1 MiB) and parsed JSON persisted temporarily for active processing/retry. `delivery_hash = sha256(rawBody || 0x1f || hmac_present_flag || received_hmac_string)`; unique `(provider, delivery_hash)`. Exact duplicate returns the stored class status (`200` for verified, `401`/`400` metadata replay) and never creates a row or alters state.
   - **Stage 1 (Active processing, until `DONE`):** `raw_body` and `payload` retained temporarily (never in list APIs or logs). On `DONE` for clean outcomes (`APPLIED`/`NOOP_DUPLICATE`/`NOOP_STALE`/`PENDING_RECORDED`), schedule `raw_scrub_due_at = now() + WEBHOOK_RAW_RETENTION_DAYS` (proposed default **30 days**, tightened from Rev 1's 180 days; **`REQUIRES BUSINESS DECISION`**). For `DEAD_LETTER`/open-case rows, defer scrub while case is open — **up to a strict hard cap** `hard_retention_expires_at = received_at + WEBHOOK_HARD_MAX_RAW_DAYS` (proposed default **90 days**; legal decision) so forgotten open cases never retain sensitive payloads indefinitely.
   - **Stage 2 (Redaction / Archive):** Retention job atomically writes allowlisted non-sensitive `archived_summary` JSONB, sets `raw_body = NULL`, `payload = NULL`, and stamps `raw_redacted_at = now()`. Financial auditability survives via `provider_transactions.verified_evidence`, `capture_evidence_snapshot`, `evidence_hash`, `delivery_hash`, `payment_events`, and `reconciliation_cases`.
   - **Explicit sensitive-field denylist (never kept in `archived_summary`, `provider_transactions.verified_evidence`, `legacy_snapshot`, logs, or snapshots):** payment tokens (`token`, `card_token`, `payment_token`, `client_secret`, `auth_token`, `api_key`, `secret`); full PAN/card data (`source_data.pan` truncated strictly to optional 4-digit `panLast4`, no BIN/CVV/expiry/holder name); customer contact/identity PII (`email`, `phone`, `phone_number`, `mobile`, `first_name`, `last_name`, `full_name`, `national_id`); billing & shipping (`billing_data`, `shipping_data`, `address`, `street`, `apartment`, `building`, `floor`, `city`, `postal_code`, `country`); redirect/callback URLs with credentials or tokens (`redirection_url`, `redirect_url`, `notification_url`, `iframe_url`, `payment_url` — strip query/fragment or omit); auth headers/raw `hmac`/signatures/cookies.
   - **`provider_transactions` stores NO raw JSONB:** replaces `raw` with explicit Zod-validated allowlist `verified_evidence JSONB NOT NULL` plus immutable `capture_evidence_snapshot JSONB` (see §13.2 / `draft-ddl.sql`).
6. **Hints:** extraction of `merchant_order_id`, `payment_key_claims.next_payment_intention`, `provider_transaction_id` from raw for inbox **hint** columns only. Never used to choose/mutate payment/attempt/refund. Processing re-derives trusted IDs only after verification.
7. **Response matrix:**

| Case | Persisted | HTTP | Inbox status |
|---|---|---|---|
| Valid signature, new payload | Raw+payload+PENDING | `200 {"received":true}` | `PENDING` |
| Exact duplicate of stored delivery | No new row | Stored class (`200`/`401`/`400`) | existing |
| Valid signature, unknown/mismatch/anomaly | Raw+payload | `200` (stops retries; durable case) | processed → `DONE`/case outcome |
| Missing/invalid signature | Metadata only | `401` | `REJECTED_SIGNATURE` |
| Malformed JSON/envelope ≤ limit | Metadata only | `400` | `REJECTED_MALFORMED` |
| Body > 1 MiB | No | `413` | — |
| Rate limited | No | `429` | — |
| DB unavailable on insert | No | `503` | — |

`200` for verified-but-unprocessable is intentional: HMAC proves origin, retries cannot fix local mapping, and the durable row/case remains visible. Invalid HMAC never enters the worker and can never cause a financial transition. A verified event whose prerequisite is missing is parked `RETRY` (not `DONE`) or committed with `NEEDS_RECONCILIATION` + case; it is never deleted. `webhook_inbox.outcome` values `APPLIED`, `NOOP_DUPLICATE`, `NOOP_STALE`, `PENDING_RECORDED`, `UNMATCHED`, `NEEDS_RECONCILIATION`, `REJECTED_INVALID_SIGNATURE`, `REJECTED_MALFORMED` are persisted for audit/reconciliation (rejected rows use rejected outcome and `REJECTED_*` status).

## 10.4 Verified processing and correlation

1. **Signed verification first:** only after `signature_valid=true` does the worker classify transaction kind and extract correlation. `obj.order.id` is the signed Paymob order id. Lookup order:
   - If `obj.id` matches an existing `provider_transactions(provider, provider_transaction_id)` row, use its persisted `payment_id`/`attempt_id` (repeat callback for already mapped transaction — still validate signed fields).
   - Else find exactly one `payment_attempts` row with `provider='PAYMOB' AND provider_intention_order_id = signed obj.order.id` (unique index). Multiple legacy/duplicate matches are impossible under the index; any data anomaly/collision creates `UNMATCHED_WEBHOOK`/`LEGACY_DATA_ANOMALY` and does not mutate.
   - Else **no local match** → quarantine transaction (no payment link) + `UNMATCHED_WEBHOOK` case, inbox `DONE`/`UNMATCHED`; never use unsigned hints to pick a payment.
2. **Validation before apply:** signed `integration_id` must equal the configured integration; `is_live` is unsigned advisory metadata only (never used to apply or block capture); currency matches; for PAYMENT, signed amount must equal the correlated attempt's `amount_cents` (and, for normal capture before closure, the payment's current `due_cents`; original `amount_cents` may exceed `due_cents` after unpaid partial cancellation); for CAPTURE, source authorization/capture amount; for REFUND/VOID children, remaining amount. Mismatch: mirror row as quarantine where possible, create `AMOUNT_MISMATCH`/`CURRENCY_MISMATCH`/`INTEGRATION_MISMATCH`, **do not capture/mark paid**; inbox `DONE`/`NEEDS_RECONCILIATION`. A verified success with mismatched amount is stored but never applied to counters.
3. **Capture evidence predicate (v1 Immediate Capture Only, Rev 1.1):** a PAYMENT transaction is applied as standalone capture **only when ALL** HMAC-signed conditions are true:
   - signed `success = true`, `pending = false`, `error_occured = false`;
   - signed **`is_standalone_payment = true`** AND signed **`has_parent_transaction = false`**;
   - signed `is_auth = false`, `is_capture = false`, `is_voided = false`, `is_refunded = false`;
   - signed `order.id` equals the matching attempt's persisted `provider_intention_order_id`, signed `id` is positive integer, signed amount exactly equals the correlated attempt's `amount_cents` (for normal capture also current `due_cents`), signed currency and integration match configured/persisted references (advisory `is_live` is not evidence);
   - configured Paymob integration is verified in sandbox as **Immediate Capture Only** (no auth/cap mode), and sandbox fixture **`E17`** confirms this exact signed field pattern (Paymob docs define these flags individually but do not guarantee exact combinations across every method/integration — **`REQUIRES SANDBOX VERIFICATION`**).
   - `captured_amount`, `is_captured`, `is_settled`, and HTTP success are **not** capture evidence because they are not in the HMAC list or not sufficient.
   - **Non-matching / unsupported / ambiguous flag combinations (fail closed into reconciliation, NEVER applied as standalone capture):**
     - `has_parent_transaction = true` (any child transaction): never satisfies `IMMEDIATE_CAPTURE_V1`; routed to capture-child (`is_capture=true` → `CAPTURE_EVENT_UNEXPECTED`/`PARTIAL_CAPTURE_UNSUPPORTED`/`CAPTURE_FAILED_OBSERVED`), refund/void child correlation (§10.4.5), or quarantined `UNKNOWN` + `UNCLASSIFIED_TRANSACTION_EVENT`.
     - `is_standalone_payment = false` (even when `has_parent_transaction = false`): quarantined + `UNSUPPORTED_CAPTURE_FLAGS` case.
     - Missing/`null` `is_standalone_payment`, `has_parent_transaction`, `is_auth`, `is_capture`, `is_voided`, or `is_refunded`: fails closed + `UNSUPPORTED_CAPTURE_FLAGS` case.
     - Unseen transaction arriving already `is_voided = true` or `is_refunded = true`: never marks `PAID`; quarantined + `UNSUPPORTED_CAPTURE_FLAGS` (or `EXTERNAL_VOID_OBSERVED` / `EXTERNAL_REFUND_OBSERVED`).
     - Already-applied capture receiving a later parent update flipping `is_refunded = true` or `is_voided = true`: enters monotonic mirror + refund/void verification flow (§10.4.5); immutable `capture_evidence_snapshot` preserves original capture-time flags so SQL CHECK remains satisfied!
   - The matching transaction stores `capture_evidence = 'IMMEDIATE_CAPTURE_V1'` and freezes `capture_evidence_snapshot`. If payment already has an applied capture, store with `applied_as_capture = false` and raise `DUPLICATE_CAPTURE`.
4. **Authorization-only:** signed `is_auth = true` with success is recorded as `AUTHORIZATION` transaction, attempt/payment `AUTHORIZED`, **`open_authorized_cents = due_cents`** (= attempt amount; normally original amount), `captured_cents = 0`, case `AUTHORIZATION_ONLY_OBSERVED`; never PAID or allocated in v1 (see §6.1).
5. **Other kinds & Refund/Void Callback Correlation (Rev 1.1):**
   - `is_capture = true` child (auth/cap) or partial capture → store `CAPTURE`, no applied capture/PAID in v1, case `CAPTURE_EVENT_UNEXPECTED`/`PARTIAL_CAPTURE_UNSUPPORTED`; failed capture evidence creates `CAPTURE_FAILED_OBSERVED` and escalates without state change.
   - **Refund/void callback correlation (never complete from parent aggregate flag alone!):**
     1. **Direct child ID match (strongest):** HMAC-signed child `obj.id` matches persisted `refunds.provider_refund_transaction_id` (or `voids.provider_void_transaction_id`) on the same `payment_id` (and matching parent if known). Conflicting parent/payment → `PROVIDER_REFERENCE_CONFLICT`, no completion.
     2. **Unlinked child callback (`has_parent_transaction = true`, unknown `obj.id`):** Upsert child in `provider_transactions` and schedule **trusted Inquiry API** check (outside tx) to verify non-HMAC fields (`kind`, `parent_transaction`, `amount_cents`, `success`, `pending`, `error_occured`). Auto-link to a local `UNKNOWN`/`ACCEPTED` refund/void **ONLY** if ALL hold: (a) local op holds the payment's single provider claim with `provider_*_transaction_id IS NULL`, (b) inquiry confirms `kind`, `parent_transaction === source.provider_transaction_id`, exact `amount_cents`, `success=true, pending=false, error_occured=false`, (c) `provider_created_at >= submitted_at - 5 min`, (d) cumulative parent `refunded_amount_cents` equals `prior_confirmed + local.amount_cents` (zero unexplained delta). Otherwise → **DO NOT auto-attribute**; raise `REFUND_CORRELATION_AMBIGUOUS` or `EXTERNAL_REFUND_OBSERVED`/`EXTERNAL_VOID_OBSERVED`!
     3. **Parent-only callback (`is_refunded = true` / `is_voided = true` on parent `id`):** Updates current mirror flags (preserving immutable `capture_evidence_snapshot`), triggers Inquiry check, and **NEVER completes a local refund or void by itself**. Unexpected change raises `EXTERNAL_REFUND_OBSERVED` / `EXTERNAL_VOID_OBSERVED`.
     4. **External dashboard refunds/voids:** Never fabricate a local admin request row; store child/parent fact in `provider_transactions` + raise `EXTERNAL_REFUND_OBSERVED` / `EXTERNAL_VOID_OBSERVED` for audited admin reconciliation.
     5. **Delayed callback on terminal `FAILED` refund/void:** Never silently reopen `FAILED → SUCCEEDED`; raise `REFUND_CORRELATION_AMBIGUOUS` / `UNCLASSIFIED_TRANSACTION_EVENT`.
   - Pending callbacks record allowlisted snapshot, no financial change.
6. **Monotonic mirror (allowlisted `verified_evidence`, NO raw JSONB):** upsert by `(provider, provider_transaction_id)`; repeat snapshots merge `success` sticky, `pending` false sticky once final, OR flags (`is_refunded`, `is_voided`), `GREATEST` cumulative amounts, update allowlisted `verified_evidence` (never overwriting immutable `capture_evidence_snapshot` once `applied_as_capture = true`). Contradictory repeat on applied capture keeps monotonic flags, appends bounded conflict summary to `verified_evidence.conflictingObservations`, and raises `UNCLASSIFIED_TRANSACTION_EVENT`.
7. **Old/terminal attempts:** signed `order.id` may match an old terminal attempt (`FAILED`/`EXPIRED`/`CANCELLED`) or an `OPEN_UNRECOVERABLE` attempt or an attempt whose payment is closed/expired/cancelled. If payment has no applied capture, apply one late capture under payment lock using the correlated attempt's `amount_cents`: set `due_cents = captured_cents = attempt.amount_cents` and **`open_authorized_cents = 0`** (restoring any earlier unpaid-cancellation reduction to actual collected obligation; never creating an authorization balance), create `LATE_CAPTURE_AFTER_EXPIRE`/`PAID_CANCELLED_ORDER` as applicable, close any newer active attempt locally (`CANCELLED`), and never reopen the old attempt. For a `CANCELLED` order create an `AWAITING_APPROVAL` system-generated refund obligation (`created_by_type='SYSTEM'`, `requested_by_user_id=NULL`, `source_event_id=...`) for the full captured amount; for a still-ACTIVE order with cancelled quantities create a system refund obligation for the cancelled value and allocate only remaining live quantities (all-or-nothing, `STOCK_SHORTFALL` case otherwise). If payment already captured, store duplicate unapplied + `DUPLICATE_CAPTURE`. If a new capture occurs while a newer active attempt remains, closing it locally cannot cancel Paymob checkout; monitor for later duplicate success (`DUPLICATE_CAPTURE` case).
8. **Apply locks/order:** inbox (fenced) → orders → payments → payment_attempts → order_items → inventory_reservations → products (allocation/restock only) → provider_transactions → refunds → refund_items → voids → reconciliation_cases → payment_events. All transitions use expected-state guards, counters/events same transaction, inbox outcome/status committed atomically.
9. **Failure handling:** validation anomalies with real verified evidence commit as cases/no-ops; unexpected DB errors roll back business tx, short Tx records `RETRY` with exponential backoff (5 m base, 6 h cap, jitter) and sanitized error; after max 8 attempts `DEAD_LETTER` + case + alert. Lease recovery requeues expired `PROCESSING`; fencing check prevents stale worker applying.

## 10.5 Required correlation and safety rules (summary)

- Never correlate an incoming mutation on unsigned `merchant_order_id`, `next_payment_intention`, or `payment_key_claims`; altering them cannot change target or capture.
- Provider order id must be persisted at initiation (`intention_order_id`/documented `order_id`) and/or recovered by trusted inquiry; missing local order id → no automatic capture, case.
- Signed transaction id repetition is idempotent; two distinct successful transactions for one payment → one applied capture, one stored duplicate + case.
- Verification failure (signature, signed amount, currency, integration, missing/mismatched persisted reference) never changes money; unsigned `is_live` is not evidence. Verified-but-unprocessable stays durable and operator-visible.

## Revision 1.2 Finding 4 � Late Webhooks for Legacy Payments
Never fabricate historical callback payloads, signatures, HMAC verification, or provider evidence. Never trust unsigned hints to associate an event with a legacy payment. If a late event can be uniquely correlated using authenticated provider evidence, process it without rewriting legacy provenance. If correlation cannot be established, preserve the event, prevent automatic payment mutation, and route to reconciliation/manual review. Duplicate/idempotent event handling must not treat legacy history as verified live evidence.

