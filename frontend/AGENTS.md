# frontend/AGENTS.md

Rules for the planned frontend. The frontend is a separate React application; it is not scaffolded yet. At the time of writing, this directory contains only this file.

## Target Stack

- React
- TypeScript
- Vite
- Tailwind CSS
- Proposed additions: React Router, TanStack Query, React Hook Form, Zod

Do not install packages or scaffold the app unless the task explicitly asks for it.

## Boundary with Backend

- Do not import files from `../src/`.
- Do not reuse backend database types or Express types directly.
- Define frontend API types in `src/types/api.ts` from `docs/API_CONTRACT.md`.
- Do not call endpoints that are not present in `docs/API_CONTRACT.md`.
- Do not create mock APIs or fake endpoints to hide missing backend functionality. Disable or label blocked actions instead.
- Backend secrets must never appear in frontend code or `VITE_*` variables.

## API Access

- Backend runs at `http://localhost:3000` by default and has no `/api` prefix.
- No CORS middleware exists in the backend. Use a Vite dev proxy from `/api` to `http://localhost:3000` with the `/api` prefix rewritten away, and plan a same-origin reverse proxy for production.
- Use `VITE_API_BASE_URL` with a default of `/api`.
- Build one typed API client in `src/lib/api.ts`; do not call `fetch` directly from pages.
- Normalize errors to `{ status, message, errors?: [{ field, message }] }`.
- Treat unknown-route 404s as possibly non-JSON HTML.
- Handle `401` globally by clearing the session and redirecting to login.

## Authentication

- Login and registration return `{ message, user, tokens: { accessToken } }`.
- Send `Authorization: Bearer <accessToken>` on protected requests.
- There is no refresh token and no logout endpoint. Store the token in memory plus `sessionStorage`; never assume silent refresh.
- Bootstrap the session with `GET /users/me`.
- Decode the JWT `exp` and log the user out when it expires (30 minutes from issue).
- Keep role checks in route guards, but remember the backend trusts the token role. After seller approval, force a fresh login so the new `SELLER` role appears in the token.
- Do not store passwords, bank details, or national ID images in browser storage.

## Response Handling

- Response envelopes differ by endpoint. Do not write one generic unwrapping function.
- `GET /stores/:storeId/products` returns `price` as a string. Convert it to a number before formatting or arithmetic.
- Treat all dates as ISO strings and format them with `Intl.DateTimeFormat`.
- Money is EGP by default; format with `Intl.NumberFormat` and do not perform floating-point arithmetic for authoritative totals.
- Use the exact field names in `docs/API_CONTRACT.md`, including `fullName` and checkout's `orderID`.

## Routing and Pages

Proposed route map:

- Public: `/`, `/products`, `/products/:productId`, `/stores/:storeId`, `/login`, `/register`
- Customer: `/cart`, `/checkout`, `/orders`, `/orders/:orderId`, `/profile`, `/seller/apply`
- Seller: `/seller`, `/seller/products`, `/seller/products/new`, `/seller/products/:productId/edit`, `/seller/orders`, `/seller/store`
- Admin: `/admin`, `/admin/seller-applications`, `/admin/seller-applications/:userId`
- Payment callback: `/payment/callback`

Route guards must be role-aware. Do not expose seller/admin pages to a token with the wrong role.

## Checkout and Paymob

- Checkout requires an `addressId`, but no address API exists. Do not build a fake address selector; the checkout flow is blocked until the backend exposes addresses.
- Card flow is two-step: `POST /checkout` returns `payment.id`; `POST /payments/:paymentId/card-intention` returns `clientSecret`.
- Store `paymentId` and `orderId` in `sessionStorage` before redirecting to Paymob.
- Build the Paymob iframe URL on the client using `clientSecret` and `VITE_PAYMOB_IFRAME_ID`.
- The callback route must match the backend's configured `PAYMOB_REDIRECTION_URL`; it should poll `GET /payments/:paymentId` rather than trust query parameters.
- COD payments remain `PENDING` until an admin confirms them after all items are delivered.

## Missing Backend Features

Do not implement UI that depends on these unless the backend endpoint exists:

- Address list/create/update/delete
- Seller order list/detail
- Admin order/payment list and COD discovery
- Product images/upload
- Category list and product search
- Store details/update
- Order detail product names/images/address/payment summary
- Token refresh/revocation

## Structure

```text
frontend/
  src/
    app/          router, providers, guards, layouts
    pages/        public, customer, seller, admin
    features/     auth, cart, checkout, orders, products, seller, admin
    components/   shared UI
    lib/          api client, auth helpers, formatters
    types/        API and domain types
```

## Verification

No frontend scripts exist yet. Once scaffolded, the expected checks are:

```bash
npm run typecheck
npm run build
```

Add tests only when the task requests them. Do not claim checks passed before the scripts exist.
