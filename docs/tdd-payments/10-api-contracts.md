# 15. API Contracts (Proposed Design - NOT Implemented)

> **Notice:** Every endpoint, request field, response field, status code, and error code in this section is a **proposed design only**. These endpoints are **NOT currently implemented** in `src/routes/` or `src/app.ts`. Do not call them against the running backend; see [docs/API_CONTRACT.md](../API_CONTRACT.md) for the implemented endpoint contract and [`README.md`](./README.md) for design status.

Base conventions: JSON over HTTP, existing mount points, JWT Bearer, existing `{status:"error",message}` extended with `code`, optional `details`, `requestId`. `*Cents` are safe JSON integers (EGP minor units); legacy decimal fields preserved via exact cents conversion. Mutating payment endpoints require DB-checked owner/seller/admin identity. Unless noted, provider state updates are asynchronous; clients poll read endpoints, never retry a mutation with a new key after `UNKNOWN`.

## 15.1 Customer and seller endpoints

### `POST /payments/:paymentId/card-intention` — customer owner
- **Request:** empty body; **required** header `Idempotency-Key` (8–128 `[A-Za-z0-9_-]`). Scope `(authenticated user, CARD_INTENTION, key)`; fingerprint includes payment path/body.
- **Success 200:** `{ paymentId, clientSecret, attemptId, state:"OPEN", expiresAt }` (existing shape plus additive). Replay with same key+same body while `OPEN`/secret stored/eligible returns same result; no second provider call.
- **Errors:** `400 IDEMPOTENCY_KEY_REQUIRED`/`VALIDATION_ERROR`/`PAYMENT_NOT_CARD`; `401/404` unauth/non-owned; `409 IDEMPOTENCY_KEY_REUSED` (same key different payment/body), `PAYMENT_INITIATION_IN_PROGRESS` (`CREATED/INITIATING`), `PAYMENT_ATTEMPT_UNRECOVERABLE` (`OPEN_UNRECOVERABLE`), `PAYMENT_INITIATION_UNKNOWN`, `ATTEMPT_TERMINAL` (includes `attemptState`), `ACTIVE_PAYMENT_ATTEMPT` (another active attempt), `RESERVATION_EXPIRED`, `ORDER_NOT_PAYABLE`; `503 SERVICE_BUSY`/DB with `Retry-After`. Provider timeout/5xx/429/malformed/crash returns `409 PAYMENT_INITIATION_UNKNOWN` with `{attemptId,retryAfterSeconds}` after durable state; no provider body echoed.

### `GET /payments/:paymentId/attempts/active` — customer owner, read-only
- **Success 200:** `{ attempt: null | { attemptId, state, providerExists, providerPayable, eligibleToPay, secretAvailable, replacementAllowed, expiresAt, nextAction, reason, clientSecret? } }`. `Cache-Control: no-store`.
- **State-by-state response matrix (Rev 1.1 — API NEVER promises resumability without credentials):**

| Attempt state | `providerExists` | `providerPayable` | `secretAvailable` | `eligibleToPay` | `replacementAllowed` | `nextAction` | `reason` | `clientSecret` |
|---|---|---|---|---|---|---|---|---|
| None (no active blocker) | — (`attempt: null`) | — | — | — | — | — | — | omitted |
| `CREATED` / `INITIATING` | `null` | `"UNKNOWN"` | `false` | `false` | `false` | `"RETRY_STATUS_CHECK"` | `"INITIATION_IN_PROGRESS"` | omitted |
| `OPEN` (eligible, unexpired, secret present) | `true` | `"YES"` | `true` | `true` | `false` | `"RESUME_CHECKOUT"` | `null` | **included** |
| `OPEN` (expired / order or reservation ineligible) | `true` | `"UNKNOWN"` | `false` | `false` | `false` | `"WAIT_FOR_EXPIRY_OR_SUPPORT"` | `"SESSION_EXPIRED_OR_INELIGIBLE"` | omitted |
| **`OPEN_UNRECOVERABLE`** (exists, secret lost/undecryptable) | `true` | `"YES"` | `false` | `false` | `false` | `"WAIT_FOR_EXPIRY_OR_SUPPORT"` | `"CLIENT_SECRET_UNAVAILABLE"` | omitted |
| `UNKNOWN` | `null` | `"UNKNOWN"` | `false` | `false` | `false` | `"RECONCILIATION_PENDING"` | `"PROVIDER_STATE_UNKNOWN"` | omitted |
| `AUTHORIZED` | `true` | `"NO"` | `false` | `false` | `false` | `"ADMIN_RECONCILIATION"` | `"AUTHORIZATION_ONLY_UNSUPPORTED"` | omitted |

