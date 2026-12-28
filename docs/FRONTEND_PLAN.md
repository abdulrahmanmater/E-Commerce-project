# Frontend Plan

## Decision

Create a separate React application in `frontend/` using:

- React 19
- TypeScript 6
- Vite 8
- Tailwind CSS v4 (`@tailwindcss/vite`)
- React Router 7 (implemented)
- TanStack Query 5 (implemented)
- React Hook Form and Zod (installed, not used yet)

The Express + TypeScript + PostgreSQL backend remains independent. The frontend consumes HTTP endpoints documented in `API_CONTRACT.md` and must not import backend source.

Current status (2026-12-28): the frontend is scaffolded and partially implemented. The public product catalog works: product listing with pagination at `/` and product details at `/products/:productId`, backed by a typed API client and TanStack Query. The authentication foundation is implemented (token storage in `localStorage`, JWT expiry checks, session restore via `GET /users/me`, `AuthProvider`/`useAuth`, `auth:unauthorized` handling), but there are no Login/Register pages, route guards, or auth UI yet. Cart, checkout, orders, seller, and admin features are not started.

## Current Frontend Implementation

What exists in `frontend/src/` today:

- `app/router.tsx` - `createBrowserRouter` with `/` -> `HomePage`, `/products/:productId` -> `ProductDetailsPage`, `*` -> `NotFoundPage`. `App.tsx` renders `RouterProvider`. There are no layouts or route guards.
- `main.tsx` - `StrictMode`, `QueryClientProvider` with a default `QueryClient`, `AuthProvider`, and the global `index.css` import.
- `index.css` - `@import "tailwindcss";`. `vite.config.ts` registers `@vitejs/plugin-react`, `@tailwindcss/vite`, and the dev proxy `/api` -> `http://localhost:3000` with the `/api` prefix rewritten away.
- `lib/api.ts` - `apiRequest<T>(endpoint, options)` and `ApiError`. Base URL is `import.meta.env.VITE_API_BASE_URL ?? "/api"`. Supports `FormData` and string/JSON bodies, automatic Bearer token injection from `auth-token.ts` by default, `auth: false` for public calls, explicit `token` override, `skipUnauthorizedEvent`, `204` empty responses, JSON parsing of text responses, `ApiError` with `status`/`message`/`data`, and invalid-JSON/empty-response errors.
- `lib/auth-token.ts` - `localStorage` access-token helpers under `ecommerce_access_token`: `setAccessToken`, `getAccessToken` (clears expired tokens), `clearAccessToken`, `isAccessTokenExpired` (JWT `exp` check).
- `features/auth/` - `types.ts`, `auth-service.ts` (`loginRequest`, `registerRequest`, `getCurrentUser`), `auth-context.ts` (`AuthContext`), `AuthContext.tsx` (`AuthProvider`), `useAuth.ts` (`useAuth`). Details are in the Auth Provider section below.
- `lib/AuthContext.tsx` - empty, unused leftover file; the active provider is `features/auth/AuthContext.tsx`.
- `features/products/` - `types.ts` (`Product`, `Store`, `ProductWithStore`, `Pagination`, `ProductListResponse`, `ProductDetails`), `hooks/useProducts.ts`, `hooks/useProduct.ts`, `components/ProductCard.tsx`.
- `pages/HomePage.tsx` - product listing with `?page=` pagination. Validates `page` as a positive integer and resets invalid values to page 1. Fetches `GET /products?page=<page>&limit=5` via `useProducts(page)` (query key `["products", page]`, `keepPreviousData`). Shows loading and error states, an in-page "Page not found" state when `page > totalPages`, a "Loading next page..." indicator while previous data is shown, a responsive `ProductCard` grid, and Previous/Next controls driven by `hasPreviousPage`/`hasNextPage`.
- `pages/ProductDetailsPage.tsx` - validates `:productId` as a positive integer, then fetches `GET /products/:productId` via `useProduct(id)` (query key `["product", productId]`). Shows "Product Not Found" for invalid IDs or `404` `ApiError`, "Something Went Wrong" for other errors, and a details view with name, stock badge, description, price, quantity, store name, and creation date.
- `components/`, `features/` (other than products), and `types/` are present but empty.

