# 7. Payment Initiation and Uncertain-Outcome Reliability

## 7.1 Mandatory idempotency and scope

`POST /payments/:paymentId/card-intention` requires a client-generated `Idempotency-Key` (8–128 chars `[A-Za-z0-9_-]`; missing → `400 IDEMPOTENCY_KEY_REQUIRED`). The key's DB scope is `(actor_key='user:<authenticated customer id>', operation='CARD_INTENTION', idempotency_key)`, unique; the SHA-256 request fingerprint includes the path/payment id and canonical body. The same key on another payment or with a different body is `409 IDEMPOTENCY_KEY_REUSED`; a different key while any attempt is active/unknown is refused, never a second provider call.

Frontend/client contract: generate and persist one key before the first request (per intended checkout attempt), reuse the exact key and body on every network timeout/5xx/redirect-loss retry and page reload, and discard it only after a terminal response or explicit user restart. On `UNKNOWN`, the client does not mint a replacement key to bypass reconciliation.

## 7.2 Flow and durable checkpoints

```mermaid
sequenceDiagram
  autonumber
  participant C as Customer client
  participant API as Payments API
  participant DB as PostgreSQL
  participant P as Paymob adapter
  participant R as Reconciler/Inquiry
  C->>API: POST /payments/:id/card-intention + Idempotency-Key
  API->>DB: BEGIN; lock order → payment; check owner/CARD/PENDING/order ACTIVE/reservation valid/no active attempt; idempotency lookup/replay/conflict; INSERT attempt CREATED with actor/operation/key/fingerprint/special_reference/amount=due; payment → PROCESSING; event; COMMIT
  API->>DB: claim CREATED → INITIATING with lease; COMMIT (no provider call before this)
  API->>P: createIntention (outside transaction; timeout)
  alt valid 201 with id, intention_order_id, client_secret
    P-->>API: result
    API->>DB: lock order → payment → attempt; if already terminal/authorized race, do not reopen/store secret; else INITIATING → OPEN; store intention id/order id/encrypted secret/expiry; COMMIT; return 200 replayable result
  else definitive pre-creation rejection
    P-->>API: 4xx proven not created
    API->>DB: attempt INITIATING → FAILED; payment PROCESSING → PENDING only if no capture/other active attempt and order/reservation valid; event; COMMIT; return stored failure (no provider body)
  else timeout/network/5xx/429/malformed/crash/DB failure after provider success
    API->>DB: attempt → UNKNOWN if transaction can commit; else lease recovery later; payment stays PROCESSING; event/case; return 409 PAYMENT_INITIATION_UNKNOWN
  end
  Note over R,DB: No automatic second intention. Reconciler queries by persisted provider id/reference; never uses unsigned callback hints to redirect money.
```

The `payment_attempts` row is committed before any network I/O. Claim uses a short lease (`30 s`), cleared on persistence. On `UNKNOWN`, no new attempt may be created for that payment until trusted evidence resolves it. `special_reference = att_<uuid>` is unique locally per attempt; `provider_intention_id` and `provider_intention_order_id` are each unique when present (partial unique indexes). Client secret encryption is versioned AES-256-GCM with attempt/payment AAD; clear on terminal/auth/expiry.

## 7.3 Outcome classification

| Class | Examples | Durable state | Client response / recovery |
|---|---|---|---|
| Confirmed initiation success | Valid 201 with id + order id + secret, persisted | `OPEN`; secret stored; expiry set | `200` result; replay returns same result while open |
| Confirmed rejection | Documented 4xx that proves no intention was created (validated in sandbox) | `FAILED`; payment `PENDING` only under guards | Same recorded error; new key allowed only after terminal failure |
| Definite pre-send failure | Local validation/config failure before any bytes sent (proven by adapter) | `CREATED → FAILED` or never claimed | Retry with same key allowed only if proven not sent; default conservative |
| Connect/network failure | DNS/TCP reset; timeout before/after send; client abort | `UNKNOWN` (unless adapter can prove zero bytes sent, still conservative) | `409 PAYMENT_INITIATION_UNKNOWN`; inquiry required; no blind retry |
| Timeout / 5xx / 429 | Request may have created intention | `UNKNOWN` after lease/DB persistence | Same; no second provider call |
| Malformed 2xx | Missing id/order/secret or invalid JSON | `UNKNOWN` | Same; stored sanitized error; no partial open |
| Crash after provider creation | Lease expires in `INITIATING`, or result not persisted | Reconciler moves expired `INITIATING → UNKNOWN`; secret unavailable; if Inquiry later proves intention exists without recoverable secret → `OPEN_UNRECOVERABLE` (never `OPEN`) | Retrieval endpoint reports `UNKNOWN` (or `OPEN_UNRECOVERABLE`) with `eligibleToPay=false`, `secretAvailable=false`; blocks replacement until provider expiry/closure; no secret fabricated |
| DB failure after provider success | Transaction 3 cannot commit; provider may have created session | Stale lease → `UNKNOWN`; callback race handled at payment level | Operator-visible case; never claim provider did not create; no auto re-create |