Terminal (`SUCCEEDED`/`FAILED`/`EXPIRED`/`CANCELLED`) and superseded attempts are never returned and retain no secret. Never mutates state or expires reservations. `404 PAYMENT_NOT_FOUND` for non-owned/absent.

### `PATCH /payments/:paymentId/confirm-cod` — ADMIN (DB guard)
- **Request:** empty. **Success 200:** existing `{message,payment}` plus `amountCents,dueCents,capturedCents,refundedCents,paidAt`.
- **Rules:** COD only; payment `PENDING`; all remaining non-cancelled quantities `DELIVERED`; sets `captured_cents=due_cents`, PAID; repeat returns identical 200 without new event/stock/reservation change. Errors: `400 PAYMENT_NOT_COD`, `409 COD_NOT_DELIVERED`, `409 PAYMENT_STATE_CONFLICT`, `403 ADMIN_REQUIRED`.

### `GET /payments/:paymentId` — customer owner, read-only
- **Success 200:** existing `{id,status}` plus `{orderId,method,currency,amountCents,dueCents,openAuthorizedCents,capturedCents,refundedCents,refundReservedCents,voidedCents,remainingRefundableCents,captureEvidence,paidAt,expiresAt,attempt:{id,state,expiresAt}|null}`. `openAuthorizedCents` is ALWAYS `0` outside `AUTHORIZED` (Immediate Capture / COD never show an authorization balance; replaces ambiguous `authorizedCents` before implementation). `remainingRefundableCents` is server-derived (`capturedCents - refundedCents - refundReservedCents - voidedCents` in `PAID`/`PARTIALLY_REFUNDED`, else `0`). `status` includes new states (`AUTHORIZED`, `VOIDED`, `PARTIALLY_REFUNDED`); legacy unused `FAILED` never returned. No state mutation.

### `POST /checkout` — customer
- Request unchanged. **Success 201:** existing body/shape plus `order.totalCents,paymentState,fulfillmentState`, `payment.amountCents,dueCents`, item `unitPriceCents`. Both CARD and COD create `ACTIVE` reservations with method-specific TTL; COD payment row PENDING and order payment state `AWAITING_PAYMENT`; no Paymob call. All money computed in cents; dual-write legacy fields under checks.

### `POST /orders/:orderId/items/:orderItemId/cancellations` — seller owning store item or ADMIN
- **Headers:** `Idempotency-Key` **required**; scope actor + `ITEM_CANCELLATION`.
- **Body:** `{ quantity: integer>=1, reason: string 3..500 }`.
- **Success 201 first / 200 replay:** `{cancellation:{id,orderId,orderItemId,quantity,amountCents,reason,createdAt,refund:{id,state,amountCents}|null},order:{status,fulfillmentState,paymentState},payment:{state,dueCents,capturedCents,refundedCents,refundReservedCents}}` (replay returns stored snapshot).
- **Rules/errors:** unshipped PENDING/CONFIRMED/PROCESSING; shipped/delivered refused; block if CARD attempt `CREATED/INITIATING/OPEN/OPEN_UNRECOVERABLE/UNKNOWN/AUTHORIZED` → `409 ACTIVE_PAYMENT_ATTEMPT`. Captured CARD creates system-generated `AWAITING_APPROVAL` refund obligation (`createdByType:"SYSTEM"`, `requestedByUserId:null`, `sourceEventId`) atomically or `409 REFUND_CAPACITY_EXCEEDED` rolls back. Unpaid COD reduces due; collected COD delivered items refused. Errors: `400 IDEMPOTENCY_KEY_REQUIRED/VALIDATION_ERROR`, `403 FORBIDDEN`, `404`, `409 ITEM_NOT_CANCELLABLE/QUANTITY_EXCEEDS_CANCELLABLE/IDEMPOTENCY_KEY_REUSED/ACTIVE_PAYMENT_ATTEMPT/REFUND_CAPACITY_EXCEEDED`, `503`.