Not implemented yet: login/register pages and forms, auth UI, route guards, role-based navigation, redirect-to-login on `401`, layouts, separate `/products` listing route, store details, cart, checkout, orders, profile, seller application/portal, admin portal, Paymob callback, EGP/Intl formatting, and error-field normalization (`errors[]`). Authentication has no automated tests and is not wired into any page yet.

### Authentication Foundation (Implemented)

Files and responsibilities:

- `src/lib/auth-token.ts` - token persistence and JWT expiry check. Storage key `ecommerce_access_token` in `localStorage`. `getAccessToken()` clears and returns `null` for missing/malformed/expired tokens. `isAccessTokenExpired()` decodes the JWT payload and compares `exp` with `Date.now()`; missing/invalid `exp` counts as expired.
- `src/features/auth/types.ts` - `UserRole` (`CUSTOMER` | `SELLER` | `ADMIN`), `AuthUser`, `AuthResponse`, `CurrentUserResponse`, `LoginCredentials`, `RegisterCredentials`.
- `src/features/auth/auth-service.ts` - `loginRequest` (`POST /auth/login`), `registerRequest` (`POST /auth/register`) both with `auth: false`; `getCurrentUser` (`GET /users/me`) with explicit `Authorization: Bearer <token>` and `skipUnauthorizedEvent: true`.
- `src/features/auth/auth-context.ts` - `AuthContext` and `AuthContextValue` (`user`, `accessToken`, `isAuthenticated`, `isLoading`, `login`, `register`, `logout`).
- `src/features/auth/AuthContext.tsx` - `AuthProvider`: state, mount-time session restore from `localStorage` via `GET /users/me`, login/register persistence, logout cleanup, `auth:unauthorized` listener, tab-visibility JWT expiry re-check, and a full-screen "Loading..." placeholder while `isLoading`.
- `src/features/auth/useAuth.ts` - `useAuth()` consumer that throws if used outside `AuthProvider`.
- `src/lib/AuthContext.tsx` - empty, unused leftover; not imported anywhere.

Auth API contract used by the frontend (verified against `docs/API_CONTRACT.md` and backend source):

| Endpoint | Auth | Request body | Success response |
| --- | --- | --- | --- |
| `POST /auth/register` | Public | `{ fullname, email, password }` (`fullname` 3-100 chars, valid email, password 8-128 chars) | `201` `{ message, user: { id, fullName, email, role }, tokens: { accessToken } }`; new users get `CUSTOMER`; `409` duplicate email |
| `POST /auth/login` | Public | `{ email, password }` | `200` `{ message, user: { id, fullName, email, role }, tokens: { accessToken } }`; `401` invalid credentials |
| `GET /users/me` | Bearer token | none | `200` `{ message, user: { id, fullName, email, role } }`; `401` invalid/expired token; `404` missing or soft-deleted user |

Access tokens are signed by the backend with a 30-minute lifetime (`expiresIn: "30m"` in `src/utils/jwt.ts`). There is no refresh token or logout endpoint.

Integration status: `AuthProvider` is mounted in `main.tsx` inside `QueryClientProvider`, so it wraps the router. No page calls `useAuth` yet; product pages remain public and do not render login/logout state. Product queries call `apiRequest` without options, so `auth` defaults to `true` and a stored token is attached when present even though `GET /products` and `GET /products/:productId` are public. A `401` on those requests would emit `auth:unauthorized` and clear the session. There is no redirect to `/login` after logout/unauthorized because no login route exists.

Known implementation details to revisit: `ProductCard` nests an `<article>` inside another `<article>`; prices are rendered as raw numbers rather than EGP `Intl.NumberFormat`; the details page uses `toLocaleDateString()` rather than `Intl.DateTimeFormat`; there is no `typecheck` or `test` script in `frontend/package.json` (`npm run build` runs `tsc -b && vite build`, and `npm run lint` runs `eslint .`).

## Backend Readiness Summary

