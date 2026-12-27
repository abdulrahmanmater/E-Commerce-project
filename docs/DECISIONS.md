# Decisions

Architecture and integration decisions for the backend and planned frontend. Statuses reflect the current planning baseline, not a claim that every item has been implemented.

## ADR-001 - Separate Frontend Application

- **Date:** 2026-12-27
- **Status:** Accepted (project decision)
- **Context:** The backend is an Express + TypeScript + PostgreSQL API. The next phase is a browser client.
- **Decision:** Create a separate React + TypeScript + Vite + Tailwind CSS application under `frontend/`. Keep the backend independent.
- **Consequences:**
  - Frontend and backend can be developed, built, and deployed separately.
  - API types must be maintained in the frontend from `docs/API_CONTRACT.md`; backend source is not imported.
  - Browser integration must solve CORS or use a proxy.

## ADR-002 - Backend Unchanged During Frontend Preparation

- **Date:** 2026-12-27
- **Status:** Accepted (Task 0 constraint)
- **Context:** The frontend needs a reliable contract before components are written, and backend changes during the audit would invalidate findings.
- **Decision:** Perform the preparation audit read-only. Do not modify backend behavior, database state, dependencies, or the frontend directory during that audit.
- **Consequences:**
  - The audit documents existing behavior and gaps instead of patching them.
  - Backend work items are recorded as blockers and future changes, not implemented during the audit.

## ADR-003 - Source Code Is the Contract of Record

- **Date:** 2026-12-27
- **Status:** Accepted
- **Context:** `README.md` lags the implementation in several places, including the register response and old "future work" sections.
- **Decision:** Verify behavior against `src/routes`, controllers, services, repositories, schemas, and middleware. Update docs from that verification. Treat README as secondary.
- **Consequences:**
  - `docs/API_CONTRACT.md` is the frontend reference.
  - Contract changes require source and documentation changes in the same commit.
  - Documentation must explicitly label missing behavior rather than infer it.

## ADR-004 - Use a Vite Proxy Instead of Backend CORS for Now

- **Date:** 2026-12-27
- **Status:** Proposed
- **Context:** `src/app.ts` has no CORS middleware. Vite runs on a different port from the API, so browser preflight requests will fail.
- **Decision:** In development, proxy `/api` from Vite to `http://localhost:3000` and rewrite away the `/api` prefix. In production, use a same-origin reverse proxy that maps `/api` to the backend. Add backend CORS only if direct cross-origin calls become a requirement.
- **Consequences:**
  - No backend change is required to start frontend work.
  - Frontend code uses `VITE_API_BASE_URL=/api`.
  - Production deployment must configure the proxy consistently.
  - Paymob redirect and webhook URLs must be configured separately because they are not browser API calls.

## ADR-005 - Per-Endpoint Response Types, Not a Global Envelope

- **Date:** 2026-12-27
- **Status:** Proposed
- **Context:** Responses are inconsistent: some are wrapped with `message`, some are bare objects, and one is a bare array.
- **Decision:** Define response types per endpoint in `frontend/src/types/api.ts` and keep endpoint functions explicit. Normalize only errors through one `ApiError` type.
- **Consequences:**
  - No generic `response.data` unwrapping that hides contract differences.
  - Frontend changes are localized when an endpoint contract changes.
  - The API client remains small and predictable.

## ADR-006 - Access Token in Memory plus sessionStorage; No Refresh Assumption

- **Date:** 2026-12-27
- **Status:** Proposed
- **Context:** The backend issues a 30-minute JWT and has no refresh, logout, or revocation endpoint.
- **Decision:** Keep the access token in React memory and mirror it to `sessionStorage` for reload persistence. Bootstrap with `GET /users/me`. Log out locally when the token expires or a `401` occurs. Do not attempt token refresh.
- **Consequences:**
  - Users must log in again after 30 minutes or after closing the browser session.
  - XSS can still read `sessionStorage`; strict output escaping and a CSP are required.
  - A future refresh/rotation design would require backend endpoints and a new ADR.

## ADR-007 - Force Re-Login After Seller Approval