Ambiguity is never resolved by silence alone: an `UNKNOWN` attempt resolves to `FAILED` only after the configured provider expiry horizon + grace and inquiry/evidence shows no transaction; otherwise it stays visible (`UNKNOWN_ATTEMPT_AGING` case).

**Revision 1.1 — separating provider existence from customer resumability (`OPEN` vs `OPEN_UNRECOVERABLE`):**
- If trusted inquiry recovers `provider_intention_id` and `provider_intention_order_id` for an `UNKNOWN` attempt whose `client_secret` was never persisted (crash between provider 201 and Tx3 commit), the attempt transitions to **`OPEN_UNRECOVERABLE`** (NOT `OPEN`) and raises `UNRECOVERABLE_ATTEMPT_SECRET`.
- Five distinct orthogonal properties are tracked and returned by the Active Attempt endpoint:
  1. `providerExists` (`true | false | null`) — confirmed existence of an intention at Paymob.
  2. `providerPayable` (`"YES" | "NO" | "UNKNOWN"`) — whether the customer may still pay the old intention at Paymob.
  3. `secretAvailable` (`boolean`) — whether encrypted checkout credentials exist locally (`true` strictly in `OPEN`).
  4. `eligibleToPay` (`boolean`) — whether the API can safely hand back a resumable checkout session right now.
  5. `replacementAllowed` (`boolean`) — `false` while ANY attempt is in `CREATED/INITIATING/OPEN/OPEN_UNRECOVERABLE/UNKNOWN/AUTHORIZED`.
- **Recovery & replacement rules:** Never mint a second payable intention merely because the Client Secret is unavailable. Never declare an intention closed merely because its local TTL expired. `OPEN_UNRECOVERABLE` transitions to `EXPIRED`/`CANCELLED` **only** after provider expiry horizon + grace **and** inquiry/evidence confirms zero paid/authorized transactions; only then may a replacement attempt be created. If the customer actually finishes paying the old intention in an already-open tab, the verified capture still correlates cleanly by persisted `provider_intention_order_id` (`OPEN_UNRECOVERABLE → SUCCEEDED`); if capture arrives after confirmed closure/replacement, payment-level late-capture or `DUPLICATE_CAPTURE` handles it safely.
- Recovered provider ids are persisted only after unique match; conflicts create `UNKNOWN_ATTEMPT_CONFLICT`/`LEGACY_DATA_ANOMALY` and do not mutate.

## 7.4 Replay and active-attempt retrieval

**Replay:** same actor/operation/key and same fingerprint: if attempt is `OPEN` with stored secret/eligible expiry → replay `200` including same `clientSecret` (decrypted in memory only); if `CREATED/INITIATING` → `409 PAYMENT_INITIATION_IN_PROGRESS`; if `OPEN_UNRECOVERABLE` → `409 PAYMENT_ATTEMPT_UNRECOVERABLE` (never fabricates secret or creates second intention); if `UNKNOWN` → `409 PAYMENT_INITIATION_UNKNOWN`; if terminal/`AUTHORIZED` → `409 ATTEMPT_TERMINAL` with recorded state (secret cleared, never minted). Same key + different fingerprint always `409 IDEMPOTENCY_KEY_REUSED` before replay. Same key/actor/operation on another payment conflicts by scope/fingerprint.

