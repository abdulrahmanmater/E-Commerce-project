# Development Workflow

## Repository Layout

```text
repository root/
├── AGENTS.md
├── README.md
├── package.json
├── tsconfig.json
├── database(v1).txt
├── database(v2).txt
├── database/
│   └── migrations/
│       └── 001_add_soft_delete_and_token_version.sql
├── docs/
├── src/
└── frontend/
    ├── AGENTS.md
    ├── package.json
    ├── vite.config.ts
    └── src/
```

All paths in this document are relative to the repository root.

## Prerequisites

- Node.js 22 (stated in the README; `package.json` has no `engines` field).
- PostgreSQL 18 (stated in the README; the dump was produced by pg_dump 18.4).
- npm.

## Backend Setup

From the repository root:

```bash
npm install
```

Create a PostgreSQL database and configure `.env` in the repository root. Use `.env.example` as the list of variable names:

```text
PORT
DB_HOST
DB_PORT
DB_USER
DB_PASSWORD
DB_NAME
BCRYPT_SALT_ROUNDS
JWT_SECRET
PAYMOB_PUBLIC_KEY
PAYMOB_SECRET_KEY
PAYMOB_INTEGRATION_ID
PAYMOB_BASE_URL
PAYMOB_IFRAME_ID
PAYMOB_NOTIFICATION_URL
PAYMOB_REDIRECTION_URL
PAYMOB_HMAC
```

Never commit `.env` or paste its values into documentation, tickets, or chat.

### Database Initialization Caveat

The README describes running a base schema and incremental migrations, but this repository currently has:

- `database(v2).txt` - a full `pg_dump` file.
- `database/migrations/001_add_soft_delete_and_token_version.sql` - an empty file containing only a comment.
- No migration runner or migration history table.

The dump does not define `users.deleted_at`, while the source queries it. Before running the backend against a fresh database, verify the live schema or add the missing column through a deliberate migration. Do not assume the dump is sufficient.

## Commands

Run from the repository root:

| Command | Purpose |
| --- | --- |
| `npm run dev` | Start the API with `tsx watch src/server.ts`. |
| `npm run build` | Compile TypeScript to `dist/`. |
| `npm start` | Run `node dist/server.js`. |
| `npx tsc --noEmit` | Type-check without writing files. Preferred verification check. |

There is no `test`, `lint`, `format`, or `migrate` script. Do not report test results as if a suite exists.

The server listens on `process.env.PORT || 3000` and does not mount a `/api` prefix.

## Verification Checklist

For backend changes:

1. Run `npx tsc --noEmit`.
2. Re-read the changed route chain: route -> middleware -> controller -> service -> repository.
3. Confirm request validation covers `body`, `params`, and `query` as needed.
4. Confirm ownership and role checks still match `docs/AUTH_AND_AUTHORIZATION.md`.
5. Confirm SQL uses parameters and whitelisted sorting.
6. Confirm response status codes and shapes still match `docs/API_CONTRACT.md`.
7. Update the affected docs:
   - `docs/API_CONTRACT.md` for endpoint changes.
   - `docs/AUTH_AND_AUTHORIZATION.md` for auth/role changes.
   - `docs/DATABASE.md` for schema/constraint changes.
   - `docs/CURRENT_STATUS.md` when a blocker is resolved.
   - `docs/DECISIONS.md` for new architectural choices.

For documentation-only changes:

1. Verify claims against `src/` rather than relying on `README.md`.
2. Do not add endpoints or behavior that are not implemented.
3. Check that code fences and tables are well formed.

## Change Workflow

1. Read `AGENTS.md`, the relevant `src/AGENTS.md` or `frontend/AGENTS.md`, and the affected docs.
2. Locate the route in `src/routes/` and follow the call chain to the repository.
3. Make the smallest change that fits the existing layers.
4. Do not introduce a new framework, ORM, validation library, or response convention without an explicit decision.
5. Run `npx tsc --noEmit`.
6. Update docs in the same change.
7. Report exactly what changed, what was verified, and what remains blocked.

## Frontend Workflow

The frontend is scaffolded as a separate Vite + React + TypeScript + Tailwind CSS app in `frontend/` (product listing, product details, API client, and authentication foundation implemented; see `docs/FRONTEND_PLAN.md`).

From `frontend/`:

```bash
npm install
npm run dev       # vite dev server, proxies /api to http://localhost:3000
npm run build     # tsc -b && vite build
npm run lint      # eslint .
npm run preview   # serve the production build locally
```

Checks:

- Type check: there is no `typecheck` script. Run `npx tsc -b` or `npx tsc -p tsconfig.app.json --noEmit`; `npm run build` also runs `tsc -b`.
- Build: `npm run build`.
- Lint: `npm run lint`.
- Tests: none configured. Do not report test results as if a suite exists.

The dev server proxies `/api` to `http://localhost:3000` with the `/api` prefix rewritten away (`frontend/vite.config.ts`), and the API client defaults to `VITE_API_BASE_URL=/api`. Production still needs a same-origin reverse proxy. See `docs/FRONTEND_PLAN.md` and `frontend/AGENTS.md`.

Do not install frontend dependencies or add a new frontend library unless the task asks for it. Do not import backend source into the frontend.

## Environment and Secrets

- Backend secrets belong only in `.env` on the server.
- Frontend may receive only public build-time values such as `VITE_API_BASE_URL` and `VITE_PAYMOB_IFRAME_ID`.
- `PAYMOB_SECRET_KEY`, `PAYMOB_HMAC`, `JWT_SECRET`, database credentials, and `PAYMOB_NOTIFICATION_URL` configuration details must not be exposed to the browser.
- Paymob webhook and redirect URLs must be configured in the backend environment and, for the redirect, match a frontend route.

## Git Hygiene

- Do not commit `.env`, `node_modules/`, `dist/`, or local logs.
- Check `git status` from the repository root before committing.
- Do not rewrite or discard unrelated changes.