| Area | Readiness | Notes |
| --- | --- | --- |
| Auth and current user | Ready | Login, register, `/users/me`, profile, password, delete. No refresh. |
| Public catalog | Partial | Product list/detail and store products exist. No search, category list, images, or store metadata. |
| Cart | Ready | Full cart CRUD. No product images; stale items possible. |
| Checkout | Blocked | Requires `addressId`, but no address API exists. |
| Card payment | Partial | Intention endpoint exists. Frontend must build the Paymob iframe URL and poll status. |
| COD | Partial | Checkout creates `PENDING` COD payment. Admin confirmation endpoint exists but no admin list to discover `paymentId`. |
| Customer orders | Partial | List/detail/cancel exist. Detail lacks product names/images/address/payment ID. |
| Seller products | Ready | List, create, update, delete, visibility. No images/categories. |
| Seller orders | Blocked | Status update endpoint exists, but no seller order list/detail to obtain order item IDs. |
| Seller store info | Read-only | `GET /sellers/me` exposes store name/status. No update endpoint. |
| Seller application | Partial | Submit and read status. `nationalIdImage` is a URL string; no upload. |
| Admin applications | Ready | List/detail/approve/reject for `PENDING` only. No history/rejection reason. |
| Admin dashboard/orders/payments | Missing | No stats, order list, payment list, user list, or COD discovery. |

## Proposed Route Map

Status column: **Implemented** means the route exists in `frontend/src/app/router.tsx`; **Planned** means not built yet.

| Portal | Route | Page | Access | Status |
| --- | --- | --- | --- | --- |
| Public | `/` | Home (currently the product listing) | Public | Implemented |
| Public | `/products` | Product listing | Public | Planned; listing currently lives at `/` |
| Public | `/products/:productId` | Product details | Public | Implemented |
| Public | `/stores/:storeId` | Store details | Public | Planned |
| Public | `/login` | Login | Guest | Planned |
| Public | `/register` | Registration | Guest | Planned |
| Customer | `/cart` | Cart | Authenticated | Planned |
| Customer | `/checkout` | Checkout | Authenticated; blocked by address API | Planned |
| Customer | `/orders` | Orders | Authenticated | Planned |
| Customer | `/orders/:orderId` | Order details | Authenticated; owner | Planned |
| Customer | `/profile` | Profile | Authenticated | Planned |
| Customer | `/seller/apply` | Seller application | Authenticated customer | Planned |
| Payment | `/payment/callback` | Paymob return handler | Authenticated; matches `PAYMOB_REDIRECTION_URL` | Planned |
| Seller | `/seller` | Seller dashboard | `SELLER` | Planned |
| Seller | `/seller/products` | Products management | `SELLER` | Planned |
| Seller | `/seller/products/new` | Create product | `SELLER` | Planned |
| Seller | `/seller/products/:productId/edit` | Edit product | `SELLER` | Planned |
| Seller | `/seller/orders` | Orders management | `SELLER`; blocked by missing listing | Planned |
| Seller | `/seller/store` | Store information | `SELLER`; read-only | Planned |
| Admin | `/admin` | Admin dashboard | `ADMIN`; minimal | Planned |
| Admin | `/admin/seller-applications` | Seller applications | `ADMIN` | Planned |
| Admin | `/admin/seller-applications/:userId` | Application details | `ADMIN` | Planned |
| Catch-all | `*` | Not found | Public | Implemented |

`/payment/callback` is a proposed route name; the actual path must match the backend's `PAYMOB_REDIRECTION_URL`.

## Public Storefront

In the portal sections below, "Backend support" / "Implemented" / "Missing" describe backend endpoint capabilities unless a "Frontend status" line says otherwise. Frontend pages not marked as implemented are planned only.

### Home

- **Endpoints:** `GET /products?page=<page>&limit=5` (implemented on the page); `GET /products` supports `sorting`, `sortOrder`, and other catalog filters but the page does not pass them yet.
- **Backend support:** product list, price, description, store name, pagination.
- **Frontend status:** Implemented as the product listing with pagination (`?page=` query parameter, Previous/Next controls, placeholder loading indicator, in-page "Page not found" for out-of-range pages).
- **Missing:** banners, featured collections, category list, search, product images; separate `/products` route.
- **Notes:** There is no home-content endpoint. Keep the page useful with catalog sections only.

