# E-Commerce Backend API

A production-inspired multi-vendor E-Commerce backend built with **Node.js 22**, **Express 5**, **TypeScript**, and **PostgreSQL 18**.

The goal of this project is not only to build an e-commerce API, but also to follow real-world backend architecture and engineering practices similar to those used in production systems: transactional checkout, inventory reservations, row-level locking, and verified payment webhooks.

---

# Table of Contents

- [Features](#features)
- [Tech Stack](#tech-stack)
- [Architecture](#architecture)
- [Project Structure](#project-structure)
- [Domain Model and Status Enums](#domain-model-and-status-enums)
- [Getting Started](#getting-started)
- [Environment Variables](#environment-variables)
- [Conventions](#conventions)
- [API Reference](#api-reference)
- [Checkout, Reservations and Payment Flow](#checkout-reservations-and-payment-flow)
- [Paymob Webhook](#paymob-webhook)
- [Concurrency and Data Integrity](#concurrency-and-data-integrity)
- [Postman](#postman)
- [Security Notes](#security-notes)
- [Roadmap](#roadmap)

---

# Features

## Authentication

- User Registration
- User Login
- Password Hashing using bcrypt
- JWT Access Token Generation (expires in 30 minutes)
- Protected Routes
- Authentication Middleware (`Authorization: Bearer <token>`)

## Authorization

- Role-Based Authorization (RBAC): `CUSTOMER`, `SELLER`, `ADMIN`
- Ownership Authorization Middleware
- Seller Ownership Validation (a seller can only manage products of their own store)
- Custom Authorization Middleware (`authorize(...roles)`)

## User Management

- Get Current User
- Update Profile (full name, email)
- Change Password (old password, new password, confirmation)
- Delete Account (soft delete)

## Seller Onboarding

- Apply to become a seller (seller profile + store in one request)
- National ID, national ID image, and bank account details
- Application status tracking (`PENDING`, `APPROVED`, `REJECTED`)
- Re-apply after a rejection
- Admin review: list, view, approve, reject
- Approval opens the store and upgrades the user role to `SELLER`

## Product Management

- Create Product
- Get Product by ID
- Update Product (partial update)
- Soft Delete Product
- Get All Public Products
- Get Seller's Products
- Product Ownership Validation
- Hidden Products (toggle visibility)
- Product Quantity Management
- Product Price Filtering
- Unique product name per store

## Product Querying

The product listing APIs support:

- Pagination
- Category Filtering
- Minimum Price Filtering
- Maximum Price Filtering
- Hidden Filtering (seller listing)
- Sorting by:
  - Price
  - Name
  - Created At
  - Updated At

- Ascending / Descending Sorting
- Stable secondary sorting by Product ID
- `hasNextPage`
- `hasPreviousPage`
- `totalItems`
- `totalPages`

## Stores

- Store status lifecycle (`PENDING`, `OPEN`, `REJECTED`, `HIDDEN`)
- Public store product listing with the same pagination, filtering and sorting as products

## Shopping Cart

- One cart per user, created lazily on first add
- Add Item (merges quantity if the product is already in the cart)
- Update Item Quantity
- Remove Item
- Clear Cart
- Cart Totals (line subtotals and cart total)
- Stock validation on every add and update
- Cart row locking so cart mutations and checkout never run at the same time

## Checkout

- Single transactional checkout (`BEGIN` ... `COMMIT`, full `ROLLBACK` on any failure)
- Cart and product row locking (`FOR UPDATE`)
- Available stock calculation that accounts for active reservations
- Validation of hidden, deleted and out-of-service products and stores
- Address ownership validation
- Order and order items creation with price snapshots
- Inventory reservations created at checkout
- Cart items cleared on success
- Payment record created in the same transaction
- Payment methods: `COD` and `CARD`

## Orders

- List the current user's orders (pagination, sorting, price filters)
- Get a single order with its items (paginated, sortable, filterable)
- Per-item status tracking with a strict status state machine
- Seller updates the status of items in their own store
- Customer order cancellation with reservation release and payment cancellation

## Payments

- Card payment via **Paymob** (payment intention + client secret)
- Cash on Delivery with admin confirmation after delivery
- Payment status polling endpoint
- Payment amount verification against order total and item totals
- Reservation expiry handling
- Automatic payment reset to `PENDING` after a failed attempt so the customer can retry

## Paymob Webhook

- HMAC-SHA512 signature verification
- Constant-time comparison (`crypto.timingSafeEqual`)
- Zod validation of the webhook payload
- Amount and currency verification against the stored payment
- Idempotent processing (duplicate deliveries are safe)
- Reconciliation logging when Paymob reports success for an already closed payment
- Stock decrement and reservation consumption inside the same transaction as the payment update

## Validation

- Request Validation using Zod
- Strong Type Safety with TypeScript DTOs
- Body, Params and Query validation through one middleware
- Query Parameter Validation
- Pagination Parameter Validation
- Filtering Parameter Validation
- Sorting is whitelisted (user input never reaches SQL as a column name)

## Error Handling

- Global Error Handler
- Custom Error Classes
- Centralized Error Responses
- PostgreSQL error code mapping (unique violations, missing fields, bad references, invalid input)

Supported Custom Errors:

- BadRequestError (400)
- UnauthorizedError (401)
- ForbiddenError (403)
- NotFoundError (404)
- ConflictError (409)
- InternalServerError (500)

## Database

- PostgreSQL
- Connection Pool (`pg`)
- Parameterized Queries
- Raw SQL Queries
- Foreign Key Relationships
- PostgreSQL ENUMs
- Soft Delete
- Database Constraints
- Transactions with explicit row locks
- Layered Repository Pattern
- SQL migrations

## Architecture

- Layered Architecture
- Controllers
- Services
- Repositories
- DTOs
- Middlewares
- Utilities
- Validation Schemas
- Database Types
- Centralized Constants

---

# Tech Stack

| Area | Technology |
| --- | --- |
| Runtime | Node.js 22 |
| Language | TypeScript |
| Framework | Express 5 |
| Database | PostgreSQL 18 (`pg`, raw SQL) |
| Validation | Zod |
| Auth | JSON Web Tokens (`jsonwebtoken`), bcrypt |
| Payments | Paymob (Intention API) |
| Dev tooling | tsx |

---

# Architecture

Every request goes through the same layers:

```text
Request
  -> Route            (path, method, middleware chain)
  -> auth             (verify JWT)
  -> authorize        (role check)
  -> validate         (Zod: body, params, query)
  -> Controller       (HTTP in / out only)
  -> Service          (business rules, transactions)
  -> Repository       (raw parameterized SQL)
  -> PostgreSQL
```

- **Controllers** read the validated request and return the HTTP response. No business logic.
- **Services** own business rules and open transactions when several writes must succeed or fail together.
- **Repositories** contain only SQL. Functions that take a `client` run inside the caller's transaction.
- **Errors** are thrown as typed errors and converted to JSON responses in one place.

---

# Project Structure

```text
src/
├── app.ts                 # Express app and route mounting
├── server.ts              # Entry point
├── config/                # db pool, Paymob config
├── constants/             # statuses, roles, sorting whitelists, payment enums
├── controllers/           # HTTP layer
├── dtos/                  # Request / response types
├── errors/                # Custom error classes
├── interfaces/
├── middlewares/           # auth, authorize, validate, canManageUser, error handler
├── repositories/          # SQL
├── routes/                # Route definitions
├── schemas/               # Zod schemas
├── services/              # Business logic
├── types/                 # Database row types
└── utils/                 # jwt, password, Paymob HMAC verification
database/
└── migrations/            # SQL migrations
```

---

# Domain Model and Status Enums

## User Roles

| Role | Description |
| --- | --- |
| `CUSTOMER` | Default role. Can browse, use the cart, check out, apply to become a seller. |
| `SELLER` | Approved seller. Manages products and order item statuses of their own store. |
| `ADMIN` | Reviews seller applications and confirms COD payments. |

## Seller Application Status

`PENDING` -> `APPROVED` or `REJECTED`

## Store Status

| Status | Meaning |
| --- | --- |
| `PENDING` | Created with the seller application, waiting for review |
| `OPEN` | Approved. Products can be created and bought |
| `REJECTED` | Application rejected |
| `HIDDEN` | Not visible |

Checkout fails with `409` if a store in the cart is not `OPEN`.

## Order Status

`ACTIVE`, `CANCELLED`

## Order Item Status

`PENDING`, `CONFIRMED`, `PROCESSING`, `SHIPPED`, `DELIVERED`, `CANCELLED`

Allowed transitions (a seller sets the **new** status, the item must currently be in one of the listed states):

| New status | Allowed from |
| --- | --- |
| `CONFIRMED` | `PENDING` |
| `PROCESSING` | `CONFIRMED` |
| `SHIPPED` | `PROCESSING` |
| `DELIVERED` | `SHIPPED` |
| `CANCELLED` | `PENDING`, `CONFIRMED`, `PROCESSING` |
| `PENDING` | not settable (initial state only) |

```text
PENDING -> CONFIRMED -> PROCESSING -> SHIPPED -> DELIVERED
   \            \             \
    +------------+-------------+--> CANCELLED
```

## Payment Method

`COD`, `CARD`

## Payment Status

| Status | Meaning |
| --- | --- |
| `PENDING` | Created, waiting for the customer to start payment (or reset after a failed card attempt) |
| `PROCESSING` | A Paymob intention was created, waiting for the webhook |
| `PAID` | Confirmed (Paymob webhook for `CARD`, admin for `COD`) |
| `FAILED` | Payment failed |
| `EXPIRED` | The inventory reservation expired before payment |
| `CANCELLED` | The order was cancelled |
| `REFUNDED` | Refunded |

---

# Getting Started

## Prerequisites

- Node.js 22
- PostgreSQL 18
- A Paymob account (only needed for card payments)

## 1. Clone and install

```bash
git clone https://github.com/abdulrahmanmater/E-Commerce-project.git
cd E-Commerce-project
npm install
```

## 2. Create the database

```bash
createdb ecommerce
# or from psql:  CREATE DATABASE ecommerce;
```

## 3. Configure the environment

```bash
cp .env.example .env
```

Fill in the values (see [Environment Variables](#environment-variables)).

## 4. Run the migrations

Apply the SQL files in `database/migrations/` in numeric order.

```bash
# 1) base schema
psql -U <db_user> -d <db_name> -f database/migrations/<BASE_SCHEMA_FILE>.sql

# 2) incremental migrations
psql -U <db_user> -d <db_name> -f database/migrations/001_add_soft_delete_and_token_version.sql
```

> Replace `<BASE_SCHEMA_FILE>` with the real file name of your base schema.

On Windows PowerShell, run the same `psql` command with the full path if `psql` is not in your `PATH`, for example `& "C:\Program Files\PostgreSQL\18\bin\psql.exe" -U postgres -d ecommerce -f database\migrations\001_add_soft_delete_and_token_version.sql`.

## 5. Start the server

```bash
# development (watch mode)
npm run dev

# production
npm run build
npm start
```

The API listens on `http://localhost:3000` (or `PORT`).

## Scripts

| Script | Command | Description |
| --- | --- | --- |
| `dev` | `tsx watch src/server.ts` | Run with auto reload |
| `build` | `tsc` | Compile to `dist/` |
| `start` | `node dist/server.js` | Run the compiled build |

---

# Environment Variables

| Variable | Description |
| --- | --- |
| `PORT` | HTTP port (example: `3000`) |
| `DB_HOST` | PostgreSQL host |
| `DB_PORT` | PostgreSQL port (default `5432`) |
| `DB_USER` | PostgreSQL user |
| `DB_PASSWORD` | PostgreSQL password |
| `DB_NAME` | Database name |
| `BCRYPT_SALT_ROUNDS` | bcrypt cost factor |
| `JWT_SECRET` | Secret used to sign access tokens. The app refuses to start without it |
| `PAYMOB_PUBLIC_KEY` | Paymob public key |
| `PAYMOB_SECRET_KEY` | Paymob secret key (server side only) |
| `PAYMOB_INTEGRATION_ID` | Paymob card integration ID |
| `PAYMOB_BASE_URL` | Paymob API base URL |
| `PAYMOB_IFRAME_ID` | Paymob iframe ID |
| `PAYMOB_NOTIFICATION_URL` | Public URL of `POST /payments/paymob/webhook` |
| `PAYMOB_REDIRECTION_URL` | Where Paymob sends the customer after paying |
| `PAYMOB_HMAC` | Paymob HMAC secret used to verify webhooks |

Never commit `.env`.

---

# Conventions

## Authentication header

```http
Authorization: Bearer <accessToken>
```

## Pagination object

Every paginated endpoint returns:

```json
{
  "pagination": {
    "totalItems": 42,
    "totalPages": 5,
    "page": 1,
    "limit": 10,
    "hasNextPage": true,
    "hasPreviousPage": false
  }
}
```

## Error format

```json
{
  "status": "error",
  "message": "The product not found"
}
```

Validation errors (`400`) also include the failing fields:

```json
{
  "status": "error",
  "message": "Validation failed",
  "errors": [
    { "field": "email", "message": "Invalid email" },
    { "field": "password", "message": "Password must be at least 8 characters" }
  ]
}
```

## Common status codes

| Code | Meaning |
| --- | --- |
| `200` | OK |
| `201` | Created |
| `400` | Validation error or invalid request |
| `401` | Missing, invalid or expired token, or wrong credentials |
| `403` | Role not allowed |
| `404` | Resource not found |
| `409` | Conflict (duplicate, wrong state, ownership) |
| `500` | Internal server error |

## Database error mapping

| PostgreSQL code | HTTP | Message |
| --- | --- | --- |
| `23505` unique violation | `409` | `Email already exists`, `National ID already exists`, `Bank account number already exists`, `A product with this name already exists in your store`, or `A unique value already exists` |
| `23502` not null violation | `400` | `A required field is missing` |
| `23503` foreign key violation | `400` | `Invalid reference` |
| `22P02` invalid text representation | `400` | `Invalid input syntax` |
| other | `500` | `Database error` |

---

# API Reference

## Endpoint Summary

| Method | Endpoint | Access | Description |
| --- | --- | --- | --- |
| GET | `/` | ADMIN, SELLER | Health check |
| POST | `/auth/register` | Public | Register |
| POST | `/auth/login` | Public | Login |
| GET | `/users/me` | Auth | Current user |
| PATCH | `/users/me` | Auth | Update profile |
| PATCH | `/users/me/password` | Auth | Change password |
| DELETE | `/users/me` | Auth | Delete account |
| POST | `/sellers` | CUSTOMER, SELLER | Apply to become a seller |
| GET | `/sellers/me` | Auth | My seller application |
| GET | `/admin/seller-applications` | ADMIN | List applications |
| GET | `/admin/seller-applications/:id` | ADMIN | Get application by user ID |
| PATCH | `/admin/seller-applications/:id/approve` | ADMIN | Approve |
| PATCH | `/admin/seller-applications/:id/reject` | ADMIN | Reject |
| GET | `/products` | Public | List public products |
| GET | `/products/:productId` | Public | Get product |
| GET | `/products/me` | SELLER | My products |
| POST | `/products` | SELLER | Create product |
| PATCH | `/products/:productId` | SELLER | Update product |
| PATCH | `/products/:productId/visibility` | SELLER | Hide / show product |
| DELETE | `/products/:productId` | SELLER | Soft delete product |
| GET | `/stores/:storeId/products` | Public | Store products |
| GET | `/carts` | Auth | Get cart |
| POST | `/carts/items` | Auth | Add item |
| PATCH | `/carts/items/:productId` | Auth | Update item quantity |
| DELETE | `/carts/items/:productId` | Auth | Remove item |
| DELETE | `/carts` | Auth | Clear cart |
| POST | `/checkout` | Auth | Checkout |
| GET | `/orders` | Auth | List my orders |
| GET | `/orders/:orderId` | Auth | Get my order |
| PATCH | `/orders/:orderId/cancel` | Auth | Cancel my order |
| PATCH | `/orders/order-items/:orderItemId/status` | SELLER | Update order item status |
| POST | `/payments/:paymentId/card-intention` | Auth | Start card payment |
| GET | `/payments/:paymentId` | Auth | Payment status |
| PATCH | `/payments/:paymentId/confirm-cod` | ADMIN | Confirm COD payment |
| POST | `/payments/paymob/webhook` | Paymob | Payment notification |

---

## Authentication

### Register

`POST /auth/register`

```json
{
  "fullname": "Ahmed Hassan",
  "email": "ahmed@example.com",
  "password": "StrongPass123"
}
```

| Field | Rules |
| --- | --- |
| `fullname` | 3 to 100 characters |
| `email` | valid email, lowercased and trimmed |
| `password` | 8 to 128 characters |

Response `201`:

```json
{
  "message": "User created successfully"
}
```

Errors: `400` validation, `409` `Email already exists`.

### Login

`POST /auth/login`

```json
{
  "email": "ahmed@example.com",
  "password": "StrongPass123"
}
```

Response `200`:

```json
{
  "message": "Login successful",
  "user": {
    "id": 1,
    "fullName": "Ahmed Hassan",
    "email": "ahmed@example.com",
    "role": "CUSTOMER"
  },
  "tokens": {
    "accessToken": "<jwt>"
  }
}
```

Errors: `401` `the Password or email is incorrect` (same message for unknown email and wrong password).

---

## Users

All user endpoints require authentication and act on the current user.

### Get current user

`GET /users/me` -> `200` `{ "message": "User found successfully", ... }`

### Update profile

`PATCH /users/me`

```json
{
  "fullname": "Ahmed H.",
  "email": "new@example.com"
}
```

At least one field is required. Response `200`: `{ "message": "Profile updated successfully", ... }`

### Change password

`PATCH /users/me/password`

```json
{
  "oldPassword": "StrongPass123",
  "newPassword": "EvenStronger456",
  "confirmationNewPassword": "EvenStronger456"
}
```

Response `200`: `{ "message": "Password updated successfully" }`. Validation fails with `Passwords do not match` if the confirmation differs.

### Delete account

`DELETE /users/me` -> `200` `{ "message": "Account deleted successfully" }`

---

## Seller Onboarding

### Apply to become a seller

`POST /sellers` (roles: `CUSTOMER`, `SELLER`)

```json
{
  "seller": {
    "nationalId": "29801011234567",
    "nationalIdImage": "https://example.com/id.jpg",
    "bankAccountNumber": "1234567890",
    "bankName": "CIB"
  },
  "store": {
    "name": "Ahmed Electronics"
  }
}
```

| Field | Rules |
| --- | --- |
| `seller.nationalId` | exactly 14 characters |
| `seller.nationalIdImage` | string |
| `seller.bankAccountNumber` | 5 to 20 characters |
| `seller.bankName` | 3 to 50 characters |
| `store.name` | 3 to 50 characters |

Response `201`:

```json
{
  "message": "Your application has been submitted successfully, and will be reviewed shortly.",
  "user": { "id": 1, "email": "ahmed@example.com", "fullName": "Ahmed Hassan", "role": "CUSTOMER" },
  "seller": { "id": 7, "bankName": "CIB", "status": "PENDING" },
  "store": { "id": 7, "name": "Ahmed Electronics", "sellerId": 7, "status": "PENDING" }
}
```

Rules:

- `409` if the user is already a seller or has an approved application.
- `409` if the previous application is still `PENDING`.
- A previously `REJECTED` application is replaced by the new one.
- `409` on duplicate national ID or bank account number.

### My application

`GET /sellers/me` -> `200`

```json
{
  "message": "Seller application retrieved successfully",
  "application": {
    "userId": 1,
    "fullName": "Ahmed Hassan",
    "email": "ahmed@example.com",
    "role": "CUSTOMER",
    "nationalId": "29801011234567",
    "nationalIdImage": "https://example.com/id.jpg",
    "bankName": "CIB",
    "storeId": 7,
    "storeName": "Ahmed Electronics",
    "sellerStatus": "PENDING",
    "storeStatus": "PENDING"
  }
}
```

Errors: `404` `Application not found`.

---

## Admin

All admin endpoints require the `ADMIN` role. `:id` is the **user ID** of the applicant.

### List applications

`GET /admin/seller-applications` -> `200` an array:

```json
[
  {
    "id": 1,
    "fullName": "Ahmed Hassan",
    "email": "ahmed@example.com",
    "role": "CUSTOMER",
    "nationalId": "29801011234567",
    "nationalIdImage": "https://example.com/id.jpg",
    "bankName": "CIB",
    "storeName": "Ahmed Electronics",
    "status": "PENDING",
    "storeStatus": "PENDING"
  }
]
```

### Get application

`GET /admin/seller-applications/:id` -> `200` one object in the same shape. `404` `Application not found`.

### Approve

`PATCH /admin/seller-applications/:id/approve`

In one transaction: seller status -> `APPROVED`, store status -> `OPEN`, user role -> `SELLER`.

```json
{
  "message": "The application has been approved successfully.",
  "user": { "id": 1, "fullName": "Ahmed Hassan", "email": "ahmed@example.com", "role": "SELLER" },
  "seller": { "id": 7, "bankName": "CIB", "status": "APPROVED" },
  "store": { "id": 7, "name": "Ahmed Electronics", "status": "OPEN" }
}
```

`409` `Application has already been reviewed` if it is not `PENDING`.

### Reject

`PATCH /admin/seller-applications/:id/reject`

Seller status -> `REJECTED`, store status -> `REJECTED`. Same response shape, message `The application has been rejected successfully.`. The user can apply again.

---

## Products

### List public products

`GET /products`

| Query | Type | Default | Description |
| --- | --- | --- | --- |
| `page` | integer >= 1 | `1` | Page number |
| `limit` | integer 1 to 100 | `10` | Items per page |
| `category` | string | none | Category filter (lowercased) |
| `minPrice` | number > 0 | none | Minimum price |
| `maxPrice` | number > 0 | none | Maximum price |
| `isHidden` | `true` / `false` | none | Hidden filter |
| `sorting` | `price`, `name`, `createdAt`, `updatedAt` | `updatedAt` | Sort field |
| `sortOrder` | `asc`, `desc` | `asc` | Sort direction |

Example:

```http
GET /products?page=2&limit=5&minPrice=100&maxPrice=1000&sorting=price&sortOrder=desc
```

Response `200`:

```json
{
  "products": [
    {
      "store": { "id": 7, "name": "Ahmed Electronics" },
      "product": {
        "id": 12,
        "name": "Wireless Mouse",
        "price": 350,
        "quantity": 40,
        "description": "2.4GHz wireless mouse",
        "updatedAt": "2026-11-20T10:15:00.000Z",
        "createdAt": "2026-11-01T09:00:00.000Z"
      }
    }
  ],
  "pagination": {
    "totalItems": 11,
    "totalPages": 3,
    "page": 2,
    "limit": 5,
    "hasNextPage": true,
    "hasPreviousPage": true
  }
}
```

Results use a stable secondary sort by product ID so pages never overlap.

### Get product by ID

`GET /products/:productId` -> `200`

```json
{
  "storeName": "Ahmed Electronics",
  "id": 12,
  "name": "Wireless Mouse",
  "price": 350,
  "quantity": 40,
  "description": "2.4GHz wireless mouse",
  "updatedAt": "2026-11-20T10:15:00.000Z",
  "createdAt": "2026-11-01T09:00:00.000Z"
}
```

`404` `The product not found`.

### My products (seller)

`GET /products/me` accepts the same query parameters as `GET /products`.

```json
{
  "products": [
    {
      "storeId": 7,
      "storeName": "Ahmed Electronics",
      "storeStatus": "OPEN",
      "id": 12,
      "name": "Wireless Mouse",
      "price": 350,
      "quantity": 40,
      "description": "2.4GHz wireless mouse",
      "isHidden": false,
      "createdAt": "2026-11-01T09:00:00.000Z",
      "updatedAt": "2026-11-20T10:15:00.000Z"
    }
  ],
  "pagination": { "totalItems": 1, "totalPages": 1, "page": 1, "limit": 10, "hasNextPage": false, "hasPreviousPage": false }
}
```

### Create product (seller)

`POST /products`

```json
{
  "name": "Wireless Mouse",
  "price": 350,
  "quantity": 40,
  "description": "2.4GHz wireless mouse"
}
```

| Field | Rules |
| --- | --- |
| `name` | 2 to 100 characters, unique per store |
| `price` | number > 0 |
| `quantity` | number > 0 |
| `description` | optional, up to 500 characters (defaults to empty) |

Response:

```json
{
  "message": "Product created successfully",
  "store": { "id": 7, "name": "Ahmed Electronics", "status": "OPEN" },
  "product": {
    "id": 12,
    "name": "Wireless Mouse",
    "price": 350,
    "quantity": 40,
    "description": "2.4GHz wireless mouse"
  }
}
```

Errors: `409` `Your store is not open`, `409` `A product with this name already exists in your store`.

### Update product (seller)

`PATCH /products/:productId`. Send any of `name`, `price`, `quantity`, `description`. At least one is required.

```json
{ "price": 320, "quantity": 35 }
```

Response: `{ "message": "Product updated successfully", "product": { ... } }`.

Errors: `404` product or seller profile not found, `409` `You are not allowed to update this product` (not your store), `409` `Your store is not open`, `409` `You already have a product with this name`.

### Hide or show a product (seller)

`PATCH /products/:productId/visibility`

```json
{ "isHidden": true }
```

Response: `{ "message": "Product visibility updated successfully", "product": { ... } }`. Hidden products are removed from public listings and cannot be checked out.

### Delete product (seller)

`DELETE /products/:productId` -> `{ "message": "Product deleted successfully", "product": { ... } }`. This is a soft delete.

---

## Stores

### Store products

`GET /stores/:storeId/products` accepts the same query parameters as `GET /products`.

---

## Cart

All cart endpoints require authentication. One cart per user.

### Get cart

`GET /carts` -> `200`

```json
{
  "cartId": 3,
  "items": [
    {
      "itemId": 15,
      "productId": 12,
      "productName": "Wireless Mouse",
      "productPrice": 350,
      "quantity": 2,
      "subTotal": 700
    }
  ],
  "total": 700
}
```

If the user has no cart yet: `{ "cartId": null, "items": [], "total": 0 }`.

### Add item

`POST /carts/items`

```json
{ "productId": 12, "quantity": 2 }
```

Response `201`:

```json
{
  "message": "Cart item added successfully",
  "cartItem": { "id": 15, "productId": 12, "quantity": 2 }
}
```

If the product is already in the cart, the quantity is added to the existing line and the message is `Cart item quantity updated successfully`.

Errors: `400` `The required quantity is not available` (requested or merged quantity is above the product stock).

### Update item quantity

`PATCH /carts/items/:productId`

```json
{ "quantity": 3 }
```

Replaces the quantity (it does not add). Response `200`: `{ "message": "Cart item updated successfully", "cartItem": { ... } }`.

Errors: `404` `The cart not found` or `The cart item not found`, `400` `The required quantity is not available`.

### Remove item

`DELETE /carts/items/:productId` -> `{ "message": "Cart item deleted successfully" }`

### Clear cart

`DELETE /carts` -> `{ "message": "Cart deleted successfully" }`

---

## Checkout

`POST /checkout`

```json
{
  "addressId": 4,
  "method": "CARD"
}
```

| Field | Rules |
| --- | --- |
| `addressId` | positive integer, must belong to the current user |
| `method` | `COD` or `CARD` |

Response `201`:

```json
{
  "message": "Order created successfully",
  "order": {
    "orderID": 21,
    "userId": 1,
    "addressId": 4,
    "totalPrice": 700,
    "createdAt": "2026-11-28T10:00:00.000Z"
  },
  "orderItems": [
    { "id": 40, "productId": 12, "quantity": 2, "itemPrice": 350 }
  ],
  "payment": {
    "id": 18,
    "orderId": 21,
    "amount": 700,
    "currency": "EGP",
    "method": "CARD",
    "status": "PENDING",
    "createdAt": "2026-11-28T10:00:00.000Z"
  }
}
```

Errors:

| Code | Message |
| --- | --- |
| `404` | `The cart not found` |
| `404` | `The address not found` |
| `404` | `No products in cart` |
| `404` | `The product <name> is removed from store` |
| `400` | `The product <name> has no enough available quantity` |
| `409` | `One or more stores are not available` |
| `409` | `One or more stores are out of service` |

Stock is **reserved**, not decremented, at this point. See the [flow](#checkout-reservations-and-payment-flow).

---

## Orders

### List my orders

`GET /orders`

| Query | Type | Default | Description |
| --- | --- | --- | --- |
| `page` | integer >= 1 | `1` | Page number |
| `limit` | integer 1 to 100 | `10` | Items per page |
| `ordersSorting` | `totalPrice`, `createdAt` | `createdAt` | Order sort field |
| `sortOrder` | `asc`, `desc` | `asc` | Direction |
| `minTotalPrice` / `maxTotalPrice` | number > 0 | none | Order total range |

```json
{
  "message": "Orders found successfully",
  "orders": [
    {
      "orderId": 21,
      "userId": 1,
      "addressId": 4,
      "status": "ACTIVE",
      "totalPrice": 700,
      "createdAt": "2026-11-28T10:00:00.000Z"
    }
  ],
  "pagination": { "totalItems": 1, "totalPages": 1, "page": 1, "limit": 10, "hasNextPage": false, "hasPreviousPage": false }
}
```

When there are none: `{ "message": "No orders found", "orders": [], "pagination": { ... } }`.

### Get order

`GET /orders/:orderId`

The items are paginated and sortable.

| Query | Type | Default | Description |
| --- | --- | --- | --- |
| `page`, `limit` | integers | `1`, `10` | Item pagination |
| `orderItemsSorting` | `quantity`, `itemPrice`, `updatedAt`, `status` | `updatedAt` | Item sort field |
| `sortOrder` | `asc`, `desc` | `asc` | Direction |
| `minItemPrice` / `maxItemPrice` | number > 0 | none | Item price range |

```json
{
  "message": "Order found successfully",
  "order": {
    "orderId": 21,
    "userId": 1,
    "addressId": 4,
    "totalPrice": 700,
    "status": "ACTIVE",
    "createdAt": "2026-11-28T10:00:00.000Z",
    "items": [
      {
        "orderItems": {
          "itemId": 40,
          "productId": 12,
          "quantity": 2,
          "status": "PENDING",
          "itemPrice": 350
        }
      }
    ]
  },
  "pagination": { "totalItems": 1, "totalPages": 1, "page": 1, "limit": 10, "hasNextPage": false, "hasPreviousPage": false }
}
```

`404` `Order not found` (also returned for another user's order).

### Update order item status (seller)

`PATCH /orders/order-items/:orderItemId/status`

```json
{ "status": "CONFIRMED" }
```

Allowed values: `PENDING`, `CONFIRMED`, `PROCESSING`, `SHIPPED`, `DELIVERED`, `CANCELLED`, subject to the [transition table](#order-item-status). The item must belong to the seller's store.

```json
{
  "message": "Order item status updated successfully",
  "orderItem": { "id": 40, "productId": 12, "status": "CONFIRMED" }
}
```

`404` `Order item not found or status transition is not allowed`.

### Cancel order

`PATCH /orders/:orderId/cancel`

In one transaction: the order and all its items become `CANCELLED`, a `PENDING` or `PROCESSING` payment becomes `CANCELLED`, and the inventory reservations are released.

```json
{ "message": "Order cancelled successfully" }
```

| Code | Message |
| --- | --- |
| `404` | `Order not found` |
| `400` | `Order is already cancelled` |
| `409` | `Order has delivered items and cannot be cancelled directly` |
| `409` | `A paid order cannot be cancelled directly; issue a refund instead` |

---

## Payments

### Start a card payment

`POST /payments/:paymentId/card-intention`

Creates a Paymob payment intention for a `CARD` payment in `PENDING` status and moves it to `PROCESSING`. Use the returned `clientSecret` with the Paymob checkout on the frontend.

```json
{
  "paymentId": 18,
  "clientSecret": "<paymob_client_secret>"
}
```

| Code | Message |
| --- | --- |
| `404` | `Payment not found` |
| `400` | `This payment is not a card payment` |
| `400` | `Payment cannot be initialized from <STATUS> status` |
| `400` | `Payment amount does not match order total` |
| `400` | `Payment amount does not match order items total` |
| `409` | `Payment reservation has expired. Please create a new order.` |
| `500` | Paymob intention failure (the payment is reset to `PENDING`) |

### Get payment status

`GET /payments/:paymentId`

```json
{ "id": 18, "status": "PROCESSING" }
```

If the payment is `PROCESSING` and its reservation has expired, it is moved to `EXPIRED` and the reservation is closed before responding.

### Confirm COD payment (admin)

`PATCH /payments/:paymentId/confirm-cod`

Marks a `COD` payment `PAID` after **all** order items are `DELIVERED`, consumes the reservations and decrements stock.

```json
{
  "message": "COD payment confirmed successfully",
  "payment": {
    "id": 18,
    "orderId": 21,
    "amount": 700,
    "currency": "EGP",
    "method": "COD",
    "status": "PAID",
    "createdAt": "2026-11-28T10:00:00.000Z",
    "updatedAt": "2026-11-30T12:00:00.000Z"
  }
}
```

| Code | Message |
| --- | --- |
| `404` | `Payment not found` |
| `400` | `Only COD payments can be confirmed manually. Card payments are confirmed by Paymob only.` |
| `400` | `Payment cannot be confirmed from <STATUS> status` |
| `409` | `All order items must be delivered before confirming COD payment` |

---

# Checkout, Reservations and Payment Flow

```text
Cart ──POST /checkout──> Order + OrderItems + Payment(PENDING) + Reservations
                                   │
              ┌────────────────────┴────────────────────┐
            CARD                                       COD
              │                                         │
POST /payments/:id/card-intention                 sellers move items
  Payment -> PROCESSING                           to DELIVERED
              │                                         │
  customer pays on Paymob                    PATCH /payments/:id/confirm-cod
              │                                   (admin)
  POST /payments/paymob/webhook                         │
              │                                         │
       Payment -> PAID  <───────────────────────────────┘
       reservations consumed, stock decremented
```

1. **Checkout** locks the cart and the products, checks available stock (`stock - active reservations`), snapshots prices into the order items, creates inventory reservations, empties the cart, and creates the payment. Everything commits together or rolls back together.
2. **Reservations** hold stock for the order without changing `products.quantity`. Two customers can never reserve the same last unit.
3. **Card**: the customer starts payment, Paymob calls the webhook, and on success the reservation is consumed and the stock is decremented.
4. **COD**: an admin confirms payment after delivery, which consumes the reservation and decrements stock.
5. **Expiry**: if the reservation time runs out before payment, the payment becomes `EXPIRED`, the reservation is closed, and the customer must create a new order.
6. **Failed card attempt**: the payment returns to `PENDING` so the customer can try again while the reservation is still valid.
7. **Cancel**: releases reservations and cancels an unpaid payment.

---

# Paymob Webhook

`POST /payments/paymob/webhook?hmac=<signature>`

Called by Paymob. It is not authenticated with a JWT. The request is trusted only if the HMAC is valid.

Processing steps:

1. Require the `hmac` query parameter (`400 Missing HMAC` otherwise).
2. Validate the payload with Zod (`400 Invalid Paymob webhook payload`).
3. Verify the signature: concatenate the documented transaction fields, compute **HMAC-SHA512** with `PAYMOB_HMAC`, and compare with `crypto.timingSafeEqual` (`401 Invalid Paymob HMAC`).
4. Find the payment by the Paymob intention ID (`404` if unknown).
5. Check that `amount_cents` and `currency` match the stored payment (`400` on mismatch).
6. Apply the result inside a transaction:

| Situation | Result |
| --- | --- |
| Payment already `PAID` by the same transaction | No change (duplicate delivery) |
| Payment already `PAID`, `CANCELLED` or `EXPIRED` with another transaction | No change. A successful Paymob transaction for a closed payment is logged for manual reconciliation |
| Transaction still pending | No change |
| Transaction successful (success, not pending, no error, not voided, not refunded) | Payment -> `PAID`, reservations consumed, stock decremented |
| Transaction failed (not pending, not successful) | Payment -> `PENDING` so the customer can retry |

Success response: `200` with an empty body. Re-sending the same webhook is safe.

---

# Concurrency and Data Integrity

- **Row locks**: checkout locks the cart and products with `SELECT ... FOR UPDATE`. Cart mutations take the same cart lock, so a cart cannot change while it is being checked out.
- **Reservations instead of early decrement**: stock is only decremented when payment is confirmed.
- **Idempotent webhook**: replays do not double-apply stock or payment changes.
- **Atomic payment confirmation**: payment status, reservation consumption and stock decrement happen in one transaction.
- **Amount checks**: payment amount is compared with the order total and with the sum of the item lines (in cents) before a Paymob intention is created, and the webhook amount is compared again.
- **Price snapshots**: order items keep the price at checkout time.
- **Soft delete**: users and products are soft deleted so order history stays valid.

---

# Postman

A Postman collection is provided in `postman/` (`E-Commerce.postman_collection.json`).

1. Open Postman and choose **Import**.
2. Select `postman/E-Commerce.postman_collection.json`.
3. Create an environment with `baseUrl` (for example `http://localhost:3000`) and `accessToken`.
4. Run **Auth / Login** and copy `tokens.accessToken` into `accessToken`.

Suggested end-to-end test order:

1. Register and log in as a customer.
2. `POST /sellers` to apply, then log in as an admin and approve the application.
3. Log in as the seller and `POST /products`.
4. As the customer: `POST /carts/items`, then `POST /checkout`.
5. For `CARD`: `POST /payments/:paymentId/card-intention`, pay on Paymob, then poll `GET /payments/:paymentId`.
6. For `COD`: the seller moves the item through `CONFIRMED`, `PROCESSING`, `SHIPPED`, `DELIVERED`, then the admin calls `confirm-cod`.

---

# Security Notes

- Passwords are hashed with bcrypt and are never returned.
- JWT access tokens expire after 30 minutes. The server will not start without `JWT_SECRET`.
- Role checks run before controllers. Sellers can only modify their own store's products and order items. Customers can only read and cancel their own orders and payments.
- All SQL is parameterized. Sort fields come from a whitelist.
- Login returns the same error for an unknown email and a wrong password.
- Webhook requests are verified with HMAC-SHA512 and a constant-time comparison.
- Keep `.env`, `PAYMOB_SECRET_KEY` and `PAYMOB_HMAC` out of version control.

---

# Roadmap

- [x] Authentication and RBAC
- [x] Seller onboarding and admin review
- [x] Product management with filtering, sorting and pagination
- [x] Cart
- [x] Checkout with inventory reservations
- [x] Orders and order item status workflow
- [x] Card payments with Paymob and verified webhook
- [x] Cash on Delivery with admin confirmation
- [ ] Automated tests (HMAC verification, stock reservation, checkout concurrency)
- [ ] Swagger / OpenAPI documentation
- [ ] Docker and docker-compose
- [ ] Refunds
- [ ] Refresh tokens
- [ ] Rate limiting
