# 16. Background Jobs and Multi-Instance Coordination

## 16.1 Runtime model

All durable state and coordination live in PostgreSQL. No Redis, message broker or external scheduler is introduced. Each API process may run workers (`PAYMENTS_WORKERS_ENABLED`; default true in production, false in tests) or workers run as a separate process using the same code. Every loop is safe when several instances run concurrently.

- **Timers:** each job uses a self-rescheduling `setTimeout` with an in-process `running` flag (a slow run never overlaps itself in one process). Intervals come from configuration with sane defaults.
- **Clocks:** leases, TTLs, backoff due times and "now" comparisons always use PostgreSQL `now()` inside SQL; application server clock skew never affects ownership. Backoff delays are computed from attempt numbers and jitter, then added to DB `now()`.
- **Queue claiming:** row-level `FOR UPDATE SKIP LOCKED` with committed claim + lease + `attempt_count` increment, only for inbox/leased job claims. Business processing uses ordered row locks (§14), never `SKIP LOCKED` on parent aggregates.
- **Singleton sweeps:** session-level `pg_try_advisory_lock(hashtext('ecom:payments'), hashtext('<job>'))` on a dedicated `pg` client acquired before any query and released in `finally`; a dropped connection frees it. Advisory keys come from a static registry. Workers still use row claims/state guards, so a missed or duplicated sweep cannot double-apply effects. Advisory locks are held outside business transactions and no business transaction waits for an advisory lock (no deadlock cycle).
- **Graceful shutdown:** on `SIGTERM`/`SIGINT`, stop timers, stop claiming new work, await the in-flight transaction or provider call up to 15 s, then release the dedicated client and pool. A killed process loses only its lease; database work rolls back; provider ambiguity stays `UNKNOWN` per §7 and §11.
- **Connection budget:** worker pools are separate and small (`max = 2–4` per instance); the API pool is not starved. Loops back off on DB errors.

## 16.2 Durable claim protocol (inbox, attempts, refunds, voids)

Example inbox claim (committed before processing so `attempt_count` and lease are durable):

```sql
-- Tx1: claim one delivery (inbox is first in the lock hierarchy, so SKIP LOCKED is safe here)
UPDATE webhook_inbox
SET status = 'PROCESSING', leased_by = $1, lease_expires_at = now() + interval '60 seconds',
    processing_started_at = now(), attempt_count = attempt_count + 1, updated_at = now()
WHERE id = (
  SELECT id FROM webhook_inbox
  WHERE status IN ('PENDING','RETRY') AND signature_valid AND raw_body IS NOT NULL
    AND next_attempt_at <= now()
  ORDER BY next_attempt_at, id
  LIMIT 1
  FOR UPDATE SKIP LOCKED
)
RETURNING *;
```