### Products

- **Endpoints:** `GET /products` with `page`, `limit`, `category`, `sorting`, `sortOrder`, `minPrice`, `maxPrice`.
- **Backend support:** pagination, category filter by exact name, price range, sorting.
- **Frontend status:** Not built as a separate page. The listing currently lives at `/` and only uses `page` and a fixed `limit=5`.
- **Missing:** search, category discovery endpoint, image URLs, stock filter.
- **Notes:** `category` must match an existing lowercased category name. Do not hardcode categories unless seeded data is known. `isHidden` is ignored publicly.

### Product Details

- **Endpoints:** `GET /products/:productId`.
- **Backend support:** name, price, quantity, description, store name, timestamps.
- **Frontend status:** Implemented at `/products/:productId` with loading, invalid-ID, 404, generic error, and success states, plus a link back to `/`.
- **Missing:** `storeId`, images, categories, seller information; EGP price formatting; `Intl.DateTimeFormat` for dates.
- **Notes:** Because `storeId` is absent, a direct product-detail visit cannot reliably link to `/stores/:storeId`. Link to the store only when the product came from a listing response that included `store.id`.

### Store Details

- **Endpoints:** `GET /stores/:storeId/products` with product query parameters.
- **Implemented:** store name/status and paginated visible products.
- **Missing:** dedicated store metadata, store description/logo, store ID from product detail.
- **Notes:** `price` in this response is a numeric string; normalize it before display. A non-open store returns `409`; missing store returns `404`.

### Login and Registration

- **Endpoints:** `POST /auth/login`, `POST /auth/register`, `GET /users/me`.
- **Backend support:** email/password auth, immediate access token, current-user bootstrap. Access token lifetime is 30 minutes.
- **Frontend status:** Not built. Only the service functions (`loginRequest`, `registerRequest`, `getCurrentUser`), types, and `AuthProvider` login/register/logout methods exist; there are no forms, pages, or routes.
- **Missing:** refresh, logout endpoint, email verification, password reset.
- **Notes:** Registration request field is `fullname`; response field is `fullName`. Both auth responses return `{ message, user, tokens }`.

## Customer Portal

### Cart

- **Endpoints:** `GET /carts`, `POST /carts/items`, `PATCH /carts/items/:productId`, `DELETE /carts/items/:productId`, `DELETE /carts`.
- **Implemented:** item list, quantities, current-price subtotals, total, add/update/remove/clear.
- **Missing:** product images, stock availability per item, reservation-aware availability, coupon/discount.
- **Notes:** Adding an existing product merges quantity and still returns `201`. `PATCH` replaces quantity. Stale hidden/deleted items can remain in the cart; checkout will reject them.

### Checkout

- **Endpoints:** `POST /checkout`; then `POST /payments/:paymentId/card-intention` for `CARD`.
- **Implemented:** order creation, stock reservation, payment record, COD or card method.
- **Blocked:** `addressId` cannot be obtained through the API because no address list/create endpoint exists.
- **Missing:** address book, shipping selection, tax/discount, idempotency key, order review endpoint.
- **Notes:** The cart page can show totals, but the checkout submit action must remain disabled or documented as blocked until addresses exist. Do not fake an address ID.

### Orders

- **Endpoints:** `GET /orders` with `page`, `limit`, `ordersSorting`, `sortOrder`, `minTotalPrice`, `maxTotalPrice`.
- **Implemented:** own orders, pagination, sorting by total or creation date, total-price filters.
- **Missing:** status filter, search, payment ID/status, item count preview.
- **Notes:** Only the current user's orders are returned. Seller/admin roles still see only their own purchases here.

### Order Details

- **Endpoints:** `GET /orders/:orderId`; `GET /payments/:paymentId` for polling if the payment ID is known.
- **Implemented:** order header, status, total, paginated items with quantity/status/item price, cancel action.
- **Missing:** product names/images/store, address summary, payment ID/status/method, shipment tracking.
- **Notes:** The response nests each item under `items[].orderItems`. `paymentId` is not returned by order list/detail; it is only returned at checkout, so later payment polling requires locally persisted IDs.

