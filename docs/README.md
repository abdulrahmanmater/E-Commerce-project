# Documentation Index

This directory is the working documentation set for the backend and the React frontend in `frontend/`. It was written after a source-level audit of the backend on 2026-12-27 and updated on 2026-12-28 to reflect the current frontend implementation.

## Documents

| Document | Purpose |
| --- | --- |
| [ARCHITECTURE.md](./ARCHITECTURE.md) | Backend layers, request lifecycle, module flows, and architectural boundaries. |
| [API_CONTRACT.md](./API_CONTRACT.md) | Verified endpoint contract: auth, requests, success shapes, errors, and integration notes. |
| [DATABASE.md](./DATABASE.md) | Tables, enums, relationships, constraints, transactions, and schema drift. |
| [AUTH_AND_AUTHORIZATION.md](./AUTH_AND_AUTHORIZATION.md) | JWT behavior, current-user flow, role matrix, ownership rules, and token limitations. |
| [DEVELOPMENT_WORKFLOW.md](./DEVELOPMENT_WORKFLOW.md) | Local setup, commands, verification, and change workflow. |
| [FRONTEND_PLAN.md](./FRONTEND_PLAN.md) | Current frontend implementation, proposed pages, endpoint mapping, architecture, and roadmap. |
| [DECISIONS.md](./DECISIONS.md) | Decision records for frontend and integration choices. |
| [CURRENT_STATUS.md](./CURRENT_STATUS.md) | Implemented backend and frontend scope, missing functionality, and blockers. |

Agent-specific instructions live in:

- [../AGENTS.md](../AGENTS.md) - repository-wide rules.
- [../src/AGENTS.md](../src/AGENTS.md) - backend implementation rules.
- [../frontend/AGENTS.md](../frontend/AGENTS.md) - frontend implementation rules.

## Source of Truth

When documentation and implementation disagree, verify in this order:

1. `src/app.ts` and `src/routes/` for the route surface.
2. Controllers, services, repositories, schemas, and middleware for behavior.
3. `database(v2).txt` and `database/migrations/` for the database model.
4. This documentation.
5. `README.md`.

The backend source is authoritative. If behavior changes, update the affected document in the same change.

## Verification Snapshot

- Backend type-check: `npx tsc --noEmit` passes.
- Backend test suite: none configured.
- Frontend: scaffolded Vite + React + TypeScript + Tailwind app; product listing with pagination (`/`) and product details (`/products/:productId`) implemented; authentication foundation implemented (`localStorage` token key `ecommerce_access_token`, JWT `exp` validation, session restore via `GET /users/me`, `AuthProvider`/`useAuth`, centralized `401` event, automatic Bearer injection in `apiRequest`). Login/Register pages, route guards, role-based navigation, cart, checkout, orders, seller, and admin are not started. `npm run build` passes; no `typecheck` or test script.
- Database dump: `database(v2).txt`; migration `001_add_soft_delete_and_token_version.sql` is empty.
- Known drift: code filters `users.deleted_at`, but the dump does not define that column.

## Maintenance Rules

- Keep endpoint paths, methods, auth requirements, status codes, and response shapes exact.
- Label unimplemented features as missing; do not describe intended behavior as current behavior.
- Do not copy secrets or real environment values into docs.
- Record new architecture decisions in `DECISIONS.md` and update `CURRENT_STATUS.md` when a blocker is resolved.
