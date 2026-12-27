# 1. Executive Architecture Summary

The payment domain becomes an explicit, auditable financial subsystem inside the existing layers (routes → controllers → services → repositories, raw `pg`, Zod, Express error middleware), without rewriting checkout, cart, order or product modules.

**Target shape.** Checkout creates an order, immutable item snapshots in cents, inventory reservations and exactly one `payments` obligation. Card initiation requires a client `Idempotency-Key`, commits an attempt before any provider call, and treats every ambiguous outcome as `UNKNOWN`. Paymob callbacks are bounded, HMAC-verified and stored in a durable inbox; a worker mutates money only from signed fields plus locally persisted provider references. Refunds, voids and cancellations have distinct machines and evidence. Stock moves only at `SHIPPED`.

**Core principles**

- No silent financial loss or double local effect; external exactly-once execution is never claimed.
- Only HMAC-authenticated fields and persisted provider references may select or mutate financial records; invalid HMAC never changes money.
- Authorization is not capture; v1 is Immediate Capture Only and any authorization-only/capture-child observation fails closed into a case.
- Mandatory actor + operation scoped idempotency keys for card initiation, quantity/financial cancellations, refunds and voids.
- Integer money (`BIGINT` cents, TS `bigint`), with legacy numeric fields kept consistent by checks and dual-field writes during transition.
- Approach B inventory: `Available = OnHand − Reserved − Allocated`; paid/COD-accepted `ALLOCATED` holds do not expire; no automatic release.
- Verified-but-unprocessable events remain durable and operator-visible; reconciliation cases report drift without silently editing counters.

```mermaid
flowchart LR
  Client[Customer/client] --> API[Express routes/controllers]
  Admin[Admin client] --> API
  API --> Checkout[Checkout service]
  API --> Pay[Payment services]
  API --> Cancel[Cancellation/fulfilment services]
  API --> Refund[Refund and Void services]
  Hook[Paymob POST webhook] --> Ingest[Webhook ingest service]

  Checkout --> DB[(PostgreSQL)]
  Pay --> DB
  Cancel --> DB
  Refund --> DB
  Ingest --> Inbox[(webhook_inbox)]
  Inbox --> Worker[Webhook processor]
  Worker --> Domain[Domain guards/state machines]
  Domain --> DB

  Pay --> Port[PaymentProvider port]
  Refund --> Port
  Recon[Reconciliation/inquiry services] --> Port
  Port --> Adapter[Paymob adapter]
  Adapter --> Paymob[Paymob APIs]

  Jobs[PostgreSQL leases/SKIP LOCKED/advisory locks] --- Worker
  Jobs --- Recon
  Jobs --- Expire[Expiry sweeper]
  Jobs --- Monitor[Fulfilment/COD/drift monitors]
  Recon --> Domain
  Domain --> Events[(payment_events append-only)]
```

| Area | Revision 1 decision |
|---|---|
| CARD lifecycle | Immediate Capture Only v1; `PENDING → PROCESSING → PAID → PARTIALLY_REFUNDED → REFUNDED` or `VOIDED`, plus `AUTHORIZED` fail-closed/case, `CANCELLED`/`EXPIRED`; late capture recorded/cased |
| Webhook trust | Verified HMAC + persisted attempt order ID; unsigned hints never mutate; rejected metadata only, bounded |
| COD | Payment `PENDING` until admin `confirm-cod` after all remaining quantities DELIVERED; unpaid fulfilment explicit; collection never touches stock |
| Inventory | Reserve at checkout; `ALLOCATED` at capture/COD acceptance; `CONSUMED` + stock decrement at `SHIPPED`; expired/paid holds never auto-released; SLA cases |
| Refunds/Voids | Separate tables/events; source transaction link; HTTP 2xx is at most ACCEPTED; completion needs verified evidence; collected COD is manual cash flow |
| Cancellations | Mandatory idempotency, stored result snapshot; block while CARD attempt payable/unresolved; late capture always cased |
| Jobs | PostgreSQL-backed leases, `SKIP LOCKED`, advisory lock for singleton sweeps; no Redis/broker |
| Compatibility | Existing routes/shapes preserved where safe; documented breaking changes for webhook/missing keys/cancel/conflict semantics |