- **Tx2 (business apply):** lock the claimed inbox row first (`FOR UPDATE`), verify `status='PROCESSING' AND leased_by=$worker AND lease_expires_at > now()`. If the lease was reclaimed while the worker was stalled, abort without applying (fencing). Then lock `orders → payments → ...` (§14), apply verified rules in §10.4, write `payment_events`, set inbox `DONE`/outcome in the same transaction, commit. Rejected rows (`REJECTED_*`, `signature_valid=false`) can never be selected because the claim filter, status predicates and constraints exclude them.
- **Failure recording (Tx3):** if Tx2 throws, roll back, then in a short transaction lock the inbox row and verify lease ownership (`status='PROCESSING' AND leased_by=$worker`; if lost, no-op); set `RETRY` with `next_attempt_at = now() + backoff` and sanitized `last_error` (≤2000 chars), clearing lease fields; or set `DEAD_LETTER` (clearing lease fields) when `attempt_count >= MAX_INBOX_ATTEMPTS`; insert/upsert `INBOX_DEAD_LETTER` case and alert. Business anomalies (amount/integration/currency mismatch, duplicate capture, unmatched, unsupported auth/capture) are not failures: they commit as mirror rows/outcomes/cases in Tx2.
- **Lease recovery:** a sweep resets expired `PROCESSING` leases (`lease_expires_at < now()`) to `RETRY` or `DEAD_LETTER` at max attempts, clearing lease fields. Lease 60 s is far above the 5 s statement timeout, so expiry implies a dead/disconnected worker.
- **Attempt claim:** the initiation flow commits `CREATED → INITIATING` with a 30 s lease before provider I/O. If a worker crashes, the attempt reconciler finds `INITIATING` with `lease_expires_at < now()` and moves it to `UNKNOWN` (clearing lease), never re-calls the provider.
- **Refund/void claim (shared provider slot):** select candidate ids without locks, then in one transaction lock `orders → payments → provider_transactions → refunds/voids`, re-check `state IN ('REQUESTED')` (manual cash is never submitted), verify `payments.provider_claim_kind/id IS NULL`, set `SUBMITTING`, lease, `submitted_at`, `attempt_count + 1`, and `payments.provider_claim_kind/id` in the same transaction; commit **before** the provider call. Two workers cannot both claim because the second waits on `payments`, sees the claim and/or the partial unique index. `UNKNOWN`/`ACCEPTED` retain the lease-free reservation and claim until reconciled or terminal. A manual-cash refund never takes the provider claim.
- **Void claim:** same transaction/lock order, separate table/state/evidence/events; one in-flight claim per payment across both refunds and voids enforced by `payments.provider_claim_kind/id` plus partial unique indexes.

## 16.3 Job catalogue

