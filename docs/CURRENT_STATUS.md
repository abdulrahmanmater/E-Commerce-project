# Current Status

Snapshot date: 2026-12-28. Backend verified against `src/` at commit `a432471`; frontend verified against the working tree at commit `d249227` including the uncommitted auth foundation and API client changes.

## Verification

| Check | Result |
| --- | --- |
| Backend `npx tsc --noEmit` | Passes |
| Backend test suite | None configured |
| Backend lint/format scripts | None configured |
| Migration runner | None configured |
| Frontend scaffold | Implemented; Vite + React + TypeScript + Tailwind app in `frontend/` |
| Frontend type check | `npx tsc -b` passes (no `typecheck` script; `npm run build` runs `tsc -b && vite build`) |
| Frontend build | `npm run build` succeeds |
| Frontend lint script | `npm run lint` (`eslint .`) exists |
| Frontend tests | None configured; auth foundation has no automated test coverage |
| Documentation structure | Created under `docs/` and `AGENTS.md` files |

## Frontend Modules

| Area | Status | Implemented | Missing / limitations |
| --- | --- | --- | --- |
| Scaffold and tooling | Implemented | Vite 8, React 19, TypeScript 6, Tailwind CSS v4, ESLint, `/api` dev proxy to `localhost:3000`. | No production proxy/CORS setup; no `typecheck` or test script. |
| Routing | Partial | `createBrowserRouter` + `RouterProvider`: `/` product listing, `/products/:productId` product details, `*` not found. | No layouts, guards, auth, cart, checkout, orders, seller, admin, store details, or `/products` routes. |
| API client | Implemented | `src/lib/api.ts`: `apiRequest<T>()` with automatic Bearer injection from `localStorage` token, `auth: false` opt-out, `skipUnauthorizedEvent`, `401` -> `auth:unauthorized` event, JSON/`FormData` bodies, `204` handling, invalid-JSON and empty-response errors, `ApiError` (`status`, `message`, `data`). | No `errors[]` normalization or field-error extraction; no `httpStatus`. |
| Authentication foundation | Implemented | `localStorage` token key `ecommerce_access_token`; JWT `exp` validation; session restore on startup via `GET /users/me`; `AuthProvider`/`AuthContext`/`useAuth` with `user`, `accessToken`, `isAuthenticated`, `isLoading`, `login`, `register`, `logout`; expiry re-check on tab visibility; `auth:unauthorized` clears session; roles `CUSTOMER`/`SELLER`/`ADMIN`. | No Login/Register pages, forms, route guards, role-based navigation, redirect to `/login`, or auth UI. `AuthProvider` is mounted but unused by pages. No tests. |
| Auth API services | Implemented | `loginRequest` (`POST /auth/login`, `auth: false`), `registerRequest` (`POST /auth/register`, `auth: false`), `getCurrentUser` (`GET /users/me`, explicit Bearer header, `skipUnauthorizedEvent: true`); typed credentials and responses. | No profile/password/logout service calls. |
| Products listing | Implemented | Home page product grid with `?page=` pagination (`limit=5`), `keepPreviousData`, loading/error/out-of-range states, Previous/Next controls. | No search, category, sorting, price filters, images, or EGP formatting. |
| Product details | Implemented | `GET /products/:productId` page with loading, invalid-ID, 404, generic error, and success states. | No store link, images, or categories; price unformatted; date uses `toLocaleDateString()`. |
| TanStack Query | Implemented | `QueryClientProvider` in `main.tsx`; `useProducts` and `useProduct` hooks. | No mutations/invalidation yet. |
| Auth UI and guards | Not started | Auth foundation only: token persistence, session restore, context/provider, API services. | No Login/Register pages, route guards, role-based navigation, profile/logout UI, or session handling in pages. |
| Cart, checkout, orders, seller, admin | Not started | — | Blocked or pending as described in `docs/FRONTEND_PLAN.md`. |

## Backend Modules

