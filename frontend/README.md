# Frontend

React + TypeScript + Vite + Tailwind CSS client for the multi-vendor e-commerce backend. See `../docs/FRONTEND_PLAN.md` for the current implementation and roadmap, and `AGENTS.md` for frontend rules.

## Current Scope

- `/` - product listing with pagination (`GET /products?page=<page>&limit=5`)
- `/products/:productId` - product details (`GET /products/:productId`)
- `*` - not found page
- Authentication foundation: `AuthProvider`/`useAuth` mounted in `main.tsx`, access token stored in `localStorage` (`ecommerce_access_token`), JWT `exp` checks, session restore via `GET /users/me`, `auth:unauthorized` event handling, and automatic Bearer injection in `lib/api.ts`.

Login/Register pages, route guards, role-based navigation, cart, checkout, orders, seller, and admin features are not implemented yet. See `../docs/FRONTEND_PLAN.md` and `../docs/AUTH_AND_AUTHORIZATION.md`.

## Stack

- React 19, TypeScript 6, Vite 8
- Tailwind CSS v4 (`@tailwindcss/vite`)
- React Router 7 (`createBrowserRouter` + `RouterProvider`)
- TanStack Query 5
- React Hook Form and Zod (installed, not used yet)

## Development

The dev server proxies `/api` to `http://localhost:3000` with the `/api` prefix rewritten away. Run the backend on port 3000 and start the frontend:

```bash
cd frontend
npm install
npm run dev
```

Other scripts:

```bash
npm run build     # tsc -b && vite build
npm run lint      # eslint .
npm run preview   # vite preview
```

There is no `typecheck` or `test` script. Type-check with `npx tsc -b` (or rely on `npm run build`).