**Active-attempt endpoint:** `GET /payments/:paymentId/attempts/active` (owner only, read-only, `Cache-Control: no-store`). Returns `200 { attempt: null }` when no active blocker, otherwise the latest active attempt (`CREATED/INITIATING/OPEN/OPEN_UNRECOVERABLE/UNKNOWN/AUTHORIZED`) with `attemptId, state, providerExists, providerPayable, eligibleToPay, secretAvailable, replacementAllowed, expiresAt, nextAction, reason, clientSecret?` (full state-by-state matrix in §15.1). `eligibleToPay` requires owner, payment `PROCESSING`, order `ACTIVE`, reservation unexpired, attempt `OPEN`, secret present, provider expiry in future. `OPEN_UNRECOVERABLE` ALWAYS returns `providerExists=true, providerPayable="YES", eligibleToPay=false, secretAvailable=false, replacementAllowed=false, nextAction="WAIT_FOR_EXPIRY_OR_SUPPORT", reason="CLIENT_SECRET_UNAVAILABLE"` with no `clientSecret`. `eligibleToPay=false` always omits `clientSecret`. Terminal/superseded older attempts are never returned and retain no secret. This endpoint never mutates state or expires reservations.

## 7.5 Timeouts and retry policy

| Operation | Timeout | Auto-retry? | Strategy |
|---|---|---|---|
| Create intention | connect 3s, total 10s | No after send; conservative | Claim `UNKNOWN`, inquiry/evidence; no second provider session |
| Transaction inquiry (read) | 5s | Yes bounded | Reconciler reads; never mutates except verified evidence rules |
| Refund/Void mutation | 10s | No | One provider claim per payment; `UNKNOWN`/`ACCEPTED`; inquiry/callback evidence; no resend |
| Webhook processing (DB) | statement 5s, lock 3s | Yes idempotent | Inbox retry backoff, dead-letter + case |
| Inquiry by merchant reference | 5s | Yes | Read-only recovery; results must match persisted references |

Backoff: `min(5m * 2^(n-1), 6h)` with jitter, default max 8 attempts then `DEAD_LETTER` + case/alert.

# 8. Paymob Provider Boundary

All Paymob specifics are isolated in `PaymobAdapter` implementing `PaymentProvider`; services never import Paymob DTOs, field names or `fetch`. Auth schemes and endpoint paths are adapter-owned; failures are mapped to sanitized internal kinds (`REJECTED`, `UNAVAILABLE`, `RATE_LIMITED`, `PROTOCOL`, `NOT_FOUND`) with only proven pre-send/pre-creation failures definitive.

## 8.1 Documented contracts (docs fetched 2026-12-24; not sandbox-verified)

| Area | Documented contract | Design use |
|---|---|---|
| Create intention | `POST /v1/intention/`; Token secret auth; amount cents, currency, payment_methods, items, billing/customer, special_reference, expiration, notification/redirection URLs; 201 returns id, client_secret, intention_order_id/order_id | Adapter maps, validates identifiers/order id and persists encrypted secret |
| Update intention | `PUT /v1/intention/{client_secret}/`; not needed | Explicitly unused |
| Transaction processed callback | POST JSON `type: "TRANSACTION"`, `obj` transaction; docs say processed callback sent after action; response redirect GET is UI-only and not state truth. Refund/void docs note child callbacks carry `parent_transaction`, `is_refund`/`is_void` and parent re-callbacks carry `is_refunded`/`is_voided` and `refunded_amount_cents` — **note these four correlation/amount fields are outside the 20-field HMAC list** and require inquiry cross-check | Only processed POST trusted; response callback never updates state; non-HMAC child/parent fields never independently complete a refund/void |
| HMAC callback | SHA-512 over ordered 20 fields: amount_cents, created_at, currency, error_occured, has_parent_transaction, id, integration_id, is_3d_secure, is_auth, is_capture, is_refunded, is_standalone_payment, is_voided, order.id, owner, pending, source_data.pan, source_data.sub_type, source_data.type, success | Strict verification; `hmac` single query param; missing/empty secret fails closed |
| Refund / Void / Capture APIs | Acceptance endpoints documented for refund (transaction_id, amount_cents), void (transaction_id), capture (transaction_id, amount_cents); auth examples inconsistent (Token vs Bearer/body auth_token for inquiry) | Refund/Void adapter only; Capture not used in v1 (Immediate Capture Only) |
| Transaction inquiry | By transaction id and order/merchant reference endpoints documented; auth scheme/response semantics need sandbox | Trusted read recovery only with persisted reference/unique evidence |
| Idempotency/retries | No documented idempotency-key header for intention/refund/void/capture; callback retry schedule/guarantee undocumented; inquiry is fallback | No automatic mutation retry after ambiguity; inbox/external reconciliation mandatory |

## 8.2 Assumption classification (A1–A18)

Status legend: **DOC** = officially documented (exact behavior still fixture-tested where noted); **SANDBOX** = requires sandbox verification; **UNKNOWN** = undocumented/unsupported. **No assumption has been verified by captured Revision 1 evidence; no external calls were made.**

