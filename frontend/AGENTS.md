# frontend/AGENTS.md

Rules for the React frontend in `frontend/`. The frontend is a separate Vite + React + TypeScript application and is partially implemented: the public product catalog (listing with pagination and product details), the router, the API client, and the authentication foundation (token storage, session restore, auth context) exist. Login/Register pages, route guards, role-based navigation, cart, checkout, orders, seller, and admin features are not implemented yet.

## Current Stack

Implemented and installed in `frontend/package.json`:

- React 19
- TypeScript 6
- Vite 8
- Tailwind CSS v4 via `@tailwindcss/vite` (`@import "tailwindcss"` in `src/index.css`)
- React Router 7 (`createBrowserRouter` + `RouterProvider`)
- TanStack Query 5 (`QueryClientProvider` in `src/main.tsx`)
- ESLint (flat config in `eslint.config.js`)

Installed but not used yet:

- React Hook Form
- Zod

Do not install packages or add a new library unless the task explicitly asks for it.

## Boundary with Backend

- Do not import files from `../src/`.
- Do not reuse backend database types or Express types directly.
- Define frontend API types from `docs/API_CONTRACT.md`; currently product types live in `src/features/products/types.ts`. A shared `src/types/` directory exists for cross-feature API and domain types.
- Do not call endpoints that are not present in `docs/API_CONTRACT.md`.
- Do not create mock APIs or fake endpoints to hide missing backend functionality. Disable or label blocked actions instead.
- Backend secrets must never appear in frontend code or `VITE_*` variables.

## API Access

- Backend runs at `http://localhost:3000` by default and has no `/api` prefix.
- No CORS middleware exists in the backend. `vite.config.ts` proxies `/api` to `http://localhost:3000` with the `/api` prefix rewritten away in development. Production still needs a same-origin reverse proxy.
- Use `VITE_API_BASE_URL` with a default of `/api`.
- Build one typed API client in `src/lib/api.ts`; do not call `fetch` directly from pages. The client is `apiRequest<T>(path, options)` plus `ApiError` (`status`, `message`, `data`).
- `apiRequest` injects `Authorization: Bearer <token>` automatically by default, reading the stored token through `src/lib/auth-token.ts` (or an explicit `token` option). Pass `auth: false` for public requests such as login and registration.
- `ApiError` carries `status`, `message`, and `data` (parsed response body or raw text). A `401` on an authenticated request (`auth !== false`) dispatches the browser event `auth:unauthorized` unless `skipUnauthorizedEvent: true` is passed.
- Normalize errors to `{ status, message, errors?: [{ field, message }] }` as the target shape. The current `ApiError` does not yet extract `errors[]`.
- Treat unknown-route 404s as possibly non-JSON HTML. The client reads the response as text first and only parses JSON when the body is non-empty; an invalid JSON body throws an `ApiError`.
- `401` handling is centralized through the `auth:unauthorized` event, which `AuthProvider` listens to and responds to by clearing the session. There is no redirect to `/login` yet because no login page or route guard exists.

## Authentication

- Login and registration return `{ message, user, tokens: { accessToken } }`.
- Send `Authorization: Bearer <accessToken>` on protected requests.
- There is no refresh token and no logout endpoint. Never assume silent refresh.
- Store the access token in `localStorage` under the key `ecommerce_access_token` (plus React memory while the app is running). The user must remain logged in after closing and reopening the browser as long as the JWT is still valid.
- Session restoration on app start uses the stored access token and `GET /users/me`. Any failure during restore clears the stored token and leaves the user anonymous.
- Decode the JWT `exp` claim locally (`src/lib/auth-token.ts`); treat missing/invalid `exp` as expired. Expired tokens are cleared when read and the session ends when the JWT expires (30 minutes from issue). The session also ends when the user logs out.
- While authenticated, `AuthProvider` re-checks JWT expiry on `visibilitychange` when the tab becomes visible again and logs out if expired.
- Remove the stored token on logout, JWT expiration, or an invalid session (`401`/`404` during restore, or any `auth:unauthorized` event).
- Current user roles are `CUSTOMER`, `SELLER`, and `ADMIN`.
- `localStorage` is readable by any script on the origin; treat XSS as the primary threat and keep strict output escaping and a CSP in mind.
- Keep role checks in route guards, but remember the backend trusts the token role. After seller approval, force a fresh login so the new `SELLER` role appears in the token.
- Do not store passwords, bank details, or national ID images in browser storage.