| Job | Default cadence / batch | Work and safety |
|---|---|---|
| Webhook processor | continuous; up to 10 concurrent deliveries per instance; poll 500 ms (optional `LISTEN/NOTIFY` wake-up is an optimisation only) | Claim/apply verified inbox rows only; no provider calls; signed correlation/validation/apply or durable case |
| Inbox lease recovery | every 30 s, batch 100 | Requeue expired `PROCESSING` leases; dead-letter at max attempts with case; never touches rejected rows |
| Attempt reconciler | every 30 s, batch 20, ≤ 5 inquiries per run | `INITIATING` with expired lease → `UNKNOWN`; stale unclaimed `CREATED` older than claim window → `CANCELLED` locally; inquiry for `UNKNOWN`, aged `OPEN`, and `OPEN_UNRECOVERABLE`. If inquiry confirms intention exists without recoverable secret → `UNKNOWN → OPEN_UNRECOVERABLE` + `UNRECOVERABLE_ATTEMPT_SECRET` (never `OPEN`); persist recovered provider ids only on unique match; apply verified capture/authorization evidence through the same domain guards; resolve `UNKNOWN`/`OPEN_UNRECOVERABLE → FAILED/EXPIRED` only after provider expiry horizon + grace plus inquiry/evidence; never calls intention creation again |
| Expiry sweeper | every 60 s, batch 100 | Expire unpaid CARD reservation/payment only when no `CREATED/INITIATING/OPEN/OPEN_UNRECOVERABLE/UNKNOWN/AUTHORIZED` attempt exists and window elapsed; for `OPEN`/`OPEN_UNRECOVERABLE` past provider expiry require inquiry evidence before closing and releasing; cancel unaccepted COD quantities after `COD_RESERVATION_TTL` through the cancellation service; **never** expires/releases `ALLOCATED`, paid or `CONSUMED` reservations |
| Refund worker | continuous; poll 500 ms | Claim `REQUESTED` PAYMOB refund (never `AWAITING_APPROVAL` — human approval required for all `SYSTEM` obligations!) taking the shared payment claim, call provider refund outside transaction, persist `ACCEPTED`/`UNKNOWN`/`FAILED` (never `SUCCEEDED` on HTTP 2xx alone), apply verified completion only through evidence path; handles manual cash only via admin API, never submits it |
| Void worker | continuous; poll 500 ms, shares provider mutation limiter with Refund worker | Claim `REQUESTED` void with shared payment claim, call provider void outside transaction, persist `ACCEPTED`/`UNKNOWN`/`FAILED`; completion only on `PAYMOB_VERIFIED_VOID` with child txn mirror link; never sends partial void |
| Refund/Void reconciler | every 30 s, batch 20, ≤ 5 inquiries per run | Reclaim stale `SUBMITTING` → `UNKNOWN`; query provider for `UNKNOWN`/`ACCEPTED`; apply positive evidence only (never parent aggregate flag alone); raise `REFUND_UNKNOWN_AGING`, `VOID_UNKNOWN_AGING`, `REFUND_AMOUNT_MISMATCH`, `REFUND_CORRELATION_AMBIGUOUS`, `EXTERNAL_REFUND_OBSERVED`, `EXTERNAL_VOID_OBSERVED`; never resubmits a mutation |
| Fulfillment SLA monitor | every 5 min | Read-only detection of `ALLOCATED` reservations on ACTIVE orders past `FULFILLMENT_SLA_HOURS` (CARD capture or COD acceptance); deduped `FULFILLMENT_OVERDUE` case + admin/seller alert; **never auto-cancels, auto-refunds or auto-releases** paid/COD allocations |
| Shortfall escalation monitor (Rev 1.1) | every 5 min | Scans open `STOCK_SHORTFALL` cases past `resolution_due_at` (`STOCK_SHORTFALL_SLA_HOURS`, proposed 24 h): atomically inserts triggering `payment_events` row + system-generated `AWAITING_APPROVAL` full refund obligation (`created_by_type='SYSTEM'`, `requested_by_user_id=NULL`, `actor_key='system:stock_shortfall:<order_id>:<payment_id>'`), stamps `escalated_at`, emits `CUSTOMER_NOTIFICATION_REQUIRED` event + P1 page. Never auto-executes Paymob refund without human approval. |
| COD collection monitor | every 15 min | Read-only detection of COD orders where all remaining quantities are DELIVERED and payment is PENDING past `COD_COLLECTION_SLA_HOURS`; deduped `COD_COLLECTION_OVERDUE` case + admin alert; payment stays PENDING; stock/reservations untouched |
| Reconciliation detector (drift) | every 5 min, read-only `READ COMMITTED` snapshot | Runs ALL 17 invariant queries in `draft-ddl.sql` §4.1–4.17 (`ORDER_PAYMENT_STATE_MISMATCH`, `ORDER_MISSING_PAYMENT`, `DUPLICATE_AGGREGATE_PAYMENT`, `FINANCIAL_TOTALS_MISMATCH`, `CAPTURE_TOTAL_MISMATCH`, `PAID_WITHOUT_CAPTURE`, `COUNTER_DRIFT`, `REFUND_TOTAL_DRIFT`, `REFUND_OVER_CAPACITY`, `ALLOCATED_WITHOUT_PAYMENT`, `SHIPMENT_WITHOUT_PAYMENT_AUTHORITY`, `CANCELLED_QUANTITY_DRIFT`, `DANGLING_PROVIDER_CLAIM`, `ORPHAN_PROVIDER_PARENT`, `OVERDUE_UNREDACTED_WEBHOOK_PAYLOAD`, stuck leases, `REFUNDED_UNSHIPPED_ORDER`, legacy anomalies). Single ACID tx commits prevent in-flight false positives; financial drifts are **never auto-corrected**. |
| Case escalation monitor | every 1 min | Alerts on open cases past thresholds (financial mismatch/duplicate/late capture/auth-only/void/refund/shortfall immediately; others 24 h) and on queues with no successful run; tracks aging `UNKNOWN`/`OPEN_UNRECOVERABLE` attempts, refunds/voids, and legacy backlog |
| Housekeeping / retention (all payload tables, Rev 1.1) | daily (batched 500, advisory lock, idempotent retry) | (1) `webhook_inbox` rejected metadata > 30 d → DELETE; (2) `webhook_inbox` verified rows past `raw_scrub_due_at` (proposed 30 d after `DONE`) OR past `hard_retention_expires_at` (proposed 90 d hard cap even for open cases!) → atomically write allowlisted `archived_summary`, NULL `raw_body` + `payload`, set `raw_redacted_at`; (3) `payment_attempts` safety sweep clears any leftover `provider_client_secret_enc` on non-`OPEN` / expired rows; (4) verifies `provider_transactions` carries only allowlisted `verified_evidence` (no raw PII); (5) prunes old `job_runs` > 90 d. On job failure: retry next run + alert `OVERDUE_UNREDACTED_WEBHOOK_PAYLOAD` if any verified row remains unredacted > 24 h past hard cap. |