| ID | Assumption / question | Classification | Design fallback |
|---|---|---|---|
| A1 | `special_reference` returned in callback (`merchant_order_id`/claims) reliably | DOC field presence / SANDBOX placement | Never used for money mutation; recover via inquiry/operator if needed |
| A2 | `payment_key_claims.next_payment_intention` present/equals intention id | UNKNOWN / SANDBOX | Hint only; stored as hint, never selects attempt |
| A3 | Intention `expiration` unit/enforcement | SANDBOX (E2) | Local fixed horizon + conservative grace |
| A4 | `special_reference` uniqueness enforced by provider | UNKNOWN | Unique local ref per attempt; no reliance |
| A5 | `items[].amount` line total vs per-unit | SANDBOX (E8) | Send verified line total after E8; ledger uses snapshots |
| A6 | Failed transaction allows retry in same intention | SANDBOX (E5) | Keep attempt `OPEN` only with evidence; allow new attempt after terminal closure |
| A7 | Refund/void parent cumulative flags/callback shape | SANDBOX (E10/E13/E18/E19) | Monotonic mirror; inquiry/admin evidence; never infer completion |
| A8 | Refund 2xx response means completed vs accepted/pending | UNKNOWN / SANDBOX (E18) | 2xx is at most `ACCEPTED`; completion needs verified evidence |
| A9 | Refund/void/inquiry host and auth scheme | DOC snippets inconsistent / SANDBOX (E9/E19) | Adapter-configurable; verify all calls in sandbox before enabling |
| A10 | Inquiry by merchant ref returns enough to resolve unknown | SANDBOX (E9/E15/E20) | By-id inquiry first; otherwise operator case, no blind retry |
| A11 | Provider cumulative flags are monotonic under out-of-order callbacks | SANDBOX (E10) | Local monotonic merge; preserve raw conflicts/case |
| A12 | Pending callbacks exist / retry schedule | UNKNOWN / SANDBOX (E6/E7) | Tolerate, never depend; inbox + inquiry fallback |
| A13 | Immediate capture success callback has the exact signed flag pattern in §10.4 (incl. `is_standalone_payment=true`, `has_parent_transaction=false`) | SANDBOX (E17; v1 release gate) — docs define flag meanings but do not guarantee exact combination for every method/integration | If not proven, card initiation/capture-apply feature stays disabled |
| A14 | Auth/Capture child fields, partial capture callbacks, auth failure semantics | DOC endpoint / SANDBOX (E21/E22) | Unsupported-v1: stored/cased, never applied capture |
| A15 | Void only before settlement, full amount only, completion evidence | DOC restrictions / SANDBOX (E19) | Full amount; reject partial/refund overlap; no completion on 2xx |
| A16 | Refund/void child transaction id, `parent_transaction`, `is_refund`/`is_void`, `refunded_amount_cents` (outside HMAC list!) and completion evidence semantics | DOC mentions fields / SANDBOX (E18/E19/E20) | Never complete on parent aggregate flag or HTTP 2xx alone; cross-check via Inquiry API; ambiguous correlation → `REFUND_CORRELATION_AMBIGUOUS` case |
| A17 | Inquiry returns provider order id/intention id/amount/status/auth (and whether `client_secret` is ever safely returned) sufficient for correlation | DOC endpoints / SANDBOX | Persist only on matching persisted ref/unique evidence; if secret unavailable transition `UNKNOWN → OPEN_UNRECOVERABLE` (never fabricate `OPEN`); conflict case |
| A18 | Callback can race ahead of create-intention response or arrive for old attempt | SANDBOX (E15) | Order/payment lock re-check; late capture path; never reopen attempt |

**Gate:** every sandbox-required item must be closed or have an explicit accepted fallback before its dependent phase exits. A13/E17 is a hard gate for enabling card capture; if the configured integration is auth+cap, v1 card flow remains disabled until either integration is changed or a separate approved design expands scope.

## 8.3 Configuration, logging, and security

Required at startup (fail-fast, never default/print): `PAYMOB_BASE_URL` (https), `PAYMOB_SECRET_KEY`, `PAYMOB_HMAC` non-empty, optional `PAYMOB_HMAC_PREVIOUS` for rotation, `PAYMOB_INTEGRATION_ID` positive integer, `PAYMOB_NOTIFICATION_URL`, `PAYMOB_REDIRECTION_URL` https, explicit `PAYMOB_LIVE_MODE` boolean, `PAYMENT_ATTEMPT_SECRET_ENC_KEY` 32-byte key. Empty HMAC must abort startup. Adapter logs redacted status/code/correlation id; never secret key, HMAC string, client secret, Authorization header, raw body at info, PAN/PII, or raw provider error body.