### Profile

- **Endpoints:** `GET /users/me`, `PATCH /users/me`, `PATCH /users/me/password`, `DELETE /users/me`.
- **Implemented:** view/edit name and email, change password, soft-delete account.
- **Missing:** address book, email verification, password reset, session management.
- **Notes:** Password change and account deletion do not invalidate the current JWT. After account deletion, clear the client session.

### Seller Application

- **Endpoints:** `POST /sellers`, `GET /sellers/me`.
- **Implemented:** submit seller + store data, view application status, reapply after rejection.
- **Missing:** file upload, rejection reason, notification, admin contact.
- **Notes:** `nationalIdImage` is a URL string; the UI must either accept a hosted URL or clearly state that upload is unavailable. After approval, the user must log in again to receive a `SELLER` token.

## Seller Portal

### Dashboard

- **Endpoints:** `GET /sellers/me`, `GET /products/me?limit=...`.
- **Implemented:** application/store status, product counts from pagination totals.
- **Missing:** sales/revenue stats, low-stock summary, order counts, seller order list.
- **Notes:** `GET /products/me` returns `totalItems` in pagination; use it for a product count.

### Products Management

- **Endpoints:** `GET /products/me`, `PATCH /products/:productId/visibility`, `DELETE /products/:productId`.
- **Implemented:** paginated seller products, category/price/isHidden filters, hide/show, soft delete.
- **Missing:** bulk actions, images, categories, search.
- **Notes:** Includes hidden products. Deleted products disappear from seller listings. Ownership conflicts return `409`.

### Create/Edit Product

- **Endpoints:** `POST /products`, `PATCH /products/:productId`.
- **Implemented:** name, price, quantity, description; create and partial update.
- **Missing:** images, categories, rich text, variants.
- **Notes:** No seller-specific `GET /products/:id` exists. Hidden products return `404` on the public detail endpoint, so edit pages should load the product from `GET /products/me` or route state. Store must be `OPEN`; `quantity` must be positive on create/update.

### Orders Management

- **Endpoints:** `PATCH /orders/order-items/:orderItemId/status`.
- **Blocked:** no seller order-list/detail endpoint exists to discover `orderItemId`, customer, order, or items.
- **Missing:** seller order listing, order detail, customer/shipping info, cancellation reason.
- **Notes:** Do not build a functional orders page with hardcoded IDs. Wait for a backend listing endpoint.

### Store Information

- **Endpoints:** `GET /sellers/me`.
- **Implemented:** store ID, name, status, seller status.
- **Missing:** store update, description, logo/banner, address/contact, opening hours.
- **Notes:** Read-only page until a backend update endpoint exists.

## Admin Portal

### Dashboard

- **Endpoints:** `GET /admin/seller-applications` (pending count only).
- **Implemented:** pending application count/list.
- **Missing:** user counts, order/payment stats, revenue, low stock, recent orders.
- **Notes:** Keep the dashboard minimal and label it as application review, not a full admin dashboard.

### Seller Applications

- **Endpoints:** `GET /admin/seller-applications`.
- **Implemented:** pending applications list.
- **Missing:** pagination, status filter, search, history.
- **Notes:** The `id` field is the user ID. Only `PENDING` applications are returned.

### Application Details

- **Endpoints:** `GET /admin/seller-applications/:id`, `PATCH /admin/seller-applications/:id/approve`, `PATCH /admin/seller-applications/:id/reject`.
- **Implemented:** view national ID/bank/store info, approve, reject.
- **Missing:** rejection reason, audit trail, document preview beyond URL, history after review.
- **Notes:** After approve/reject, the detail endpoint returns `404`; navigate back to the list. `nationalIdImage` may be an empty string or arbitrary URL.

## Endpoint Dependency Matrix

Status below reflects backend endpoint readiness, not frontend implementation progress; see the route map and "Current Frontend Implementation" for what is built.