Each run writes a summary row to `job_runs` (low volume) and emits structured completion logs. Batch limits prevent a backlog from monopolising the pool; remaining work is picked up next tick.

## 16.4 Backoff, rate limiting, and failure containment

- Inbox retries: `next_attempt_at = now() + LEAST(interval '6 hours', interval '5 minutes' * 2^(attempt_count-1)) * jitter(0.5–1.5)`; `MAX_INBOX_ATTEMPTS = 8`. Provider rate limiting/5xx increases backoff for inquiry-driven work.
- Adapter enforces minimum intervals between outbound mutations per process and maps `429`/`5xx`/timeouts to ambiguous results; jobs never convert transport failure into a retry of a mutation. No automatic provider refund/void/initiation retry after ambiguity.
- A stuck provider endpoint affects only attempts/refunds/voids for affected payments; webhook ingest and local DB transitions continue. Cases and provider-error metrics alert operators; readiness stays green while provider status is a metric.
- Config kill switches (`PAYMENTS_CARD_INITIATION_ENABLED`, `PAYMENTS_REFUND_SUBMISSION_ENABLED`, `PAYMENTS_VOID_SUBMISSION_ENABLED`, `PAYMENTS_WORKERS_ENABLED`) are deployment-level toggles for maintenance; disabling workers leaves durable work queued; disabling webhook ingest is not supported.

# 17. Observability, Security, and Operational Controls

## 17.1 Structured logging and correlation

- `src/utils/logger.ts` emits one JSON object per line to stdout: `ts, level, service, env, event, requestId, correlationId, orderId, paymentId, attemptId, refundId, voidId, inboxId, caseId, provider, outcome, errorCode, durationMs`. No new dependency required.
- Incoming requests accept/generate a validated `X-Request-Id` (UUID) stored in `res.locals`/AsyncLocalStorage and returned in the response header. The same id is stored as `payment_events.correlation_id` and sent/logged for outbound provider calls (our correlation id, not an assumption Paymob echoes it).
- Webhook logs use `inboxId`, `body_sha256` prefix and `delivery_hash` prefix only; provider callbacks carry no shared trace id, so inbox id is the correlation anchor.
- **Never log or return:** secret keys, HMAC values or computed signatures, client secrets/client_secret, `Authorization` headers, encryption keys, raw provider error bodies, full raw webhook bodies, PANs, customer billing/PII, or raw legacy snapshots containing sensitive fields. Log sanitized error kinds, HTTP status, internal codes and numeric ids/amounts only.
- Log levels: state transitions at `info` (ids/amounts/state names only), retries at `warn`, invariant violations/cases at `error`, expected idempotent no-ops at `debug` or sampled `info`.
- **Authorization failure logs** record actor id where authenticated, route, and reason code only (never token/secret).

## 17.2 Audit trail and metrics

- `payment_events` is the authoritative audit journal for state changes, written in the same transaction as the change with actor/source, before/after states, non-secret amounts, `refund_id`, `void_id`, `attempt_id`, `provider_transaction_pk` and `webhook_inbox_id`. It is append-only (UPDATE/DELETE/TRUNCATE rejected by trigger; production app role is granted `INSERT, SELECT` only). Backups/PITR cover finance tables.
- Admin actions additionally record `actor_user_id`/`actor_key`; resolution cases require actor/time/note. Admin auth failures are logged and counted.

