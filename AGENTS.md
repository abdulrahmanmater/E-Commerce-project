# AGENTS.md

This file governs the entire repository rooted at this directory.

## Project

Multi-vendor e-commerce backend built with Node.js, Express 5, TypeScript, PostgreSQL, and raw SQL (`pg`). A separate React frontend lives under `frontend/` (Vite + React + TypeScript + Tailwind; public product catalog and authentication foundation implemented so far) and must remain independent of the backend.

## Source of Truth

Use this order when facts disagree:

1. Backend source code in `src/`, especially `src/routes/`, `src/controllers/`, `src/services/`, `src/repositories/`, `src/schemas/`, and `src/middlewares/`.
2. Database dump in `database(v2).txt` and migrations in `database/migrations/`.
3. Documentation in `docs/`.
4. `README.md` last. It may lag behind the implementation.

Never document or call an endpoint that does not exist in `src/routes/` and `src/app.ts`.

## Commands

Run from the repository root:

```bash
npm install
npm run dev          # tsx watch src/server.ts
npm run build        # tsc -> dist/
npm start            # node dist/server.js
npx tsc --noEmit     # type-check without emitting files
```

There is no test script, lint script, or migration runner. Do not claim tests passed when none exist.

## Architecture

```text
Request
  -> src/routes/*.routes.ts
  -> auth / authorize / validate middleware
  -> src/controllers/*
  -> src/services/*
  -> src/repositories/*
  -> PostgreSQL
```

- Controllers translate HTTP input/output only.
- Services own business rules, ownership checks, and transactions.
- Repositories own parameterized SQL; functions receiving `client` run inside the caller's transaction.
- Zod schemas validate `body`, `params`, and `query`; validated data is stored in `req.validated`.
- Errors are thrown as typed errors and formatted by `src/middlewares/global-error-handler.ts`.
- Response fields are camelCase even though database columns are snake_case.

## Hard Rules

- Do not expose or commit `.env`, credentials, JWT secrets, database passwords, or Paymob keys.
- Do not modify the database or run destructive SQL unless the user explicitly asks.
- Do not add mock APIs, fake endpoints, or fake contract documentation.
- Do not assume the README describes the implementation correctly.
- Keep the backend independent. Frontend code belongs in `frontend/` and must not import backend source files.
- Use parameterized SQL and the existing sorting whitelist; never interpolate user input into SQL.
- Preserve existing API response shapes unless the task explicitly changes the contract and updates `docs/API_CONTRACT.md`.
- Follow the existing layering and file naming instead of introducing a new pattern for one feature.

## Known Issues and Blockers

- `database(v2).txt` does not define `users.deleted_at`, while many queries filter on it. The migration file is empty. Verify the live database before relying on a fresh import of the dump.
- No CORS middleware is configured in `src/app.ts`. The frontend dev server uses a Vite proxy (`/api` -> `http://localhost:3000`); production needs a same-origin reverse proxy or a future backend CORS change.
- No addresses API exists, so checkout cannot be completed through the API alone.
- No seller order-list endpoint exists; sellers can only update an order item status when they already know the order item ID.
- No admin order/payment list exists; COD confirmation requires a payment ID that the admin UI cannot discover through the API.
- Authentication has no refresh token or revocation. Role changes are not reflected in an existing JWT until the user logs in again.
- Product images, category listing, search, store details, and store updates are not implemented.
- `src/middlewares/validate.middleware.ts` logs request bodies, including login/register passwords. Do not add more sensitive logging.
- `GET /stores/:storeId/products` returns `price` as a numeric string; most other product responses convert it to a number.

## Documentation Map

- `docs/README.md` - index and maintenance rules.
- `docs/ARCHITECTURE.md` - backend layers and request flows.
- `docs/API_CONTRACT.md` - verified endpoint contract.
- `docs/DATABASE.md` - tables, enums, constraints, transactions, schema drift.
- `docs/AUTH_AND_AUTHORIZATION.md` - JWT, roles, ownership, token lifecycle.
- `docs/DEVELOPMENT_WORKFLOW.md` - setup, commands, verification, contribution workflow.
- `docs/FRONTEND_PLAN.md` - current frontend implementation, pages, endpoint mapping, frontend architecture, roadmap.
- `docs/DECISIONS.md` - architecture and integration decisions.
- `docs/CURRENT_STATUS.md` - implemented features, blockers, next steps.
- `src/AGENTS.md` - backend-specific rules.
- `frontend/AGENTS.md` - frontend-specific rules.

## Definition of Done

- Type-check passes with `npx tsc --noEmit`.
- Changed behavior is reflected in the relevant docs, especially `docs/API_CONTRACT.md` and `docs/CURRENT_STATUS.md`.
- No secrets, fake endpoints, or unrequested database changes are introduced.
- The final response states what changed, what was verified, and what remains blocked.