| Feature | Endpoints | Status |
| --- | --- | --- |
| Home | `GET /products` | Ready |
| Products | `GET /products` | Ready |
| Product Details | `GET /products/:productId` | Partial |
| Store Details | `GET /stores/:storeId/products` | Partial |
| Login/Register | `POST /auth/login`, `POST /auth/register`, `GET /users/me` | Ready |
| Cart | `/carts` endpoints | Ready |
| Checkout | `POST /checkout`, `POST /payments/:paymentId/card-intention` | Blocked by addresses |
| Orders | `GET /orders` | Ready |
| Order Details | `GET /orders/:orderId`, `GET /payments/:paymentId` | Partial |
| Profile | `/users/me` endpoints | Partial |
| Seller Application | `POST /sellers`, `GET /sellers/me` | Partial |
| Seller Dashboard | `GET /sellers/me`, `GET /products/me` | Partial |
| Seller Products | `GET /products/me`, visibility, delete | Ready |
| Create/Edit Product | `POST /products`, `PATCH /products/:productId` | Partial |
| Seller Orders | `PATCH /orders/order-items/:orderItemId/status` | Blocked |
| Store Information | `GET /sellers/me` | Read-only |
| Admin Dashboard | `GET /admin/seller-applications` | Minimal |
| Admin Applications | Admin seller-application endpoints | Ready |
| Application Details | Admin detail/approve/reject | Ready |

## Frontend Architecture

### Current and Planned Stack

Installed and in use:

- React 19 + TypeScript 6 + Vite 8 + Tailwind CSS v4 (`@tailwindcss/vite`).
- React Router 7 (`createBrowserRouter` + `RouterProvider`).
- TanStack Query 5 (`QueryClientProvider`; product queries use `useQuery`).

Installed but not used yet:

- React Hook Form + Zod for forms and client-side validation.

Not yet decided/added:

- No global state library; auth and cart badge state can live in context plus query cache when those features are built.

### Folder Structure

Current structure:

```text
frontend/
  src/
    app/
      router.tsx
    pages/
      HomePage.tsx
      ProductDetailsPage.tsx
      NotFoundPage.tsx
    features/
      auth/
        types.ts
        auth-service.ts
        auth-context.ts
        AuthContext.tsx
        useAuth.ts
      products/
        components/ProductCard.tsx
        hooks/useProducts.ts
        hooks/useProduct.ts
        types.ts
    components/        (empty, reserved for shared UI)
    features/          (cart, checkout, orders, seller, admin not started)
    lib/
      api.ts
      auth-token.ts
      AuthContext.tsx  (empty, unused leftover)
    types/             (empty, reserved for shared API/domain types)
    App.tsx
    main.tsx
    index.css
  vite.config.ts
  package.json
  AGENTS.md
```

Planned additions under the same layout: `app/providers.tsx`, `app/guards/`, `app/layouts/`, `pages/LoginPage.tsx`, `pages/RegisterPage.tsx`, `lib/format.ts`, `types/api.ts`, and per-feature folders under `features/`. Product types live in `features/products/types.ts` and auth types in `features/auth/types.ts` rather than a shared `src/types/api.ts`.

### API Client

