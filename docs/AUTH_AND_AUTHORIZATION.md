# Authentication and Authorization

Source: `src/utils/jwt.ts`, `src/utils/password.ts`, `src/middlewares/auth.middleware.ts`, `src/middlewares/authorize.middleware.ts`, `src/services/auth.ts`, `src/services/user.service.ts`, and route files.

## Summary

- Authentication uses a single JWT access token sent as `Authorization: Bearer <token>`.
- Token lifetime is 30 minutes.
- There is no refresh token, no server-side logout, and no token revocation list.
- Authorization uses the role embedded in the token plus ownership checks in services/SQL.
- The token is not revalidated against the database on each request.

## Token Specification

| Property | Value |
| --- | --- |
| Signing | `jsonwebtoken` default algorithm (HS256) with `JWT_SECRET` |
| Payload | `{ id: number, role: "CUSTOMER" or "SELLER" or "ADMIN" }` |
| Registered claims | `iat`, `exp` added by `jsonwebtoken` |
| Expiry | `30m` from issue (`src/utils/jwt.ts:12`) |
| Issuer / audience | None |
| Storage | Client-controlled; backend does not set cookies. Frontend stores the access token in `localStorage` under `ecommerce_access_token`. |
| Transport | `Authorization: Bearer <accessToken>` |

`src/utils/jwt.ts` throws at module load if `JWT_SECRET` is not defined.

## Registration and Login

### Registration

`POST /auth/register` creates a user with the default `CUSTOMER` role and immediately returns an access token:

```json
{
  "message": "User created successfully",
  "user": { "id": 1, "fullName": "Ahmed Hassan", "email": "ahmed@example.com", "role": "CUSTOMER" },
  "tokens": { "accessToken": "<jwt>" }
}
```

### Login

`POST /auth/login` compares the submitted password with the stored bcrypt hash. Unknown email and wrong password both return `401` with `the Password or email is incorrect`.

Successful login returns the same `{ message, user, tokens }` shape, with `message: "Login successful"`.

## Request Validation

`src/middlewares/auth.middleware.ts`:

1. Requires an `Authorization` header starting with `Bearer `.
2. Extracts the token after the first space.
3. Calls `verifyAccessToken(token)` (signature and expiry).
4. Assigns the decoded payload to `req.user`.
5. Does not query `users` and does not check `deleted_at`.

Failure messages:

- Missing or malformed header: `401` `Missing or malformed authorization header`.
- Empty token after `Bearer`: `401` `Missing access token`.
- Invalid or expired token: `401` `Invalid or expired token`.

`src/middlewares/authorize.middleware.ts` checks whether `req.user.role` is in the allowed role list. If not, it throws `403` `Forbidden`.

## Current User

`GET /users/me` is the only endpoint that reloads the user by token ID:

- Controller: `src/controllers/user.controller.ts:23-25`
- Service: `src/services/user.service.ts:63-74`
- Repository: `src/repositories/user.repository.ts:48-56`

It returns `{ "message": "User found successfully", "user": { ... } }`. If the user is missing or soft-deleted, it returns `404`.

This endpoint is the recommended frontend session-bootstrap call, but it does not refresh the token or update the role in the token. The frontend `AuthProvider` calls it on startup with the token stored in `localStorage` to validate and restore the session.

## Role Matrix

