# Architecture

## Overview

This repository contains a layered Express 5 + TypeScript backend backed by PostgreSQL. It uses `pg` directly with raw SQL, Zod for request validation, JWT for authentication, bcrypt for password hashing, and Paymob for card payments. There is no ORM and no dependency-injection container.

The backend is intentionally independent from the React application in `frontend/` (Vite + React + TypeScript + Tailwind; public product catalog and authentication foundation implemented so far). The frontend consumes HTTP endpoints and must not import backend modules.

## Runtime Entry Points

| File | Responsibility |
| --- | --- |
| `src/server.ts` | Loads environment variables, verifies the database connection with `SELECT 1`, starts `app.listen(process.env.PORT || 3000)`. |
| `src/app.ts` | Creates the Express app, mounts `express.json()`, mounts every router, and registers the global error handler. |
| `src/config/db.ts` | Creates the `pg.Pool` from `DB_*` environment variables. |
| `src/config/paymob.ts` | Reads Paymob environment variables. |

There is no CORS middleware, static file serving, cookie parser, rate limiter, or request logger. The only global body parser is `express.json()`.

## Request Lifecycle

```text
HTTP request
  -> src/app.ts mount
  -> src/routes/*.routes.ts
  -> auth            (verify Bearer JWT; sets req.user = { id, role })
  -> authorize       (optional role check)
  -> validate        (Zod: body, params, query; sets req.validated)
  -> controller      (HTTP status + JSON)
  -> service         (business rules, ownership, transactions)
  -> repository      (parameterized SQL)
  -> PostgreSQL
```

Failures are thrown as `AppError` subclasses (or PostgreSQL `DatabaseError`) and converted by `src/middlewares/global-error-handler.ts`.

## Layer Responsibilities

### Routes

Files in `src/routes/` declare paths and middleware chains only. They do not contain business logic. `src/app.ts` mounts them under these prefixes:

| Prefix | Router |
| --- | --- |
| `/` | `src/routes/index.routes.ts` |
| `/auth` | `src/routes/auth.routes.ts` |
| `/users` | `src/routes/users.routes.ts` |
| `/sellers` | `src/routes/sellers.routes.ts` |
| `/admin` | `src/routes/admins.routes.ts` |
| `/products` | `src/routes/products.routes.ts` |
| `/stores` | `src/routes/stores.routes.ts` |
| `/carts` | `src/routes/carts.routes.ts` |
| `/checkout` | `src/routes/checkouts.routes.ts` |
| `/orders` | `src/routes/orders.routes.ts` |
| `/payments/paymob` | `src/routes/paymob.routes.ts` |
| `/payments` | `src/routes/payment.routes.ts` |

### Middleware

| File | Behavior |
| --- | --- |
| `src/middlewares/auth.middleware.ts` | Requires `Authorization: Bearer <token>`, verifies the JWT, assigns `req.user`. Does not query the database. |
| `src/middlewares/authorize.middleware.ts` | Checks `req.user.role` against the allowed roles; otherwise throws `ForbiddenError`. |
| `src/middlewares/validate.middleware.ts` | Parses `{ body, params, query }` with a Zod schema, stores `result.data` in `req.validated`, and throws `BadRequestError` with field errors. It currently logs request data to the console. |
| `src/middlewares/global-error-handler.ts` | Maps `DatabaseError` codes and `AppError` subclasses to JSON responses. |
| `src/middlewares/canManageUser.middleware.ts` | Exists but is not mounted by any current route. |

### Controllers

Controllers in `src/controllers/` read `req.user` and `req.validated`, call one service, and set the HTTP status. Examples:

- `src/controllers/user.controller.ts` returns `201` for registration and `200` for profile operations.
- `src/controllers/cart.controller.ts` returns `201` for every successful add-item call, including when an existing item is merged.
- `src/controllers/product.controller.ts` returns `200` for create, update, delete, and visibility changes.
- `src/controllers/checkout.controller.ts` returns `201` for a created order.

### Services

Services in `src/services/` contain business rules and transaction boundaries. They also map database rows to camelCase response DTOs.

- `src/services/auth.ts` - login, password comparison, token generation.
- `src/services/user.service.ts` - registration, current user, profile, password, soft delete.
- `src/services/seller.service.ts` - seller application submission and retrieval.
- `src/services/admin.service.ts` - pending application review and approval/rejection transactions.
- `src/services/product.service.ts` - product CRUD, visibility, seller/public listings.
- `src/services/store.service.ts` - public store product listing.
- `src/services/cart.service.ts` - cart reads and locked cart mutations.
- `src/services/checkout.service.ts` - transactional checkout and order/payment creation.
- `src/services/order.service.ts` - order listing/detail, status transitions, cancellation.
- `src/services/payment.service.ts` - card intention start, COD confirmation, payment status.
- `src/services/paymob.service.ts` - outbound Paymob intention request.
- `src/services/paymob-webhook.service.ts` - webhook validation, HMAC verification, payment finalization.