- Base URL from `VITE_API_BASE_URL`, default `/api`.
- Implemented in `src/lib/api.ts`: `apiRequest<T>(endpoint, options)` and `ApiError`. Options extend `RequestInit` with `auth` (default `true`), `skipUnauthorizedEvent` (default `false`), and `token`.
- Automatic Bearer injection: when `auth` is true, the token is taken from the explicit `token` option or from `getAccessToken()` (`localStorage`) and sent as `Authorization: Bearer <token>`. Pass `auth: false` for public endpoints such as login and registration.
- `401` handling: a `401` response on an authenticated request (`auth !== false`) dispatches `new Event("auth:unauthorized")` on `window`, unless `skipUnauthorizedEvent: true`. `AuthProvider` listens for that event and clears the session. `getCurrentUser` sets `skipUnauthorizedEvent: true` so restore failures do not fire the global event.
- Request bodies: `FormData` and string bodies pass through unchanged; other bodies are JSON-stringified; `Content-Type: application/json` is set for non-`FormData` bodies unless a header was already provided.
- Response handling: `204` returns `undefined` (and throws if non-ok); otherwise the body is read as text. Empty successful responses throw `ApiError("The server returned an empty response.", status)`. Invalid JSON throws `ApiError("The server returned an invalid JSON response.", status, responseText)`.
- `ApiError` structure: `name = "ApiError"`, `message`, `status`, and `data` (parsed JSON body, raw text for invalid JSON, or `null`). Non-ok responses use the server `message` when it is a string, otherwise `Request failed with status <status>`.
- Planned refinement: normalize `errors[]` and expose `httpStatus`/field errors. The current class does not do this.
- The Vite dev proxy maps `/api` to `http://localhost:3000` and rewrites the prefix away.
- Define endpoint functions and response types per resource; product response types live in `src/features/products/types.ts` and auth types in `src/features/auth/types.ts`.
- Do not use one generic envelope unwrapper; envelopes differ by endpoint.
- Invalidate relevant queries after mutations (not applicable yet; no mutations exist):
  - Cart mutations -> cart query.
  - Checkout -> cart, orders.
  - Order cancellation -> order detail, order list, payments.
  - Seller product mutations -> seller products, public products.
  - Admin review -> admin applications.

### Auth Provider

Implemented (`src/features/auth/AuthContext.tsx`, `auth-context.ts`, `useAuth.ts`, `auth-service.ts`, `types.ts`, plus `src/lib/auth-token.ts`); login/register pages, guards, and UI consumption are not implemented yet.

- Context value: `user`, `accessToken`, `isAuthenticated` (`Boolean(user && accessToken)`), `isLoading`, `login`, `register`, `logout`. `useAuth()` throws outside `AuthProvider`.
- Storage: access token in `localStorage` under `ecommerce_access_token` (mirrored in React state). The user stays logged in after closing and reopening the browser as long as the JWT is valid.
- Restore on start: read the stored token, call `GET /users/me` with an explicit Bearer header and `skipUnauthorizedEvent: true`. Success sets `accessToken` and `user`; any error clears the stored token and auth state. `isLoading` stays true and a full-screen "Loading..." placeholder renders until restore finishes.
- Login/register: call `POST /auth/login` / `POST /auth/register` with `auth: false`, store token in `localStorage` and state, set `user`.
- Logout: clear React state and `localStorage`; no backend call exists.
- Session end: user logs out, JWT expires (30 minutes), or the session is invalid (`401`/`404` during restore, or `auth:unauthorized` from `apiRequest`). The stored token is removed in all cases.
- Expiry: `isAccessTokenExpired()` checks the JWT `exp` claim; `getAccessToken()` clears expired tokens. On `visibilitychange` (tab visible again), `AuthProvider` logs out if the in-memory token is expired. There is no expiry timer while the tab stays visible, and no refresh token.
- Global `401`: `apiRequest` dispatches `auth:unauthorized`; `AuthProvider` calls `logout()`. No redirect to `/login` yet.
- Seller approval: show a "log in again" action once seller UI exists; do not rely on the old token.
- Roles: `CUSTOMER`, `SELLER`, `ADMIN` are typed; no role-based guards or navigation exist yet.

### Guards and Layouts

Not implemented yet. Planned:

- `PublicLayout`: header, navigation, cart link, login/account link.
- `CustomerLayout`: authenticated navigation.
- `SellerLayout`: requires `user.role === "SELLER"`.
- `AdminLayout`: requires `user.role === "ADMIN"`.
- `GuestOnly`: redirects authenticated users away from login/register.
- `RequireAuth`: redirects anonymous users to `/login` with a return path.

### Payment Flow

Not implemented yet. Planned:

1. Customer submits checkout; store `order.orderID` and `payment.id` in `sessionStorage` (payment flow state only; the access token is stored in `localStorage` per ADR-006).
2. If `payment.method === "COD"`, show order confirmation and pending COD status.
3. If `CARD`, call `POST /payments/:paymentId/card-intention`.
4. Build the Paymob iframe URL from `clientSecret` and `VITE_PAYMOB_IFRAME_ID`.
5. Redirect to Paymob.
6. On `/payment/callback`, read stored `paymentId`; poll `GET /payments/:paymentId` until `PAID`, `EXPIRED`, or a timeout.
7. Show result and link to the order. Do not trust callback query parameters for payment status.
8. If the payment is `EXPIRED`, explain that the reservation expired and a new order is required.

