# Technical Design Document — Payment Domain Refactor (Revision 1.2)

**Status:** Proposed design-only — **NOT implemented**. No application source, migrations, dependencies, database state, or Paymob endpoint was changed or called. Every endpoint, table, constraint, and behavior described in this design is a proposal, not current backend behavior; see [docs/API_CONTRACT.md](../API_CONTRACT.md) for the implemented contract.

**Document version:** 1.2 — design subset for review. **Previous:** Revision 1 (overall architecture reviewed in principle; targeted findings and cross-cutting items addressed in this design).

**Scope:** Design refactor of the payment domain of this E-Commerce backend (Node.js, Express 5, TypeScript, `pg`, PostgreSQL, Paymob), preserving the existing layered architecture, checkout, orders, cart and inventory modules.

**Non-goals:** full rewrite, ORM, multi-currency/multi-provider routing, PCI card-data storage, saved cards, marketplace payouts, chargeback automation, post-delivery returns automation, frontend code changes, and any real/sandbox payment request during this revision.

---

## Organisation

| File | Sections |
|---|---|
| `01-summary-scope-revalidation.md` | 1 Executive summary · 2 Scope, constraints, revalidation · 3 Gap analysis |
| `02-architecture-domain-model.md` | 4 Architecture and components · 5 Domain model and invariants |
| `03-state-machines.md` | 6 Payment, attempt, order, fulfilment, reservation, refund and void state machines |
| `04-initiation-provider-boundary.md` | 7 Initiation reliability, idempotency and recovery · 8 Paymob provider boundary and assumptions |
| `05-inventory-fulfillment-cod.md` | 9 Inventory, COD, fulfilment, SLA and escalation policy |
| `06-webhook-inbox.md` | 10 Webhook trust boundary, ingest, correlation and processing |
| `07-refunds-cancellations-reconciliation.md` | 11 Cancellations, refunds and voids · 12 Reconciliation, recovery and compensation |
| `08-data-model-money.md` | 13 Money strategy, price/path consistency, tables and draft DDL |
| `draft-ddl.sql` | Draft target DDL only — not a migration, not executed |
| `09-transactions-idempotency.md` | 14 Transactions, lock ordering and idempotency |
| `10-api-contracts.md` | 15 API contracts (proposed design, not implemented) |
| `11-jobs-observability-security.md` | 16 Background jobs and coordination · 17 Observability, security and operations |
| `12-testing-migration.md` | 18 Test strategy · 19 Migration, backfill and compatibility |
| `13-structure-roadmap-risks.md` | 20 Structure · 21 Roadmap and gates · 22 Risks, self-review and open questions · 23 Recommendation |

Diagrams are Mermaid (`flowchart`, `sequenceDiagram`, `stateDiagram-v2`).

---

## Revision 1 decision summary

1. **In-place refactor**, same layers, raw SQL repositories, no ORM; money is `BIGINT` minor units (`*_cents`) and TypeScript `bigint`.
2. **Webhook trust:** only HMAC-authenticated fields plus locally persisted provider references may select or mutate financial records. Signed `order.id` must equal the attempt's persisted `provider_intention_order_id`; signed amount, currency and integration must match. Unsigned `merchant_order_id`, `payment_key_claims`, `next_payment_intention` and unsigned `is_live` are hints only. Invalid HMAC never mutates money.
3. **Capture scope:** v1 is **Immediate Capture Only**, contingent on sandbox E17 proving the configured integration/callback pattern. Authorization-only success is stored and cased, never `PAID`, never allocated, never shippable. Capture/void/refund completion needs explicit verified evidence, never HTTP 2xx or generic `success=true` alone.
4. **Initiation reliability:** mandatory `Idempotency-Key` scoped to authenticated customer + operation, stored fingerprint, DB uniqueness, replay of prior result, conflict on different payload. No second provider call on ambiguity; `UNKNOWN` is reconciled by trusted inquiry/evidence. Authenticated active-attempt retrieval endpoint is read-only and never reveals a secret for expired/terminal/superseded/unknown attempts.
5. **Cancellations:** mandatory actor/operation scoped idempotency keys and stored result snapshots for item and order cancellations. CARD cancellation is blocked while any payable or unresolved attempt exists; no provider intention-cancel API is assumed. Late capture remains a first-class case.
6. **Inventory/COD:** Approach B; `Available = OnHand − Reserved − Allocated`; only `SHIPPED` decrements physical stock; paid/COD-accepted `ALLOCATED` holds never expire or auto-release. Delayed fulfilment and COD collection are monitored and escalated, never auto-cancelled/refunded.
7. **Refunds and voids:** separate tables, lifecycles, evidence and events. Refund links to one source capture (applied capture, duplicate capture or COD cash collection); collected-COD refunds are an explicit `MANUAL_CASH` requested/approved/completed flow and never call Paymob. Void is full-amount only and affects authorization or captured transaction, never refund counters.
8. **Price consistency:** all product/cart/checkout/order/payment write paths maintain legacy and cents fields together under DB equivalence checks until the contract migration drops legacy fields; all calculations use cents.
9. **Legacy provenance:** synthetic legacy attempt/transaction rows are marked `LEGACY_BACKFILL`, preserve original identifiers/timestamps/status in an immutable snapshot, fabricate no callback/evidence, and receive reconciliation cases; cutover aborts on unclassified anomalies.
10. **Webhook security and DDL:** size limits, rate limiting, metadata-only rejected deliveries, separate retention, redaction, structured monitoring; draft DDL is reconciled with the target schema using catalog discovery (including quantity and expiry constraints on reservation rows), explicit indexes/checks, source links, capture evidence, append-only events and RESTRICT deletes.

**Open items:** business decisions and Paymob sandbox assumptions listed in this design (§8.2, §8.4, §22.3) remain unverified; no code, migration, schema change, dependency change, or Paymob request has been made.

