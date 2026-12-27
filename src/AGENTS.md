# src/AGENTS.md

Rules for changes under `src/`. Read `../AGENTS.md` first.

## Layering

Keep responsibilities in their current layer:

| Layer | Location | Responsibility |
| --- | --- | --- |
| Routes | `src/routes/` | Path, HTTP method, middleware chain, controller binding. |
| Middleware | `src/middlewares/` | JWT auth, role authorization, Zod validation, global error formatting. |
| Controllers | `src/controllers/` | Read `req.validated` / `req.user`, call a service, set HTTP status and JSON. |
| Services | `src/services/` | Business rules, ownership checks, transactions, DTO mapping. |
| Repositories | `src/repositories/` | Parameterized SQL only. A function that takes `client` participates in the caller's transaction. |
| Schemas | `src/schemas/` | Zod validation for `body`, `params`, and `query`. |
| DTOs / types | `src/dtos/`, `src/types/` | TypeScript contracts and database row shapes. |
| Constants | `src/constants/` | Roles, statuses, sorting whitelist, payment enums. |
| Errors | `src/errors/` | Typed operational errors. |
| Utilities | `src/utils/` | JWT, password hashing, Paymob HMAC verification. |

Do not put SQL in controllers or services. Do not put business rules in routes. Do not return raw snake_case database rows to clients.

## Route and Validation Rules

- Mount new routers in `src/app.ts`; keep existing prefixes unchanged.
- Declare static paths before parameterized paths when they share a method and prefix (for example `/products/me` before `/products/:productId`).
- Validate body, params, and query with a Zod schema passed to `validate(...)`.
- `validate` writes parsed data to `req.validated.body`, `.params`, and `.query`. Controllers must read from `req.validated`, not raw `req.body` or `req.query`.
- Validation errors are `400` with `{ status: "fail", message: "Validation failed", errors: [{ field, message }] }`.
- `src/middlewares/validate.middleware.ts` currently logs request bodies. Do not add logging of passwords, tokens, bank details, or national IDs.

## Authentication and Authorization

- `auth` requires `Authorization: Bearer <token>`, verifies the JWT, and sets `req.user = { id, role }`.
- `authorize(...roles)` checks only `req.user.role`.
- Ownership checks live in services or ownership-scoped SQL, not in `authorize`.
- A seller manages products only in their own store. Order-item status updates join through product -> store -> seller profile -> user.
- Admin seller-application routes use the user ID as `:id`, not the seller profile ID.
- The token role can be stale after admin approval. Do not assume `req.user.role` reflects the current database role without a fresh login.

## SQL and Transactions

- Use parameterized queries (`$1`, `$2`, ...). Never interpolate user input into SQL.
- Sorting columns and directions come from the whitelists in `src/constants/allowed-sorting.ts`.
- Use `pool.connect()` + `BEGIN` / `COMMIT` / `ROLLBACK` for multi-write operations, and release the client in `finally`.
- Lock rows with `FOR UPDATE` where the existing flow does; do not remove locks casually.
- Preserve soft-delete filters (`deleted_at IS NULL`) and public visibility rules (`is_hidden = false`, store `status = 'OPEN'`).
- Checkout creates the order, order items, inventory reservations, deletes cart items, and creates the payment in one transaction.
- Payment webhook processing updates payment, consumes reservations, and decreases stock in one transaction.

## Response Conventions

- Controllers set status codes explicitly. Existing status codes are part of the contract.
- Most responses are camelCase DTOs. Keep `orderID` in the checkout response and `fullName` in user responses unless deliberately changing the contract.
- Pagination shape is fixed: `{ totalItems, totalPages, page, limit, hasNextPage, hasPreviousPage }`.
- Numeric database columns (`numeric`) arrive from `pg` as strings. Convert them with `Number()` before returning money amounts, except where the existing contract intentionally does otherwise. `GET /stores/:storeId/products` currently leaves `price` as a string.
- Dates are `timestamp without time zone`; JSON serialization produces ISO strings. Do not add timezone assumptions without a migration and contract change.

## Error Handling

- Throw `BadRequestError`, `UnauthorizedError`, `ForbiddenError`, `NotFoundError`, `ConflictError`, or `InternalServerError`.
- Do not send error responses directly from services.
- `BadRequestError` produces `status: "fail"` and includes `errors` (empty array when none).
- Other `AppError` subclasses produce `status: "fail"` for 4xx and `status: "error"` for 5xx.
- PostgreSQL errors are mapped in `src/middlewares/global-error-handler.ts`. Add a mapping there if a new constraint must return a specific message.
- Unknown routes have no JSON 404 handler and fall through to Express's default HTML 404.

## Known Pitfalls

- `database(v2).txt` lacks `users.deleted_at`, but user queries reference it. Confirm the live schema before changing user queries.
- `GET /products` accepts `isHidden` but ignores it in the public query; only `/products/me` applies it.
- `GET /products/:productId` returns a bare object with `storeName` but no `storeId`, images, or categories.
- Seller product updates and deletes check ownership but use `409` for ownership conflicts, not `403`.
- Deleting a product is a soft delete; it does not remove cart items that reference it.
- A failed Paymob webhook transaction resets the payment to `PENDING`; `FAILED` is not used by that path.
- The 15-minute reservation expiry is evaluated lazily by payment status/card-intention calls, not by a background job. COD confirmation does not check expiry before consuming reservations.
- There is no `cors` middleware, no refresh-token endpoint, and no token revocation.
- No test framework is configured. At minimum run `npx tsc --noEmit` after changes.

## Adding an Endpoint

1. Add or update the Zod schema.
2. Add repository SQL if needed.
3. Add service logic, ownership checks, and transaction handling.
4. Add the controller and route with the correct middleware chain.
5. Update `docs/API_CONTRACT.md`, `docs/AUTH_AND_AUTHORIZATION.md` if roles changed, and `docs/CURRENT_STATUS.md`.
6. Run `npx tsc --noEmit`.