## Response Handling

- Response envelopes differ by endpoint. Do not write one generic unwrapping function.
- `GET /stores/:storeId/products` returns `price` as a string. Convert it to a number before formatting or arithmetic.
- Treat all dates as ISO strings and format them with `Intl.DateTimeFormat`. The current product details page uses `toLocaleDateString()`; move to `Intl.DateTimeFormat` when touching it.
- Money is EGP by default; format with `Intl.NumberFormat` and do not perform floating-point arithmetic for authoritative totals. Current product pages render the numeric price without EGP formatting yet.
- Use the exact field names in `docs/API_CONTRACT.md`, including `fullName` and checkout's `orderID`.

## Current Implementation

### Routing

Defined in `src/app/router.tsx` with `createBrowserRouter`; `App.tsx` renders `RouterProvider`:

- `/` -> `pages/HomePage.tsx` (product listing with pagination)
- `/products/:productId` -> `pages/ProductDetailsPage.tsx`
- `*` -> `pages/NotFoundPage.tsx`

There are no layouts, route guards, login/register pages, role-based navigation, or auth/cart/order/seller/admin routes yet. `AuthProvider` is mounted in `main.tsx` and exposes session state through `useAuth()`, but no page consumes it yet.

### Pages and Data Fetching

- `HomePage` reads the `?page=` query parameter, validates it as a positive integer, and resets invalid values to page 1. It calls `useProducts(page)`, which queries `GET /products?page=<page>&limit=5` with query key `["products", page]` and `keepPreviousData`. It renders a responsive grid of `ProductCard` components plus Previous/Next pagination controls driven by `pagination.hasPreviousPage` and `pagination.hasNextPage`. A page number beyond `totalPages` (when `totalPages > 0`) shows an in-page "Page not found" state with a button back to page 1.
- `ProductCard` shows name, stock badge, description, price, quantity, and store name, and links to `/products/:productId`.
- `ProductDetailsPage` validates `:productId` as a positive integer, then calls `useProduct(id)`, which queries `GET /products/:productId` with query key `["product", productId]`. Invalid IDs show "Product Not Found". A `404` `ApiError` shows "Product Not Found"; other errors show "Something Went Wrong" with the error message. The success view shows name, stock badge, description, price, quantity, store name, and creation date, with a link back to `/`.
- All pages render their own loading and error states with Tailwind utility classes.

### Authentication Foundation

Implemented in `src/features/auth/` and `src/lib/auth-token.ts` (no login/register UI or guards yet):

- `types.ts` - `UserRole` (`"CUSTOMER" | "SELLER" | "ADMIN"`), `AuthUser` (`id`, `fullName`, `email`, `role`), `AuthResponse`, `CurrentUserResponse`, `LoginCredentials`, `RegisterCredentials` (`fullname`, `email`, `password`).
- `auth-service.ts` - `loginRequest` (`POST /auth/login`, `auth: false`), `registerRequest` (`POST /auth/register`, `auth: false`), `getCurrentUser` (`GET /users/me` with explicit `Authorization: Bearer <token>` header and `skipUnauthorizedEvent: true`).
- `auth-context.ts` - `AuthContext` and `AuthContextValue` shape: `user`, `accessToken`, `isAuthenticated`, `isLoading`, `login`, `register`, `logout`.
- `AuthContext.tsx` - `AuthProvider`: holds state, restores the session on mount from the stored token via `GET /users/me`, stores token/user on login/register, clears state and `localStorage` on logout or `auth:unauthorized`, re-checks JWT expiry on tab visibility, and renders a full-screen "Loading..." placeholder while `isLoading`. `isAuthenticated` is `Boolean(user && accessToken)`.
- `useAuth.ts` - `useAuth()` reads `AuthContext` and throws if used outside `AuthProvider`.
- `src/lib/auth-token.ts` - `setAccessToken`, `getAccessToken` (clears and returns `null` if expired), `clearAccessToken`, `isAccessTokenExpired` (decodes base64url JWT payload and compares `exp` with `Date.now()`; malformed tokens or missing `exp` are treated as expired).
- `src/lib/AuthContext.tsx` exists but is empty and unused; the real provider is `src/features/auth/AuthContext.tsx`.