| Endpoint | Public | CUSTOMER | SELLER | ADMIN | Ownership rule |
| --- | --- | --- | --- | --- | --- |
| `GET /` | No | No | Yes | Yes | None |
| `POST /auth/register` | Yes | Yes | Yes | Yes | Creates a `CUSTOMER` |
| `POST /auth/login` | Yes | Yes | Yes | Yes | None |
| `GET /users/me` | No | Yes | Yes | Yes | Self only (token ID) |
| `PATCH /users/me` | No | Yes | Yes | Yes | Self only |
| `PATCH /users/me/password` | No | Yes | Yes | Yes | Self only |
| `DELETE /users/me` | No | Yes | Yes | Yes | Self only |
| `GET /products` | Yes | Yes | Yes | Yes | Public visibility filters |
| `GET /products/:productId` | Yes | Yes | Yes | Yes | Public visibility filters |
| `GET /products/me` | No | No | Yes | No | Seller's own store |
| `POST /products` | No | No | Yes | No | Seller's own store; store must be `OPEN` |
| `PATCH /products/:productId` | No | No | Yes | No | Product must belong to seller's store |
| `DELETE /products/:productId` | No | No | Yes | No | Product must belong to seller's store |
| `PATCH /products/:productId/visibility` | No | No | Yes | No | Product must belong to seller's store |
| `GET /stores/:storeId/products` | Yes | Yes | Yes | Yes | Store must be `OPEN` |
| `GET /carts` | No | Yes | Yes | Yes | Own cart |
| `POST /carts/items` | No | Yes | Yes | Yes | Own cart |
| `PATCH /carts/items/:productId` | No | Yes | Yes | Yes | Own cart |
| `DELETE /carts/items/:productId` | No | Yes | Yes | Yes | Own cart |
| `DELETE /carts` | No | Yes | Yes | Yes | Own cart |
| `POST /checkout` | No | Yes | Yes | Yes | Own cart and owned address |
| `GET /orders` | No | Yes | Yes | Yes | Own orders only |
| `GET /orders/:orderId` | No | Yes | Yes | Yes | Own order only |
| `PATCH /orders/order-items/:orderItemId/status` | No | No | Yes | No | Item's product must belong to seller's store |
| `PATCH /orders/:orderId/cancel` | No | Yes | Yes | Yes | Own order only |
| `POST /payments/:paymentId/card-intention` | No | Yes | Yes | Yes | Payment's order must belong to user |
| `GET /payments/:paymentId` | No | Yes | Yes | Yes | Payment's order must belong to user |
| `PATCH /payments/:paymentId/confirm-cod` | No | No | No | Yes | Role only |
| `POST /payments/paymob/webhook` | Yes (HMAC) | N/A | N/A | N/A | Valid Paymob HMAC |
| `POST /sellers` | No | Yes | Yes (then 409) | No | Self; existing seller gets `409` |
| `GET /sellers/me` | No | Yes | Yes | Yes | Self |
| `GET /admin/seller-applications` | No | No | No | Yes | Role only |
| `GET /admin/seller-applications/:id` | No | No | No | Yes | Role only; `:id` is user ID |
| `PATCH /admin/seller-applications/:id/approve` | No | No | No | Yes | Role only; `:id` is user ID |
| `PATCH /admin/seller-applications/:id/reject` | No | No | No | Yes | Role only; `:id` is user ID |

## Ownership Rules

- **User profile:** always `req.user.id`; no user ID is accepted from the path or body.
- **Cart:** all queries are scoped to the authenticated user's cart.
- **Checkout:** the address must match `addresses.id = addressId AND user_id = req.user.id`.
- **Products:** seller ownership compares the product's `store_id` with the seller's store derived from `seller_profiles.user_id`. Ownership violations return `409`, not `403`.
- **Orders:** customer order reads/cancellation scope by `orders.user_id = req.user.id`; non-owned orders return `404`.
- **Payments:** card intention and status queries join payments to orders and scope by `orders.user_id = req.user.id`; non-owned payments return `404`.
- **Order item status:** SQL joins `order_items -> products -> stores -> seller_profiles` and requires `seller_profiles.user_id = req.user.id`.
- **Admin seller applications:** role check only; no ownership concept.

## Token Lifecycle and Role Changes

| Event | Effect on existing JWT |
| --- | --- |
| Register | New token issued with role `CUSTOMER`. |
| Login | New token issued with the current database role. |
| Admin approves seller application | Database role becomes `SELLER`, but existing tokens still carry `CUSTOMER` until the user logs in again. |
| Admin rejects application | Role stays `CUSTOMER`; token unchanged. |
| User changes password | Token remains valid until `exp`. |
| User deletes account | Token remains valid until `exp`; endpoints that query the user return `404`, but endpoints that trust `req.user` alone may still operate. |
| Token expires | `auth` returns `401` `Invalid or expired token`. |
| Logout | No server endpoint; the client removes the stored token. |

The most important frontend consequence is the seller-approval case: an approved seller must re-authenticate before seller routes accept the token.

## Frontend Implementation

The authentication foundation is implemented under `frontend/src/features/auth/` and `frontend/src/lib/auth-token.ts`. Login/Register pages, route guards, role-based navigation, and auth UI are not implemented yet.