| Signal | Why | Alert threshold (initial) |
|---|---|---|
| Webhook responses by status, invalid-signature rate, rate-limited count, rejected-metadata rate, oversize count, oldest PENDING inbox age, backlog, dead letters | ingest authenticity and worker health | invalid-signature or rejected-rate spike; oldest pending > 2 min; any dead letter |
| Attempts in `UNKNOWN`, aged `INITIATING`/`OPEN`, initiation timeouts/5xx/429, legacy backlog | initiation reliability | any `UNKNOWN` > 30 min or growing; legacy queue not shrinking |
| `LATE_CAPTURE_*`, `PAID_CANCELLED_ORDER`, `DUPLICATE_CAPTURE`, `AUTHORIZATION_ONLY_OBSERVED`, `CAPTURE_FAILED_OBSERVED`, `CAPTURE_EVENT_UNEXPECTED`, `PARTIAL_CAPTURE_UNSUPPORTED`, `STOCK_SHORTFALL`, `AMOUNT_MISMATCH` | money at risk / unsupported observations | any occurrence = P1 page |
| Refund/void `UNKNOWN`/`ACCEPTED`, pending approvals, refund/void errors | return execution | `UNKNOWN` > 30 min; any `REFUND_AMOUNT_MISMATCH`; any `VOID_UNKNOWN_AGING` |
| `FULFILLMENT_OVERDUE`, `COD_COLLECTION_OVERDUE` | delayed fulfilment/cash collection | any open beyond SLA |
| Pending/approved manual cash refunds, cash handover aging | COD cash controls | aging beyond configurable threshold |
| Open cases by type/age; job last-success age; job failures | operational health | cases open > thresholds; any job silent 3× interval |
| Product `price`/`price_cents` mismatch attempts (`23514`), oversell check, invariant failures, DB 5xx/lock timeouts | integrity/capacity | any invariant failure; sustained lock timeouts |
| Payments `PROCESSING` older than reservation/attempt window, orders `AWAITING_PAYMENT` beyond COD TTL | stuck flows | any beyond TTL + grace |

Runbooks delivered with implementation: (1) webhook backlog/dead letter/rejected flood, (2) `UNKNOWN` attempt/legacy intention queue, (3) `UNKNOWN` refund/void, (4) late/duplicate capture and authorization-only case, (5) stock shortfall, (6) fulfillment/COD collection overdue, (7) provider outage/kill switch, (8) HMAC/secret rotation, (9) retention/redaction and PII request.

## 17.3 Security controls

- **Startup configuration validation (fail-fast):** `PAYMOB_BASE_URL` (https, normalised), `PAYMOB_SECRET_KEY` (non-empty), `PAYMOB_HMAC` (non-empty, strict validation; optional `PAYMOB_HMAC_PREVIOUS` for rotation), `PAYMOB_INTEGRATION_ID` (positive integer), `PAYMOB_NOTIFICATION_URL`, `PAYMOB_REDIRECTION_URL` (https), `PAYMOB_LIVE_MODE` (explicit boolean), `PAYMENT_ATTEMPT_SECRET_ENC_KEY` (base64 32 bytes). Missing/invalid values abort startup; an empty HMAC secret would accept forged signatures. Never print values in errors.
- **Secret rotation:** HMAC verification accepts current or previous secret (storing only `hmac_key_version` and validity, never the secret); rotate by deploying previous→current, swapping Paymob config, then dropping previous. `provider_client_secret_enc` uses a versioned envelope (`v1:<iv>:<tag>:<ciphertext>`, AES-256-GCM, AAD = attempt id + payment id); ciphertext is cleared on terminal/auth/expiry and returned only to the authenticated owner's eligible retrieval/replay while `OPEN` and unexpired and stored. Legacy synthetic attempts never carry a secret.
- **Webhook hardening:** dedicated route-specific raw parser with hard 1 MiB streaming limit (`413` before buffering beyond limit, no row); single-string `hmac` query param, strict 128-hex signature, constant-time compare, fail closed; rate limiting per source bucket and global (defaults 60/min/source, 300/min/global, configurable; optional edge limiter recommended), `429 Retry-After` before parsing/DB write; malformed/invalid-signature deliveries store metadata only (`body_sha256`, `body_bytes`, `delivery_hash`, `signature_valid=false`, short `validation_error`, `hmac_key_version`) with **no** `raw_body`, **no** `payload`, **no** raw signature column, excluded from worker by CHECK/status/filter; rejected metadata retention 30 days default. Verified raw/payload retention 30 days post-`DONE` proposed (hard cap 90 days even for open cases; legal decision); redaction writes allowlisted `archived_summary`, clears raw/payload and sets `raw_redacted_at`; open cases/events never purged. Supported payload is only `type="TRANSACTION"` processed POST; response redirect GET and unsupported callback types never mutate state.
- **Authorization:** customer ownership from DB; seller authorization resolved from `products.store_id → stores.seller_profile_id → seller_profiles.user_id` in the same transaction as the mutation; admin guard loads DB user, checks `role='ADMIN'`, `deleted_at IS NULL`, and `token_version` against JWT claim (missing claim rejected for financial/admin endpoints). Ownership failures return `404` to avoid enumeration. All state changes go through services, never raw SQL from admin endpoints. Active-attempt retrieval returns secrets only for the owner and only when `eligibleToPay=true`/`secretAvailable=true`; terminal/superseded/expired attempts retain no secret.
- **Input and data protection:** Zod strict request schemas; provider payload extraction tolerant only for extra fields; amounts parsed from strings into cents with exact `bigint` arithmetic (no floats); pagination/body limits; SQL parameterised; identifiers typed. Raw webhook bodies/legacy snapshots may contain PII and are never in list responses; admin detail access audited. Encryption at rest recommended at DB/volume layer.
- **Retention & redaction matrix (every table containing provider data, Rev 1.1):**