### Error, Loading, and Empty States

- Every query page needs loading, error, empty, and success states.
- Validation errors map `errors[].field` to form fields where possible.
- `401` triggers session clear; `403` shows a permission message; `404` shows not found; `409` shows a conflict/state message.
- Do not display raw SQL or upstream Paymob error bodies to users.
- Disable submit buttons while mutations are pending.

### Formatting

- Format money in EGP with `Intl.NumberFormat`.
- Convert the store-products `price` string to a number before formatting.
- Format ISO dates with `Intl.DateTimeFormat`; do not assume a timezone beyond the browser.
- Display role and status enums with human-readable labels; keep raw values for logic.

### Environment Variables

```text
VITE_API_BASE_URL=/api
VITE_PAYMOB_IFRAME_ID=<public iframe id>
```

Never expose `JWT_SECRET`, `PAYMOB_SECRET_KEY`, `PAYMOB_HMAC`, database credentials, or server-only URLs to the frontend.

## Implementation Roadmap

Phases 2-6 are not started. Phase 1 is partially implemented as described above.

### Phase 0 - Prerequisites (backend/ops, not frontend code)

- Verify or add `users.deleted_at` in the live database.
- Seed an admin user directly in the database.
- Decide on the frontend origin and proxy/CORS strategy.
- Configure `PAYMOB_REDIRECTION_URL` to the frontend callback route and `PAYMOB_NOTIFICATION_URL` to the public webhook URL.
- Implement an addresses API before checkout.
- Implement seller order listing before seller order management.
- Implement admin order/payment listing before COD operations.

### Phase 1 - Foundation and Public Catalog (Partially Implemented)

Done:

- Scaffolded Vite + React + TypeScript + Tailwind.
- Added router (`app/router.tsx`), TanStack Query provider, and API client (`lib/api.ts`).
- Built product listing with pagination at `/` and product details at `/products/:productId`, plus the `*` not-found page.
- Configured the Vite `/api` proxy.
- Added the authentication foundation: `localStorage` token storage (`ecommerce_access_token`), JWT `exp` validation, session restore via `GET /users/me`, `AuthProvider`/`useAuth`, `auth:unauthorized` handling, automatic Bearer injection in `apiRequest`.

Remaining:

- Add Login/Register pages, forms, layouts, route guards, and role-based navigation; consume `useAuth` in UI.
- Add a separate `/products` route if the listing moves off `/`.
- Build Store Details.

### Phase 2 - Customer Account, Cart, Seller Application

Not started.

- Login and Register pages using the existing auth service/provider.
- Profile page.
- Cart page and mutations.
- Seller application form and status page.
- Handle re-login after approval.

### Phase 3 - Checkout, Payments, Orders

- Address book UI after backend API exists.
- Checkout summary and submit.
- COD confirmation state.
- Card intention, Paymob redirect, callback polling.
- Orders list and order details.
- Persist payment/order IDs for later polling.

### Phase 4 - Seller Portal

- Dashboard and read-only store info.
- Product list, create, edit, visibility, delete.
- Seller order management after backend listing exists.

### Phase 5 - Admin Portal

- Seller applications list/details/approve/reject.
- Minimal dashboard.
- Order/payment/COD operations after backend listing exists.

### Phase 6 - Quality

- Add frontend unit/component tests when the tooling is chosen.
- Add end-to-end tests for auth, cart, checkout, seller products, admin review.
- Accessibility and responsive checks.
- Error-boundary and offline/network handling.

## Hard Constraints

- Do not create mock APIs or fake endpoints for missing backend functionality.
- Do not hardcode order item IDs or payment IDs to make a blocked page appear functional.
- Do not import backend source into the frontend.
- Do not expose secrets in `VITE_*` variables.
- Do not assume the backend response envelope is uniform.
- Do not treat the README as more authoritative than `API_CONTRACT.md` and the source.