### `PATCH /orders/order-items/:orderItemId/status` — seller (existing)
- Body `{status}`; `CANCELLED` rejected `400 VALIDATION_ERROR` (use cancellation endpoints). **Success 200:** existing shape plus `cancelledQuantity,paymentState,fulfillmentState`.
- CARD gates require captured unrefunded/unreserved funds covering remaining value; `AUTHORIZED` never passes; COD may progress unpaid by explicit policy. `SHIPPED` consumes `ALLOCATED` and decrements stock once; repeated same status idempotent 200 no-op; invalid transition `409 INVALID_STATUS_TRANSITION`; missing allocation/stock `409 INVENTORY_NOT_ALLOCATED/STOCK_CONFLICT`; CARD unpaid `409 PAYMENT_NOT_CAPTURED/PAYMENT_FUNDS_RESERVED`. COD acceptance `PENDING→CONFIRMED` allocates within TTL or `409 ITEM_EXPIRED`.

### `PATCH /orders/:orderId/cancel` — customer owner (and `PATCH /admin/orders/:orderId/cancel` admin)
- **Headers:** `Idempotency-Key` required; scope actor + `ORDER_CANCELLATION`. Body optional `{reason}`.
- **Success 200:** `{message:"Order cancelled successfully", orderId, status:"CANCELLED", paymentState, refund?: {...}}`; replay same key returns stored snapshot 200; different key on already-cancelled order `409 ORDER_ALREADY_CANCELLED`.
- **Rules:** refuses shipped/delivered (`409 ORDER_PARTIALLY_SHIPPED`), active CARD attempt (`409 ACTIVE_PAYMENT_ATTEMPT`), captured funds (`409 ORDER_HAS_CAPTURED_PAYMENT`; use item cancellations + refunds). Unpaid no-active-attempt cancellation releases reservations, cancels payment; late capture handled by reconciliation.

### `GET /orders`, `GET /orders/:orderId` — owner
- Shape preserved plus `totalCents`, `paymentState`, `fulfillmentState`, item `unitPriceCents,cancelledQuantity`; detail includes `cancelledAt,cancelReason`. Legacy fields exact-converted; reads use cents model.

## 15.2 Webhook endpoint `POST /payments/paymob/webhook?hmac=<hex>` — public, provider-authenticated

Raw JSON body ≤ 1 MiB; single-string `hmac`; rate-limited.

| Case | Persisted | HTTP | Effect |
|---|---|---|---|
| Valid signature new payload | verified inbox row (raw+payload, hash) PENDING | `200 {"received":true}` | Async processing only |
| Valid exact duplicate | no new row | stored class `200` | No state change |
| Valid signed but unmatched/anomalous | verified durable row + case/outcome | `200 {"received":true}` | Never discarded; operator-visible |
| Missing/invalid HMAC | metadata only (hash/len/reason/key version; no raw/payload/signature) | `401 INVALID_SIGNATURE` | Never processed |
| Malformed JSON/envelope within limit | metadata only | `400 MALFORMED_WEBHOOK` | Never processed |
| Body >1 MiB | none | `413 PAYLOAD_TOO_LARGE` | No storage abuse |
| Rate limited | none | `429 RATE_LIMITED` Retry-After | Provider retry/inquiry covers |
| DB unavailable on insert | none | `503 SERVICE_UNAVAILABLE` | Not acknowledged |

