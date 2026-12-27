# Frontend Plan

## Decision

Create a separate React application in `frontend/` using:

- React
- TypeScript
- Vite
- Tailwind CSS

The Express + TypeScript + PostgreSQL backend remains independent. The frontend consumes HTTP endpoints documented in `API_CONTRACT.md` and must not import backend source.

Current status: the frontend is not scaffolded. `frontend/` contains only `AGENTS.md`.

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

| Portal | Route | Page | Access |
| --- | --- | --- | --- |
| Public | `/` | Home | Public |
| Public | `/products` | Product listing | Public |
| Public | `/products/:productId` | Product details | Public |
| Public | `/stores/:storeId` | Store details | Public |
| Public | `/login` | Login | Guest |
| Public | `/register` | Registration | Guest |
| Customer | `/cart` | Cart | Authenticated |
| Customer | `/checkout` | Checkout | Authenticated; blocked by address API |
| Customer | `/orders` | Orders | Authenticated |
| Customer | `/orders/:orderId` | Order details | Authenticated; owner |
| Customer | `/profile` | Profile | Authenticated |
| Customer | `/seller/apply` | Seller application | Authenticated customer |
| Payment | `/payment/callback` | Paymob return handler | Authenticated; matches `PAYMOB_REDIRECTION_URL` |
| Seller | `/seller` | Seller dashboard | `SELLER` |
| Seller | `/seller/products` | Products management | `SELLER` |
| Seller | `/seller/products/new` | Create product | `SELLER` |
| Seller | `/seller/products/:productId/edit` | Edit product | `SELLER` |
| Seller | `/seller/orders` | Orders management | `SELLER`; blocked by missing listing |
| Seller | `/seller/store` | Store information | `SELLER`; read-only |
| Admin | `/admin` | Admin dashboard | `ADMIN`; minimal |
| Admin | `/admin/seller-applications` | Seller applications | `ADMIN` |
| Admin | `/admin/seller-applications/:userId` | Application details | `ADMIN` |

`/payment/callback` is a proposed route name; the actual path must match the backend's `PAYMOB_REDIRECTION_URL`.

## Public Storefront

### Home

- **Endpoints:** `GET /products?page=1&limit=...&sorting=createdAt&sortOrder=desc` for new arrivals; optional `GET /products` sections for price/category.
- **Implemented:** product cards with name, price, description, store name; pagination.
- **Missing:** banners, featured collections, category list, search, product images.
- **Notes:** There is no home-content endpoint. Keep the page useful with catalog sections only.

### Products

- **Endpoints:** `GET /products` with `page`, `limit`, `category`, `sorting`, `sortOrder`, `minPrice`, `maxPrice`.
- **Implemented:** pagination, category filter by exact name, price range, sorting.
- **Missing:** search, category discovery endpoint, image URLs, stock filter.
- **Notes:** `category` must match an existing lowercased category name. Do not hardcode categories unless seeded data is known. `isHidden` is ignored publicly.

### Product Details

- **Endpoints:** `GET /products/:productId`.
- **Implemented:** name, price, quantity, description, store name, timestamps.
- **Missing:** `storeId`, images, categories, seller information.
- **Notes:** Because `storeId` is absent, a direct product-detail visit cannot reliably link to `/stores/:storeId`. Link to the store only when the product came from a listing response that included `store.id`.

### Store Details

- **Endpoints:** `GET /stores/:storeId/products` with product query parameters.
- **Implemented:** store name/status and paginated visible products.
- **Missing:** dedicated store metadata, store description/logo, store ID from product detail.
- **Notes:** `price` in this response is a numeric string; normalize it before display. A non-open store returns `409`; missing store returns `404`.

### Login and Registration

- **Endpoints:** `POST /auth/login`, `POST /auth/register`, `GET /users/me`.
- **Implemented:** email/password auth, immediate access token, current-user bootstrap.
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

### Proposed Stack

- React + TypeScript + Vite + Tailwind CSS.
- React Router for routing and role guards.
- TanStack Query for server state, caching, retries, and invalidation.
- React Hook Form + Zod for forms and client-side validation.
- No global state library initially; auth and cart badge state can live in context plus query cache.

### Folder Structure

```text
frontend/
  src/
    app/
      router.tsx
      providers.tsx
      guards/
      layouts/
    pages/
      public/
      customer/
      seller/
      admin/
    features/
      auth/
      products/
      cart/
      checkout/
      orders/
      seller/
      admin/
    components/
      ui/
      layout/
    lib/
      api.ts
      auth.ts
      format.ts
    types/
      api.ts
```

### API Client

- Base URL from `VITE_API_BASE_URL`, default `/api`.
- One `request<T>()` function handles JSON parsing, Bearer token injection, `204`/empty responses, and error normalization.
- Define endpoint functions and response types per resource.
- Do not use one generic envelope unwrapper; envelopes differ by endpoint.
- Normalize `ApiError` with `status`, `message`, `errors`, and `httpStatus`.
- Unknown-route 404 responses may be HTML; guard `response.json()` with a content-type/text fallback.
- Invalidate relevant queries after mutations:
  - Cart mutations -> cart query.
  - Checkout -> cart, orders.
  - Order cancellation -> order detail, order list, payments.
  - Seller product mutations -> seller products, public products.
  - Admin review -> admin applications.

### Auth Provider

- State: `user`, `accessToken`, `status` (`loading`, `authenticated`, `anonymous`).
- Bootstrap: read token from `sessionStorage`, call `GET /users/me`.
- Login/register: store token and user, navigate by role.
- Logout: clear memory and `sessionStorage`; no backend call exists.
- Expiry: decode `exp`, schedule logout at expiry.
- Global `401`: clear session and redirect to `/login`.
- Seller approval: show a "log in again" action; do not rely on the old token.

### Guards and Layouts

- `PublicLayout`: header, navigation, cart link, login/account link.
- `CustomerLayout`: authenticated navigation.
- `SellerLayout`: requires `user.role === "SELLER"`.
- `AdminLayout`: requires `user.role === "ADMIN"`.
- `GuestOnly`: redirects authenticated users away from login/register.
- `RequireAuth`: redirects anonymous users to `/login` with a return path.

### Payment Flow

1. Customer submits checkout; store `order.orderID` and `payment.id` in `sessionStorage`.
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

### Phase 0 - Prerequisites (backend/ops, not frontend code)

- Verify or add `users.deleted_at` in the live database.
- Seed an admin user directly in the database.
- Decide on the frontend origin and proxy/CORS strategy.
- Configure `PAYMOB_REDIRECTION_URL` to the frontend callback route and `PAYMOB_NOTIFICATION_URL` to the public webhook URL.
- Implement an addresses API before checkout.
- Implement seller order listing before seller order management.
- Implement admin order/payment listing before COD operations.

### Phase 1 - Foundation and Public Catalog

- Scaffold Vite + React + TypeScript + Tailwind.
- Add router, providers, API client, AuthProvider, layouts, guards.
- Build Home, Products, Product Details, Store Details, Login, Register.
- Configure Vite `/api` proxy.

### Phase 2 - Customer Account, Cart, Seller Application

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