# 2. Scope, Constraints, and Revalidation Findings

## 2.1 Scope and constraints

**In scope (design):** initiation/attempts, callbacks, state machines, COD, inventory, cancellations, refunds, voids, reconciliation, schema/DDL, transactions/locking, API contracts, jobs, observability/security, tests, migration, structure/roadmap.

**Out of scope:** full rewrite, ORM, multi-provider/multi-currency, saved cards/card tokens, instalments/wallets, marketplace payouts, post-delivery return/restock automation, chargeback automation, frontend code, real/sandbox provider calls during this revision.

**Constraints:** design-only until separate implementation approval; no source/migration/dependency/DB changes; preserve Express/pg/Zod/layers; never print credentials; config fails closed on missing or empty secrets.

## 2.2 Source-level revalidation

- **Repository:** reviewed against the committed backend source (Express 5, layered routes → controllers → services → repositories, raw `pg`, Zod); no test suite or migration runner in the repository.
- **Migrations:** `database/migrations/001_add_soft_delete_and_token_version.sql` is comment-only; `database(v2).txt` is the checked-in schema dump and may lag behind a live database.
- **Schema discovery:** target constraints and indexes are discovered from the PostgreSQL catalog (`pg_constraint`/`pg_indexes`) at migration time instead of assuming names; see §13 and §19. Each environment requires its own preflight verification.
- **Price/payment path audit:** product/cart/checkout/order/payment repositories and services read/write legacy `price`, `total_price`, `item_price`, `amount` and convert with `Number`/float math. All product create/update, cart calculation, checkout snapshot, order read and payment creation paths must move to cents with legacy consistency checks (Section 13).
- **Paymob docs:** developer docs reviewed read-only; contract findings are in Section 8. No sandbox experiment has been run; no assumption is "verified by captured evidence".

## 2.3 Corrections to Revision 0

1. Correlation no longer uses unsigned `next_payment_intention`/`merchant_order_id`; signed `order.id` must match the attempt's persisted `provider_intention_order_id`.
2. V1 capture scope explicitly Immediate Capture Only; auth/capture children are modelled but fail closed and cased.
3. Card initiation and cancellations require mandatory idempotency keys with actor + operation scope and stored result.
4. Refund completion no longer treats HTTP 2xx as `SUCCEEDED`; Void is a separate table/state/evidence path; COD collected refunds are explicit manual cash.
5. Active CARD attempts block cancellation; late capture after cancellation/expiry is always reconciled at payment level.
6. Inventory Paid/ALLOCATED holds and COD allocations do not expire; fulfilment/COD collection SLA monitors escalate only.
7. Rejected webhook deliveries store metadata only; verified raw retention is bounded/redacted; no raw HMAC signature stored.
8. Price validity requires all writers to maintain legacy and cents fields together under DB checks; synthetic legacy records are `LEGACY_BACKFILL` with preserved snapshots and cases.
9. Existing reservation quantity/expiry constraints are discovered from `pg_constraint` and explicitly replaced; the target DDL aligns all keys, checks, indexes, defaults and delete rules.

# 3. Current-System Gap Analysis and Preserved Architecture

Preserved: layered flow, raw parameterised SQL, custom errors/Zod/auth, existing successful routes and response shapes, PostgreSQL-only jobs. Confirmed gaps addressed: webhook trust/correlation, auth-vs-capture, initiation crash/idempotency, void/refund conflation, cancellation races/idempotency, inventory/COD lifecycle and SLA, refund/counter evidence, price consistency, migration legacy provenance, webhook flood/storage, missing DB/test invariants, and DDL/schema drift. Open decisions and provider assumptions are documented in §8.2, §8.4, and §22.3.