- **Token storage:** `src/lib/auth-token.ts` stores the access token in `localStorage` under `ecommerce_access_token`. `getAccessToken()` returns the stored token, or clears it and returns `null` if it is missing, malformed, or expired. `setAccessToken()` and `clearAccessToken()` manage the key.
- **JWT expiration:** `isAccessTokenExpired(token)` decodes the JWT payload (base64url) and compares the `exp` claim (seconds) with `Date.now()`. A missing or non-numeric `exp`, or a malformed token, is treated as expired. The backend issues tokens with a 30-minute lifetime (`expiresIn: "30m"` in `src/utils/jwt.ts`).
- **Session restoration:** `AuthProvider` (`src/features/auth/AuthContext.tsx`) runs a restore effect on mount. If a valid stored token exists, it calls `getCurrentUser(token)` (`GET /users/me` with an explicit `Authorization: Bearer <token>` header and `skipUnauthorizedEvent: true`). On success it sets `accessToken` and `user`; on any error it clears the stored token and auth state. While restoring it renders a full-screen "Loading..." placeholder.
- **Context and provider:** `AuthContext` (`src/features/auth/auth-context.ts`) exposes `user`, `accessToken`, `isAuthenticated`, `isLoading`, `login`, `register`, and `logout`. `isAuthenticated` is `Boolean(user && accessToken)`. `login` and `register` call `POST /auth/login` and `POST /auth/register` through `auth-service.ts` with `auth: false`, then store the returned token and user. `logout` clears both `localStorage` and React state. `useAuth()` (`src/features/auth/useAuth.ts`) reads the context and throws outside an `AuthProvider`.
- **Roles:** `UserRole` is `"CUSTOMER" | "SELLER" | "ADMIN"`. `AuthUser` is `{ id, fullName, email, role }`. No role-based routing or UI exists yet.
- **Expiry while open:** `AuthProvider` listens to `visibilitychange`; when the tab becomes visible again and the in-memory token is expired, it logs out.
- **Global `401`:** `apiRequest` dispatches `auth:unauthorized` on `401` for authenticated requests unless `skipUnauthorizedEvent: true`. `AuthProvider` listens for that event and calls `logout()`. There is no redirect to `/login` yet.
- **API types:** `src/features/auth/types.ts` defines `AuthResponse` (`{ message, user, tokens: { accessToken } }`), `CurrentUserResponse` (`{ message, user }`), `LoginCredentials` (`{ email, password }`), `RegisterCredentials` (`{ fullname, email, password }`), and `AuthUser`.
- **Integration:** `main.tsx` wraps `<App />` with `AuthProvider` inside `QueryClientProvider`. Existing product pages do not use `useAuth`; their public product requests still go through `apiRequest` with default `auth: true`, so a stored Bearer token is attached when present.
- **Not implemented:** login/register pages and forms, route guards, role-based navigation, redirect-to-login behavior, `AuthProvider` consumers in UI, profile/logout UI, and automated tests. There is no automated test suite, so the auth foundation has not been verified by tests.

## Frontend Integration Design Notes

These remain the agreed rules for the not-yet-built UI and session flows:

1. Use `AuthProvider` as the single owner of `user`, `accessToken`, `status`, `login`, `register`, `logout`, and `refreshUser` (current implementation exposes the fields listed above without a separate `status` or `refreshUser`).
2. The access token lives in `localStorage` (mirrored in React memory while the app runs). `localStorage` is readable by any script on the origin, so XSS is the main risk; strict output escaping and a CSP are required. Do not store passwords, bank details, or national ID images in browser storage.
3. Restore sessions with the stored token and `GET /users/me`; remove the token on logout, JWT expiration, or an invalid session.
4. The session ends when the user logs out or the JWT expires (30 minutes from issue). There is no silent refresh.
5. Attach `Authorization: Bearer <token>` in one API client, not in individual components.
6. On `401`, clear the session and redirect to `/login` once a login page exists.
7. Guard routes by `user.role`, but expect the backend to enforce the token role.
8. After an admin approves a seller application, ask the user to log in again. The approval response itself does not issue a new token.
9. Do not attempt refresh-token calls; no such endpoint exists.

## Security Notes

- `src/middlewares/validate.middleware.ts` logs `body`, `params`, and `query` for every validated request. This includes plaintext passwords on register/login/password-change and sensitive seller application fields. Treat server logs as sensitive.
- There is no rate limiting, account lockout, email verification, password reset, or refresh-token rotation.
- The JWT is not bound to a session or token version. A stolen token remains usable until expiry unless the user's role or account state causes a downstream lookup failure.
- `JWT_SECRET` must be a strong secret and must never be exposed to the frontend.
- No CORS policy exists; direct cross-origin browser calls will fail unless a proxy or backend CORS change is added.