| Module | Status | Implemented | Missing / limitations |
| --- | --- | --- | --- |
| Auth | Implemented | Register, login, bcrypt, 30-minute JWT, Bearer middleware. | No refresh, logout, email verification, password reset, rate limiting, or token revocation. |
| Users | Implemented | Current user, update name/email, change password, soft delete. | No address book; password/delete do not revoke tokens; user soft-delete schema drift. |
| Seller onboarding | Implemented | Apply with seller + store, view own application, reapply after rejection. | `nationalIdImage` is a URL string; no upload; no rejection reason; no notifications. |
| Admin seller applications | Implemented | List pending, detail, approve, reject. | Pending only; no pagination/filter/history; detail returns 404 after review; admin must be seeded. |
| Products | Implemented | Public list/detail, seller list, create, update, soft delete, visibility. | No images, categories assignment, search, or store ID in detail; public list ignores `isHidden`. |
| Stores | Partial | Public store products listing; store status in seller/admin responses. | No public store metadata, no store update, no store list; `price` returned as a string. |
| Categories | Partial | Category name filter via `product_categories` / `categories`. | No category CRUD or list endpoint; no product-category assignment endpoint. |
| Cart | Implemented | Get cart, add, update quantity, remove item, clear cart, totals. | No images; stale hidden/deleted items remain; stock check is not reservation-aware. |
| Checkout | Implemented but blocked for UI | Transactional order creation, reservations, cart clear, payment creation. | No addresses API; no shipping/tax/discount; no idempotency key. |
| Orders | Implemented | Own order list/detail, item pagination, cancel, seller item-status transitions. | No seller order list/detail; no admin order list; detail lacks product names/images/address/payment. |
| Payments | Implemented | Card intention via Paymob, COD confirmation, payment status polling, reservation expiry. | No admin payment list; no refund; no retry-payment endpoint for an expired order; COD reservation expiry not checked at confirmation. |
| Paymob webhook | Implemented | HMAC-SHA512 verification, payload validation, amount/currency checks, idempotent handling, stock decrease. | No background reconciliation job; failures only logged for manual review. |
| Images / uploads | Missing | `product_images` table exists. | No product image fields, upload endpoint, or static serving; seller image is a URL string. |
| Admin operations | Minimal | Pending seller applications only. | No user management, order list, payment list, COD discovery, dashboard stats. |
| Tests | Missing | None. | No unit, integration, or end-to-end tests. |

## P0 Blockers

1. **Database schema drift:** `database(v2).txt` has no `users.deleted_at`; source queries use it; `database/migrations/001_add_soft_delete_and_token_version.sql` is empty. Verify the live database and resolve before relying on a fresh import.
2. **Address API:** `POST /checkout` requires `addressId`; there is no way for a customer to list or create addresses through the API.
3. **Seller order listing:** `PATCH /orders/order-items/:orderItemId/status` exists, but no seller endpoint lists order items or orders containing the seller's products.
4. **Admin order/payment listing:** `PATCH /payments/:paymentId/confirm-cod` exists, but no admin endpoint lists payments/orders to discover `paymentId`.
5. **Admin bootstrap:** No API creates an `ADMIN`. An admin user must be seeded directly in the database.
6. **CORS/proxy decision:** The backend has no CORS middleware. The Vite dev proxy (`/api` -> `http://localhost:3000`) is configured in `frontend/vite.config.ts`; production still needs a same-origin reverse proxy.

## P1 Gaps

- Product detail lacks `storeId`, images, and categories; no category list or search.
- Order detail lacks product names/images, store, address, payment ID/status.
- `paymentId` is returned only at checkout; order list/detail do not expose it.
- Seller cannot fetch a hidden product by ID from a seller-specific endpoint; `/products/me` is the available source.
- Store information is read-only; no store update endpoint.
- Seller application has no rejection reason or history.
- `GET /stores/:storeId/products` returns `price` as a string.
- Unknown routes return HTML 404 instead of the JSON error envelope.
- `src/middlewares/validate.middleware.ts` logs request bodies, including passwords.
- No refresh/revocation; role changes are stale in existing JWTs.

## P2 Gaps

- No shipping, tax, discount, or coupon calculation.
- No refunds, cancellations by admin, or reconciliation jobs.
- No product variants, inventory history, or low-stock reporting.
- No seller/admin analytics.
- No migration runner, seed scripts, or test suite.
- README still contains stale sections and incorrect examples.

## Immediate Next Steps

1. Verify the live database has `users.deleted_at`; if not, prepare a reviewed migration and update the dump/docs.
2. Seed an admin user for local development.
3. Configure a production reverse proxy for `/api` (dev proxy already exists in `frontend/vite.config.ts`).
4. Add the address API before building checkout.
5. Add seller order listing and admin order/payment listing before building those portals.
6. Continue the frontend: add Login/Register pages, layouts, and role-aware guards on top of the existing `AuthProvider` (`localStorage` token key `ecommerce_access_token`, session restore via `GET /users/me`, `auth:unauthorized` handling), then store details, cart, seller products, and admin application review.