- **Date:** 2026-12-27
- **Status:** Proposed (workaround)
- **Context:** Admin approval updates the database role to `SELLER`, but existing JWTs keep the old `CUSTOMER` role until expiry.
- **Decision:** After the applicant sees `sellerStatus: "APPROVED"`, prompt them to log in again. Seller route guards require a token with `role: "SELLER"`.
- **Consequences:**
  - Seller access works immediately after re-login without a backend change.
  - The UX has one extra login step after approval.
  - A token-version or refresh mechanism would remove the need for this workaround.

## ADR-008 - Do Not Mock Missing Backend Endpoints

- **Date:** 2026-12-27
- **Status:** Accepted
- **Context:** Several planned pages depend on endpoints that do not exist: addresses, seller orders, admin order/payment lists, product images, and category listing.
- **Decision:** Do not create mock APIs, hardcoded IDs, or fake endpoint documentation. Build only features whose backend contract exists. Disable or clearly label blocked actions.
- **Consequences:**
  - The frontend will not present false functionality.
  - Some pages remain partial until backend work is completed.
  - Integration tests will not depend on fake services that diverge from the backend.

## ADR-009 - Client-Built Paymob Iframe URL and Status Polling

- **Date:** 2026-12-27
- **Status:** Proposed
- **Context:** `POST /payments/:paymentId/card-intention` returns `{ paymentId, clientSecret }`. The backend config has `PAYMOB_IFRAME_ID`, but does not return an iframe URL. Paymob redirects to the configured `PAYMOB_REDIRECTION_URL`, and the webhook is server-to-server.
- **Decision:** Store `paymentId` and `orderId` in `sessionStorage`, build the Paymob iframe URL in the frontend from `clientSecret` and `VITE_PAYMOB_IFRAME_ID`, and poll `GET /payments/:paymentId` on the callback route. Do not trust callback query parameters for final status.
- **Consequences:**
  - The frontend needs a public Paymob iframe ID configuration value.
  - The backend must have a publicly reachable webhook URL and a redirect URL pointing to the frontend callback route.
  - The callback route must handle the case where the payment ID is missing from browser storage.

## ADR-010 - Defer Admin COD Operations Until Admin Listing Exists

- **Date:** 2026-12-27
- **Status:** Proposed
- **Context:** `PATCH /payments/:paymentId/confirm-cod` exists, but admins have no endpoint to list orders/payments or discover `paymentId`. `GET /orders` returns only the admin's own purchases.
- **Decision:** Do not build an admin COD confirmation screen until a backend admin order/payment listing exists. The same rule applies to seller order management until a seller order listing exists.
- **Consequences:**
  - Admin and seller portals initially cover only supported flows: seller products, store read-only info, admin seller applications.
  - Backend work is required before order operations pages can be considered complete.
  - No hardcoded IDs or database access from the frontend will be used as a workaround.

## ADR-011 - Normalize Numeric Prices at the API Boundary

- **Date:** 2026-12-27
- **Status:** Proposed
- **Context:** PostgreSQL `numeric` values arrive as strings. Most services convert with `Number()`, but `GET /stores/:storeId/products` returns `price` as a string.
- **Decision:** Frontend API mapping functions normalize money fields to numbers before formatting or arithmetic. Display formatting uses `Intl.NumberFormat` with EGP.
- **Consequences:**
  - Components do not branch on whether a price is a string or number.
  - Authoritative totals still come from the backend; the frontend does not compute checkout totals from line items for submission.

## ADR-012 - Record Schema Drift as a Release Blocker

- **Date:** 2026-12-27
- **Status:** Accepted (risk decision)
- **Context:** `database(v2).txt` lacks `users.deleted_at`, while code references it; the only migration file is empty.
- **Decision:** Treat the mismatch as a P0 blocker to verify before frontend integration. Do not silently patch production data. Resolve through a reviewed migration or confirmation that the live database already has the column.
- **Consequences:**
  - Fresh environments built only from the dump may fail.
  - The database documentation remains explicit about the discrepancy.
  - Any fix must update `database(v2).txt` or add a real migration and `docs/DATABASE.md`.