## 8.4 Sandbox experiments (preserve E1–E16; add E17–E22)

All use test credentials, redacted fixtures under `tests/fixtures/paymob/`, and are never run by default CI or during this design revision.

| ID | Experiment / success criterion |
|---|---|
| E1 | Create intention; record exact fields/types/prefixes (`id`, `client_secret`, `intention_order_id`/order id) |
| E2 | `expiration` unit/enforcement; expired checkout behavior/callback |
| E3 | Two intentions with same `special_reference`; acceptance/uniqueness/callback correlation |
| E4 | Pay immediate test card; capture raw callback JSON/headers; record exact signed `order.id` and flags |
| E5 | Declined transaction then success within same intention; retry semantics/callbacks |
| E6 | Replay identical callback, modified body/old HMAC, missing HMAC, garbage JSON; record provider retry behavior and our statuses |
| E7 | Pending callback existence/fields (if any) |
| E8 | Item amount/quantity semantics for qty>1 |
| E9 | Inquiry by transaction id/merchant reference; working auth schemes, response shape, 404/error shapes |
| E10 | Partial refund 30 then 20 of 100 and over-refund; response/callbacks/cumulative fields |
| E11 | Invalid/excessive refund + inactive transaction error taxonomy |
| E12 | Ambiguous refund transport failure classification; inquiry truth; no duplicate send |
| E13 | Void unsettled transaction; callback/response fields; void after settlement behavior |
| E14 | HMAC fixture verification over documented 20-field order; boolean/null/field formatting |
| E15 | Lost response after provider creates intention; discoverability via callback/inquiry |
| E16 | Refund to card vs other methods; timing/callback coverage |
| **E17** | **Immediate capture pattern:** successful purchase on configured live-ready integration must produce signed `success=true`, `pending=false`, `error_occured=false`, **`is_standalone_payment=true`, `has_parent_transaction=false`**, `is_auth=false`, `is_capture=false`, `is_voided=false`, `is_refunded=false`, matching signed order/amount/currency/integration; record fixture. Also verify non-standalone/child/auth/capture combinations fail predicate and quarantine. If not matched, disable v1 card capture. |
| **E18** | **Refund completion & correlation evidence:** confirm HTTP 200 vs accepted/pending/completed; verify whether Paymob emits distinct child txn ID (`id`), `parent_transaction`, `is_refund`, and parent re-callback `is_refunded`/`refunded_amount_cents`; confirm which fields are HMAC-signed vs requiring Inquiry cross-check; confirm exact evidence required before local `SUCCEEDED` and linking `provider_refund_transaction_pk`. Never accept 2xx or parent aggregate flag alone. |
| **E19** | **Void evidence:** full void success/failure, authorization reversal behavior, distinct child txn ID/`parent_transaction`/`is_void`/`is_voided` callback and inquiry fields; confirm 2xx and parent `is_voided` alone are not unverified completion and confirm no partial void |
| **E20** | **Inquiry recovery:** by persisted transaction id and by our unique reference; verify returned order id/intention id/amount/status/parent/child/created_at sufficient to resolve `UNKNOWN` (and whether `client_secret` is absent → `OPEN_UNRECOVERABLE`) and link refunds/voids unambiguously |
| **E21** | **Authorization-only observation:** if integration can produce auth-only, capture signed fields (`is_auth=true`), callback, no capture; confirm our fail-closed `AUTHORIZED` path never marks paid/allocates |
| **E22** | **Capture failure/partial capture:** if auth/cap available, record failure/partial capture callback/inquiry; confirm v1 cannot apply a partial/child capture and raises case |

## 8.5 HMAC verification rules

Verify SHA-512 over the exact documented 20 fields in order using the parsed raw values, strict single-string `hmac` of 128 hex chars, constant-time compare, fail-closed on missing/empty secret/missing required field/malformed type. `order.id` in this list is the signed provider order identifier; signed transaction `id` is in the list; `is_live` is **not** in the HMAC list and is never treated as authenticated for money. Accepted callbacks are only `TRANSACTION` processed POST bodies. Valid-signature processing rules are in Section 10. Invalid deliveries never enter the worker.