| Table / column | Sensitive data risk | Policy / retention | Job / mechanism |
|---|---|---|---|
| `webhook_inbox` rejected rows | Metadata only (no raw/payload/signature) | **30 days** default → hard DELETE | `retention.job.ts` |
| `webhook_inbox` verified `raw_body`/`payload` | Billing/shipping PII, tokens, full PAN, redirect URLs with query tokens | Temporary only: scrub **30 days** after `DONE` (proposed; legal decision); hard ceiling **90 days** even for open cases → write allowlisted `archived_summary`, NULL `raw_body`/`payload`, set `raw_redacted_at` | `retention.job.ts` + `OVERDUE_UNREDACTED_WEBHOOK_PAYLOAD` P1 alert |
| `provider_transactions.verified_evidence` & `capture_evidence_snapshot` | Zero raw PII (Zod-enforced allowlist: IDs, amounts, currency, flags, optional `panLast4`, `deliveryHashSha256Hex`; NO billing/shipping/tokens/URLs/HMAC) | Statutory financial-record retention (`REQUIRES BUSINESS DECISION`) | Allowlist enforced at write time; no `raw` column |
| `payment_attempts.provider_client_secret_enc` | AES-256-GCM checkout credential | Cleared immediately on exit from `OPEN` (`OPEN_UNRECOVERABLE`, `AUTHORIZED`, terminal) | Transition UPDATE + `retention.job.ts` safety sweep |
| `payment_attempts.legacy_snapshot` / `provider_transactions.legacy_snapshot` | Allowlisted IDs/status/amount/timestamps only (no PII) | Financial record retention | Allowlist enforced during backfill |
| `payment_events.payload`, `reconciliation_cases.details`, `order*_cancellations.response_snapshot` | No raw bodies, secrets, tokens, full PAN, or URL query params | Financial/audit record retention | Allowlist schemas + code review + automated log/snapshot tests |
| `job_runs` | Sanitized operational summaries only | **90 days** default → DELETE | `retention.job.ts` |

  All redaction rules explicitly strip/omit: payment tokens (`token`, `card_token`, `client_secret`, `payment_token`, `auth_token`, `api_key`, `secret`); PAN/card data (beyond optional 4-digit `panLast4`); customer contact/identity (`email`, `phone*`, `mobile`, `first_name`, `last_name`, `full_name`, `national_id`); billing & shipping addresses; redirect/callback URLs with credentials/query strings; auth headers/`hmac`/signatures/cookies. Note: retention jobs are batched (`LIMIT 500`), idempotent, advisory-locked, and failure NEVER blocks live payment traffic (retries next run + alerts on overdue unredacted rows).
  - `refund_items` / `voids` / `order_item_cancellations` composite ownership enforced in PostgreSQL (`draft-ddl.sql`).