Integration status: `AuthProvider` wraps `<App />` inside `QueryClientProvider` in `main.tsx`. Product pages do not consume `useAuth`; product requests go through `apiRequest` with default `auth: true`, so the stored Bearer token is attached when present even though those endpoints are public. No login/register pages, route guards, role-based navigation, redirect on `auth:unauthorized`, or auth UI exist yet.

### API Client

`src/lib/api.ts` exports `apiRequest<T>()` and `ApiError`. The base URL is `import.meta.env.VITE_API_BASE_URL ?? "/api"`. Behavior:

- Options extend `RequestInit` with `auth` (default `true`), `skipUnauthorizedEvent` (default `false`), and `token`.
- Sets `Content-Type: application/json` for non-`FormData` bodies unless a header was already provided; `FormData` and string bodies are passed through unchanged, other bodies are `JSON.stringify`-ed.
- When `auth` is true, injects `Authorization: Bearer <token>` using the explicit `token` option or the stored token from `auth-token.ts`.
- On `401` with `auth` true and `skipUnauthorizedEvent` false, dispatches `new Event("auth:unauthorized")` on `window`.
- Returns `undefined` for `204` (throws `ApiError("Request failed", status)` if a non-ok `204` is returned).
- Reads the body as text, parses JSON when non-empty, throws `ApiError("The server returned an invalid JSON response.", status, responseText)` on parse failure, throws `ApiError("The server returned an empty response.", status)` when a successful response has no body, and for non-ok responses throws `ApiError` with the server `message` when present or `Request failed with status <status>`.

## Routing and Pages

Proposed route map:

- Public: `/`, `/products`, `/products/:productId`, `/stores/:storeId`, `/login`, `/register`
- Customer: `/cart`, `/checkout`, `/orders`, `/orders/:orderId`, `/profile`, `/seller/apply`
- Seller: `/seller`, `/seller/products`, `/seller/products/new`, `/seller/products/:productId/edit`, `/seller/orders`, `/seller/store`
- Admin: `/admin`, `/admin/seller-applications`, `/admin/seller-applications/:userId`
- Payment callback: `/payment/callback`

Implemented so far: `/`, `/products/:productId`, and `*` only. Note that the product listing currently lives at `/`; a separate `/products` route is not implemented.

Route guards must be role-aware. Do not expose seller/admin pages to a token with the wrong role.

## Checkout and Paymob

- Checkout requires an `addressId`, but no address API exists. Do not build a fake address selector; the checkout flow is blocked until the backend exposes addresses.
- Card flow is two-step: `POST /checkout` returns `payment.id`; `POST /payments/:paymentId/card-intention` returns `clientSecret`.
- Store `paymentId` and `orderId` in `sessionStorage` before redirecting to Paymob. (This is separate from the access token, which is stored in `localStorage` under `ecommerce_access_token`.)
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
    app/
      router.tsx        createBrowserRouter route table
    pages/
      HomePage.tsx      product listing and pagination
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
      cart/ checkout/ orders/ seller/ admin/   (not started)
    components/         shared UI (empty, reserved)
    lib/
      api.ts            typed API client and ApiError
      auth-token.ts     localStorage token storage and JWT exp check
      AuthContext.tsx   empty, unused leftover
    types/              shared API/domain types (empty, reserved)
    App.tsx             RouterProvider
    main.tsx            StrictMode, QueryClientProvider, AuthProvider, global CSS
    index.css           Tailwind import
```

`src/App.css` and `src/assets/` are unused leftovers from the Vite template.

## Verification

Scripts in `frontend/package.json`:

```bash
npm run dev       # vite
npm run build     # tsc -b && vite build
npm run lint      # eslint .
npm run preview   # vite preview
```

There is no `typecheck` or `test` script. Type-check directly with `npx tsc -b` (or `npx tsc -p tsconfig.app.json --noEmit`); `npm run build` also runs `tsc -b`. Do not claim a `npm run typecheck` script exists or that tests passed when none exist.

Add tests only when the task requests them.