Breaking changes documented in §15.4: missing HMAC 401, JSON 200 after inbox, async processing, tolerant extra fields, metadata-only rejected, rate limiting.

## 15.3 Admin endpoints (DB-backed ADMIN guard)

| Endpoint | Request / behaviour | Main errors |
|---|---|---|
| `POST /admin/refunds` | Header `Idempotency-Key` required; `{paymentId, amountCents, reason, sourceKind?: "APPLIED_CAPTURE"\|"DUPLICATE_CAPTURE"\|"COD_COLLECTION", sourceProviderTransactionPk?, items?:[{orderItemId,quantity}]}`. Derives channel PAYMOB/CASH from method/source; creates REQUESTED, reserves capacity, stores snapshot (201; replay 200) | `400 IDEMPOTENCY_KEY_REQUIRED/VALIDATION_ERROR`, `409 PAYMENT_NOT_CAPTURED/REFUND_METHOD_UNSUPPORTED/REFUND_CAPACITY_EXCEEDED/ITEM_REFUND_EXCEEDS_CANCELLED/REFUND_SOURCE_MISMATCH/IDEMPOTENCY_KEY_REUSED` |
| `POST /admin/refunds/:id/approve` | `AWAITING_APPROVAL→REQUESTED` (PAYMOB) or `→APPROVED` (MANUAL_CASH); replay 200 current; no provider call synchronously | `409 REFUND_STATE_CONFLICT` |
| `POST /admin/refunds/:id/complete-cash` | `{cashHandoverReference, note}`; MANUAL_CASH `APPROVED→COMPLETED` with evidence; counters once; no Paymob | `400 VALIDATION_ERROR`, `409 REFUND_CHANNEL_UNSUPPORTED/REFUND_STATE_CONFLICT` |
| `POST /admin/refunds/:id/cancel` | `{note?}`; releases reserved if AWAITING/REQUESTED/APPROVED; in-flight/terminal refused | `409 REFUND_IN_FLIGHT/REFUND_STATE_CONFLICT` |
| `GET /admin/refunds/:id`, `GET /admin/refunds?paymentId=&state=` | Detail/list with `createdByType`, nullable `requestedByUserId`, `sourceEventId`, `approvedByUserId`/`approvedAt`, `completedByUserId`, source kind/link, channel, completion evidence, `providerRefundTransactionId`, `providerRefundTransactionPk` | `404` |
| `POST /admin/voids` | Header `Idempotency-Key`; `{paymentId, voidKind:"AUTHORIZATION_REVERSAL"\|"CAPTURED_TRANSACTION_VOID", sourceProviderTransactionPk?, reason}`; full amount only, no overlap; (201; replay 200) | `400 IDEMPOTENCY_KEY_REQUIRED`, `409 PAYMENT_NOT_CAPTURED/AUTHORIZATION_NOT_CAPTURED/INVALID_VOID_AMOUNT/REFUND_IN_FLIGHT/IDEMPOTENCY_KEY_REUSED` |
| `POST /admin/voids/:id/cancel` | Only `REQUESTED`→`CANCELLED`; in-flight/terminal refused | `409 VOID_STATE_CONFLICT/VOID_IN_FLIGHT` |
| `GET /admin/voids/:id`, `GET /admin/voids?paymentId=&state=` | Void detail/list/evidence incl. `providerVoidTransactionId`, `providerVoidTransactionPk` | `404` |
| `GET /admin/payments/:paymentId` | Counters/states, attempts, provider transactions, refunds, voids, events, open cases | `404` |
| `POST /admin/payments/:paymentId/reconcile` | optional `{attemptId?,refundId?,voidId?}`; queues inquiry (`202 {queued:true}`) | `409 RECONCILIATION_NOT_APPLICABLE` |
| `GET /admin/reconciliation-cases?status=&caseType=&paymentId=` | Open cases default; links/details | — |
| `POST /admin/reconciliation-cases/:id/acknowledge` | `{note?}` `OPEN→ACKNOWLEDGED` idempotent | `409 CASE_STATE_CONFLICT` |
| `POST /admin/reconciliation-cases/:id/resolve` | `{resolutionNote}` requires note/actor/time; idempotent; never raw counter edit | `400`, `409` |
| `POST /admin/webhook-inbox/:id/requeue` | `DEAD_LETTER→PENDING` only if raw/payload still present; clears lease, audit event | `409 INBOX_NOT_DEAD_LETTER/INBOX_REDACTED` |
| `GET /admin/webhook-inbox...` | Metadata list; detail raw only audited admin, redacted unless retained | — |
| `PATCH /admin/orders/:orderId/cancel` | Required key; same cancellation service/guards | `409 ORDER_HAS_CAPTURED_PAYMENT/ACTIVE_PAYMENT_ATTEMPT/ORDER_PARTIALLY_SHIPPED` |
| `GET /admin/orders/:orderId/payment-summary` | Consolidated states/counters/allocations/cases | `404` |