- **Database access:** separate migration/runtime roles; runtime app role has no `SUPERUSER`, only `INSERT/SELECT` on `payment_events`, no `UPDATE/DELETE` on financial journals; schema changes only via reviewed migrations recorded in `schema_migrations`. Backups/PITR and restore drills required before go-live.

## 17.4 Health, operational controls, and incident handling

- Health: `/health/live` (process only, no DB) and `/health/ready` (DB `SELECT 1`, config validated, workers status when enabled). Provider outage does not make readiness fail; inbox/API still accept events and provider status is a metric.
- Operational switches are configuration, audited by deployment history, and never bypass HMAC or state guards. Manual SQL corrections are prohibited as a routine tool; any emergency correction runs through a reviewed, idempotent script with before/after export and a `MIGRATION`/`SYSTEM` payment event.
- Rate limits/timeouts: HTTP server timeouts, bounded body size, provider call timeouts (connect 3s/request 10s where applicable), DB statement/lock timeouts, pool limits, graceful shutdown. Error responses never include stack traces, SQL, secrets or provider payloads.
- **Incident handling:** financial integrity alerts (duplicate/late capture, auth-only, refund/void mismatch, stock shortfall) page on-call engineer and finance admin; open cases remain visible in admin reconciliation queue; no automatic counter edits. Rejected signature spikes trigger secret/rotation and rate-limit runbook.

## Revision 1.2 Finding 4 � Legacy Operational Eligibility
Display/historical reporting permitted for LEGACY_BACKFILL. Historical fulfillment already occurred may be represented. New fulfillment, new provider refunds, and voids require LIVE provenance and verified evidence. Reconciliation preserves unresolved cases. Admin review/manual correction must not fabricate provider evidence or promote LEGACY_BACKFILL to LIVE.


## Revision 1.2 Finding 5 � Legacy Intention Operational Handling
Eligible legacy attempts may undergo bounded/backoff Inquiry retries. Preserve uncorrelated webhook events without payment mutation. Ambiguous/non-unique results route to reconciliation/manual review. Permanently unresolved attempts remain durable and visible. Late webhooks before/after recovery are idempotent and never promote legacy provenance. Do not create replacement intentions while old intention may be payable or payability is UNKNOWN.


## Revision 1.2 Finding 8 � Reservation Expiry Policy
Reserved = SUM of ALL ACTIVE reservations, regardless of expires_at. Available = OnHand - Reserved - Allocated. expires_at makes a reservation eligible for payability evaluation but does not remove it from Reserved. Sweeper releases ACTIVE reservation only when provider payability is definitively NO; YES or UNKNOWN remain ACTIVE. Local expiry is not proof of non-payability. Late successful capture while ACTIVE follows existing fulfillment path. If released after authoritative NO then late success accepted, use STOCK_SHORTFALL/reconciliation/refund mechanisms; no oversell. Concurrency relies on existing product row locks and transaction boundaries; limitations documented where exact guarantee cannot be proven.


## Revision 1.2 Finding 3 � Refund/Void Operational Recovery
Timeout/unavailable/late response/ambiguous correlation keeps Refund/Void in intermediate state without consuming successful capacity. Retries are idempotent. Permanently unrecoverable cases route to reconciliation/manual review.


## Revision 1.2 Finding 3 � Approved Recovery
Timeout/ambiguous/late/unrecoverable routed to reconciliation; retries idempotent; no silent capacity consumption.


## Revision 1.2 Finding 3 � Refined Recovery
Timeout/ambiguous/late/unrecoverable keep capacity reserved until definitive NO or rollback; retries idempotent; no silent release.