### Repositories

Repositories in `src/repositories/` contain raw SQL. Functions that receive a `PoolClient` are designed to run inside a caller-managed transaction; functions that use `pool` run independently.

Key files:

- `src/repositories/user.repository.ts`
- `src/repositories/seller.repository.ts`
- `src/repositories/admin.repository.ts`
- `src/repositories/product.repository.ts`
- `src/repositories/store.repository.ts`
- `src/repositories/cart.repository.ts`
- `src/repositories/checkout.repository.ts`
- `src/repositories/address.repository.ts`
- `src/repositories/order.repository.ts`
- `src/repositories/orderItems.repository.ts`
- `src/repositories/payment.repository.ts`
- `src/repositories/paymob-webhook.repository.ts`
- `src/repositories/inventoryReservation.repository.ts`

## Module Flows

### Authentication and Users

1. `POST /auth/register` validates `fullname`, `email`, and `password`, hashes the password with bcrypt, inserts a user with the default `CUSTOMER` role, and returns the user plus a JWT.
2. `POST /auth/login` finds a non-deleted user by email, compares the password hash, and returns the user plus a JWT.
3. `GET /users/me` uses the token's `id`, loads the user, and returns it. A deleted user produces `404`.
4. `PATCH /users/me` updates `full_name` and/or `email`; duplicate email produces `409`.
5. `PATCH /users/me/password` verifies the old password and replaces the hash. It does not revoke existing tokens.
6. `DELETE /users/me` sets `deleted_at = NOW()`. It does not revoke existing tokens.

### Seller Onboarding

`POST /sellers` runs in a transaction (`src/services/seller.service.ts`):

1. Lock the user row (`FOR UPDATE`).
2. Reject if the user is already a `SELLER`, has a `PENDING` application, or has an `APPROVED` application.
3. If the last application was `REJECTED`, delete the old seller profile; cascading deletes remove the old store.
4. Insert a `seller_profiles` row with status `PENDING`.
5. Insert a `stores` row with status `PENDING`.
6. Commit and return `{ message, user, seller, store }`.

The user's role stays `CUSTOMER` until an admin approves the application.

Admin approval (`src/services/admin.service.ts`) runs in a transaction:

1. Lock/read the seller profile, store, and user.
2. Require seller status `PENDING`.
3. Set seller status `APPROVED`, store status `OPEN`, and user role `SELLER`.
4. Commit.

Rejection sets seller status and store status to `REJECTED`; it does not change the user role and records no reason.

### Products

- Public listing (`GET /products`) joins products to stores and filters `p.is_hidden = false`, `p.deleted_at IS NULL`, `s.status = 'OPEN'`, and `s.deleted_at IS NULL`.
- Public detail (`GET /products/:productId`) applies the same visibility rules and returns `404` if the product is hidden, deleted, or belongs to a non-open store.
- Seller listing (`GET /products/me`) joins user -> seller profile -> store -> product, includes hidden products, and applies the optional `isHidden` filter.
- Create/update/visibility require the seller's store to be `OPEN`.
- Delete is a soft delete and does not require the store to be open.
- Ownership is checked by comparing the product's `store_id` with the seller's store; ownership conflicts return `409`.

### Cart

- One cart per user; the cart row is created lazily on first add.
- `GET /carts` returns an empty cart shape when no cart exists.
- Add/update/remove/clear mutations run in a transaction and lock the cart row.
- Add validates the product through the public product service (so hidden, deleted, or non-open-store products are `404`) and checks raw product quantity.
- Update replaces quantity and checks raw product quantity from the joined product row.
- Cart reads do not filter hidden/deleted products or non-open stores, so stale items can remain visible until checkout.
- Cart totals are computed from current product prices, not stored snapshots.

### Checkout

`POST /checkout` (`src/services/checkout.service.ts`) runs one transaction:

1. Lock the user's cart.
2. Verify the address belongs to the user (`addresses.id` + `user_id`).
3. Lock all products in the cart.
4. Reject hidden/deleted products.
5. Compute available stock as `products.quantity - active, unexpired inventory reservations`.
6. Reject insufficient stock.
7. Verify every store is `OPEN` and not deleted.
8. Compute `totalPrice = sum(product.price * requested_quantity)`.
9. Insert the order (status defaults to `ACTIVE`).
10. Insert order items with the current price snapshot (status defaults to `PENDING`).
11. Insert inventory reservations expiring in 15 minutes.
12. Delete the checked-out cart items.
13. Insert a payment row (`PENDING`, method `COD` or `CARD`, currency default `EGP`).
14. Commit and return order, order items, and payment.

There is no shipping, tax, discount, or idempotency key.

### Card Payment and Paymob

`POST /payments/:paymentId/card-intention` (`src/services/payment.service.ts`) has three phases:

1. **Database phase:** lock the payment/order/address/items data, require `CARD` and `PENDING`, check reservation expiry, verify payment amount equals order total and item totals, mark payment `PROCESSING`, commit.
2. **External phase:** call Paymob `POST {PAYMOB_BASE_URL}/v1/intention/` with amount in cents, currency, integration ID, items, billing data, customer, `notification_url`, and `redirection_url` (`src/services/paymob.service.ts`).
3. **Persistence phase:** store `provider = 'PAYMOB'` and `provider_intention_id`; return `{ paymentId, clientSecret }`.

If the reservation has expired, the payment is marked `EXPIRED`, active reservations are expired, and the request returns `409`. If Paymob intention creation or local persistence fails, the payment is reset to `PENDING` where possible.

### Paymob Webhook

`POST /payments/paymob/webhook?hmac=...` (`src/services/paymob-webhook.service.ts`):

1. Validate the payload with `paymobTransactionWebhookSchema`.
2. Verify the HMAC-SHA512 signature in constant time (`src/utils/paymob/verify-paymob-hmac.ts`).
3. Find the local payment by `provider_intention_id` with `provider = 'PAYMOB'`.
4. Verify amount and currency.
5. Handle already closed payments idempotently.
6. On a successful non-pending transaction: mark payment `PAID`, consume active reservations, decrease product stock.
7. On a failed non-pending transaction: reset payment to `PENDING` so the customer can retry.
8. Return `200` with an empty/`OK` response; errors are thrown to the global handler.

There is no background job for reservation expiry. Expiry is checked lazily by payment status and card-intention calls.

### Orders

- `GET /orders` returns only the authenticated user's orders.
- `GET /orders/:orderId` returns only an order owned by the authenticated user and paginates its items.
- Seller item-status updates require the order item's product to belong to the seller's store. Allowed transitions are in `src/constants/allowed-status.transactions.ts`:
  - `PENDING -> CONFIRMED`
  - `CONFIRMED -> PROCESSING`
  - `PROCESSING -> SHIPPED`
  - `SHIPPED -> DELIVERED`
  - `PENDING | CONFIRMED | PROCESSING -> CANCELLED`
- Customer cancellation sets the order to `CANCELLED`, cancels non-delivered items, cancels a `PENDING`/`PROCESSING` payment, and releases active reservations. It refuses if any item is delivered or the payment is `PAID`.

## Cross-Cutting Conventions

- **Validation:** Zod schemas validate `body`, `params`, and `query`; unknown object keys are stripped by default.
- **DTO mapping:** database snake_case rows are mapped to camelCase response fields in services.
- **Sorting:** only columns in `src/constants/allowed-sorting.ts` are accepted; user input never becomes an SQL identifier.
- **Transactions:** multi-write flows use explicit `BEGIN`/`COMMIT`/`ROLLBACK` and row locks.
- **Errors:** typed errors are formatted centrally. Unknown routes fall through to Express's default HTML 404.
- **Money:** `numeric(10,2)` values arrive from `pg` as strings. Most services convert with `Number()`, but the store-products endpoint does not.

## Architectural Boundaries and Gaps

- The backend has no addresses router, even though checkout requires an address ID.
- The backend has no seller order-list route, so seller order management depends on an externally known `orderItemId`.
- The backend has no admin order/payment-list route, so COD confirmation depends on an externally known `paymentId`.
- The backend has no product image or category listing routes; `product_images` is unused.
- The backend has no public store metadata endpoint and product detail omits `storeId`.
- The backend has no refresh-token or token-revocation mechanism.
- No CORS layer exists; browser clients need a proxy (the frontend Vite dev proxy covers development) or a future CORS change.
- No test suite or migration runner is configured.

See `docs/CURRENT_STATUS.md` for the blocker list and `docs/FRONTEND_PLAN.md` for the frontend impact.