## 15.4 Compatibility and error/retry guidance

Breaking changes: required idempotency headers on card initiation/cancellations/refunds/voids; missing webhook HMAC `401`; webhook `200` JSON asynchronous; seller generic `CANCELLED` rejected; cancellation blocked while active attempt; conflict/status mappings documented; admin endpoints require DB token_version claim (existing admins re-login).

Clients retry only `503 SERVICE_BUSY` (Retry-After) and network timeouts/5xx with the **same** idempotency key/body; read `GET /payments/:id` / active-attempt endpoint for eventual state. Never retry `409` with a new key when `PAYMENT_INITIATION_UNKNOWN`, `PAYMENT_ATTEMPT_UNRECOVERABLE`, `PAYMENT_INITIATION_IN_PROGRESS`, `ACTIVE_PAYMENT_ATTEMPT`, `ATTEMPT_TERMINAL`, `REFUND_IN_FLIGHT`, `VOID_IN_FLIGHT` or `REFUND_CAPACITY_EXCEEDED`. Webhook clients retry only non-2xx; `401/400/413` are permanent for that delivery; `503` invites redelivery; `200` means durable acknowledgment. Provider 2xx never maps to refund/void `SUCCEEDED`/`COMPLETED`.

## Revision 1.2 Finding 4 � Provenance Visibility and Legacy Restrictions
Expose provenance where payment/provider evidence is returned and materially affects decisions. Do not present inferred legacy facts as verified Paymob evidence. LIVE records support live capture/refund/void eligibility where other invariants pass. LEGACY_BACKFILL records do not automatically permit new provider refunds or voids; eligibility requires independently verified provider evidence.


## Revision 1.2 Finding 5 � Legacy Intention Correlation API Behavior
No new endpoints invented. Existing API surfaces represent recovered vs unresolved correlation status separately from payment evidence provenance. A recovered identifier is not proof of verified payment. Operations requiring live provider evidence remain restricted until safe correlation is established. If no suitable surface exists, that limitation is documented rather than inventing an endpoint.


## Revision 1.2 Finding 8 � Reservation Expiry Policy
Reserved = SUM of ALL ACTIVE reservations, regardless of expires_at. Available = OnHand - Reserved - Allocated. expires_at makes a reservation eligible for payability evaluation but does not remove it from Reserved. Sweeper releases ACTIVE reservation only when provider payability is definitively NO; YES or UNKNOWN remain ACTIVE. Local expiry is not proof of non-payability. Late successful capture while ACTIVE follows existing fulfillment path. If released after authoritative NO then late success accepted, use STOCK_SHORTFALL/reconciliation/refund mechanisms; no oversell. Concurrency relies on existing product row locks and transaction boundaries; limitations documented where exact guarantee cannot be proven.

