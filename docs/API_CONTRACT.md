# API Contract

Verified against the backend source on 2026-12-27. The source code is authoritative if this document and the implementation disagree.

## Scope

- Base URL: `http://localhost:3000` (the server uses `process.env.PORT || 3000`).
- All routes are root-level; there is **no `/api` prefix**.
- Request and response bodies are JSON unless noted.
- Authentication uses `Authorization: Bearer <accessToken>`.
- Endpoint definitions: `src/app.ts`, `src/routes/*.routes.ts`.
- Request validation: `src/schemas/**`.
- Response mapping: `src/services/**`.

## Common Conventions

### Pagination

Paginated endpoints return:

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

`page` defaults to `1`, `limit` defaults to `10` and is capped at `100`.

### Error Format

Application errors normally return:

```json
{
  "status": "fail",
  "message": "Validation failed",
  "errors": [
    { "field": "email", "message": "Invalid email" }
  ]
}
```

- `status` is `"fail"` for 4xx application errors and `"error"` for 5xx errors.
- `errors` is present for `BadRequestError`; it is usually an empty array unless validation produced field errors.
- Database errors return `{ "status": "error", "message": "..." }` with a mapped message.
- Unknown routes are not handled by the JSON error middleware and return Express's default HTML 404.
- `POST /payments/paymob/webhook` with a missing HMAC returns `{ "message": "Missing HMAC" }` without a `status` field.

Common status codes:

| Code | Meaning |
| --- | --- |
| `200` | Success |
| `201` | Created |
| `400` | Validation failure, bad business input, or invalid state transition |
| `401` | Missing/invalid/expired token, wrong credentials, or invalid webhook HMAC |
| `403` | Authenticated user lacks the required role |
| `404` | Resource not found, not owned, or not visible |
| `409` | Duplicate, ownership conflict, wrong store/payment state, or already reviewed |
| `500` | Unexpected or upstream failure |

### Response Envelopes

Envelopes are not uniform:

- Auth, user, seller, admin mutation, cart mutation, checkout, order, and payment confirmation endpoints wrap data in an object with `message`.
- `GET /products/:productId` returns a bare product object.
- `GET /carts` returns a bare cart object.
- `GET /payments/:paymentId` returns `{ id, status }`.
- `GET /admin/seller-applications` returns a bare array.
- `GET /admin/seller-applications/:id` returns a bare object.

Clients should define a response type per endpoint rather than assuming one global envelope.

## Endpoint Summary

| # | Method | Path | Access |
| --- | --- | --- | --- |
| 1 | `GET` | `/` | Bearer; `ADMIN` or `SELLER` |
| 2 | `POST` | `/auth/register` | Public |
| 3 | `POST` | `/auth/login` | Public |
| 4 | `GET` | `/users/me` | Bearer; any role |
| 5 | `PATCH` | `/users/me` | Bearer; any role |
| 6 | `PATCH` | `/users/me/password` | Bearer; any role |
| 7 | `DELETE` | `/users/me` | Bearer; any role |
| 8 | `GET` | `/products` | Public |
| 9 | `GET` | `/products/:productId` | Public |
| 10 | `GET` | `/products/me` | Bearer; `SELLER` |
| 11 | `POST` | `/products` | Bearer; `SELLER` |
| 12 | `PATCH` | `/products/:productId` | Bearer; `SELLER` |
| 13 | `DELETE` | `/products/:productId` | Bearer; `SELLER` |
| 14 | `PATCH` | `/products/:productId/visibility` | Bearer; `SELLER` |
| 15 | `GET` | `/stores/:storeId/products` | Public |
| 16 | `GET` | `/carts` | Bearer; any role |
| 17 | `POST` | `/carts/items` | Bearer; any role |
| 18 | `PATCH` | `/carts/items/:productId` | Bearer; any role |
| 19 | `DELETE` | `/carts/items/:productId` | Bearer; any role |
| 20 | `DELETE` | `/carts` | Bearer; any role |
| 21 | `POST` | `/checkout` | Bearer; any role |
| 22 | `GET` | `/orders` | Bearer; any role; own orders |
| 23 | `GET` | `/orders/:orderId` | Bearer; any role; own order |
| 24 | `PATCH` | `/orders/order-items/:orderItemId/status` | Bearer; `SELLER` |
| 25 | `PATCH` | `/orders/:orderId/cancel` | Bearer; any role; own order |
| 26 | `POST` | `/payments/:paymentId/card-intention` | Bearer; payment owner |
| 27 | `GET` | `/payments/:paymentId` | Bearer; payment owner |
| 28 | `PATCH` | `/payments/:paymentId/confirm-cod` | Bearer; `ADMIN` |
| 29 | `POST` | `/payments/paymob/webhook` | Paymob HMAC (no JWT) |
| 30 | `POST` | `/sellers` | Bearer; `CUSTOMER` or `SELLER` (existing sellers get `409`) |
| 31 | `GET` | `/sellers/me` | Bearer; any role |
| 32 | `GET` | `/admin/seller-applications` | Bearer; `ADMIN` |
| 33 | `GET` | `/admin/seller-applications/:id` | Bearer; `ADMIN` |
| 34 | `PATCH` | `/admin/seller-applications/:id/approve` | Bearer; `ADMIN` |
| 35 | `PATCH` | `/admin/seller-applications/:id/reject` | Bearer; `ADMIN` |

There are 35 endpoints in total; each route entry is listed separately.

## System

### GET /

- **Auth:** Bearer; `ADMIN` or `SELLER`.
- **Response `200`:** `{ "message": "E-Commerce API is running" }`
- **Errors:** `401` missing/invalid token; `403` `CUSTOMER`.
- **Notes:** Not a public health check.

## Authentication

### POST /auth/register

- **Auth:** Public.
- **Body:**

```json
{
  "fullname": "Ahmed Hassan",
  "email": "ahmed@example.com",
  "password": "StrongPass123"
}
```

- **Validation:** `fullname` 3-100 characters (trimmed); valid email (trimmed, lowercased); password 8-128 characters.
- **Success `201`:**

```json
{
  "message": "User created successfully",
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

- **Errors:** `400` validation; `409` `Email already exists`; `500`.
- **Notes:** The request field is `fullname`; the response field is `fullName`. The role is always `CUSTOMER`.

### POST /auth/login

- **Auth:** Public.
- **Body:** `{ "email": "ahmed@example.com", "password": "StrongPass123" }`
- **Success `200`:**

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

- **Errors:** `400` validation; `401` `the Password or email is incorrect` for both unknown email and wrong password.
- **Notes:** The token payload is `{ id, role }`; expiry is 30 minutes.

## Users

All user routes require authentication and operate on `req.user.id`.

### GET /users/me

- **Success `200`:** `{ "message": "User found successfully", "user": { "id": 1, "fullName": "...", "email": "...", "role": "CUSTOMER" } }`
- **Errors:** `401`; `404` user not found or soft-deleted.

### PATCH /users/me

- **Body:** any of `fullname`, `email`; at least one field required.
- **Success `200`:** `{ "message": "Profile updated successfully", "user": { ... } }`
- **Errors:** `400` validation; `401`; `404`; `409` `Email already exists`.

### PATCH /users/me/password

- **Body:** `{ "oldPassword": "...", "newPassword": "...", "confirmationNewPassword": "..." }`
- **Validation:** all three 8-128 characters; `newPassword` must equal `confirmationNewPassword`.
- **Success `200`:** `{ "message": "Password updated successfully" }`
- **Errors:** `400` validation or mismatch; `401` `The Password is incorrect`; `404`; `409` update failed.
- **Notes:** Existing JWTs are not revoked.

### DELETE /users/me

- **Success `200`:** `{ "message": "Account deleted successfully", "user": { ... } }`
- **Errors:** `401`; `404`.
- **Notes:** Soft delete (`deleted_at = NOW()`). Existing JWTs remain valid until expiry.

## Products

### Product Query Parameters

Used by `GET /products`, `GET /products/me`, and `GET /stores/:storeId/products`:

| Parameter | Type | Default | Notes |
| --- | --- | --- | --- |
| `page` | integer >= 1 | `1` | Coerced from query string. |
| `limit` | integer 1-100 | `10` | Coerced from query string. |
| `category` | string | none | Trimmed and lowercased; exact match against `categories.name`. |
| `sorting` | `price`, `name`, `createdAt`, `updatedAt` | `updatedAt` | Whitelisted SQL column. |
| `sortOrder` | `asc`, `desc` | `asc` | Whitelisted SQL direction. |
| `isHidden` | `"true"` or `"false"` | none | Applied only by `GET /products/me`; ignored by public endpoints. |
| `minPrice` | positive number | none | `price >= minPrice`. |
| `maxPrice` | positive number | none | `price <= maxPrice`. |

There is no cross-field check that `minPrice <= maxPrice` and no search parameter.

### GET /products

- **Auth:** Public.
- **Success `200`:**

```json
{
  "products": [
    {
      "store": { "id": 1, "name": "Store name" },
      "product": {
        "id": 10,
        "name": "Product",
        "price": 100,
        "quantity": 5,
        "description": "",
        "updatedAt": "2026-12-27T00:00:00.000Z",
        "createdAt": "2026-12-27T00:00:00.000Z"
      }
    }
  ],
  "pagination": { "totalItems": 1, "totalPages": 1, "page": 1, "limit": 10, "hasNextPage": false, "hasPreviousPage": false }
}
```

- **Visibility:** `p.is_hidden = false`, `p.deleted_at IS NULL`, `s.status = 'OPEN'`, `s.deleted_at IS NULL`.
- **Errors:** `400` invalid query.
- **Notes:** `price` is converted with `Number()`. An empty result returns `{ "products": [], "pagination": {...} }`.

### GET /products/:productId

- **Auth:** Public.
- **Success `200`:**

```json
{
  "storeName": "Store name",
  "id": 10,
  "name": "Product",
  "price": 100,
  "quantity": 5,
  "description": "",
  "updatedAt": "2026-12-27T00:00:00.000Z",
  "createdAt": "2026-12-27T00:00:00.000Z"
}
```

- **Errors:** `404` `The product not found` when missing, hidden, soft-deleted, or the store is not `OPEN`.
- **Notes:** Bare object; no `storeId`, images, or categories. The `:productId` parameter is not Zod-validated; a non-numeric value behaves like a missing product.

### GET /products/me

- **Auth:** Bearer; `SELLER`.
- **Query:** product query parameters; `isHidden` is applied here.
- **Success `200`:**

```json
{
  "products": [
    {
      "storeId": 1,
      "storeName": "Store name",
      "storeStatus": "OPEN",
      "id": 10,
      "name": "Product",
      "price": 100,
      "quantity": 5,
      "description": "",
      "isHidden": false,
      "createdAt": "2026-12-27T00:00:00.000Z",
      "updatedAt": "2026-12-27T00:00:00.000Z"
    }
  ],
  "pagination": { "totalItems": 1, "totalPages": 1, "page": 1, "limit": 10, "hasNextPage": false, "hasPreviousPage": false }
}
```

- **Errors:** `401`; `403` wrong role; `404` `You are not a seller.` if no seller context.
- **Notes:** Includes hidden products; excludes soft-deleted products.

### POST /products

- **Auth:** Bearer; `SELLER`.
- **Body:**

```json
{
  "name": "Product",
  "price": 100,
  "quantity": 5,
  "description": "Optional description"
}
```

- **Validation:** `name` 2-100 characters; `price` positive number; `quantity` positive number; `description` optional, max 500, default `""`.
- **Success `200`:**

```json
{
  "message": "Product created successfully",
  "store": { "id": 1, "name": "Store name", "status": "OPEN" },
  "product": { "id": 10, "name": "Product", "price": 100, "quantity": 5, "description": "Optional description" }
}
```

- **Errors:** `401` `You are not a seller.` when no seller context; `403`; `409` `Your store is not open`; `409` duplicate product name.
- **Notes:** Status is `200`, not `201`. No categories or images are accepted.

### PATCH /products/:productId

- **Auth:** Bearer; `SELLER`.
- **Body:** any of `name`, `price`, `quantity`, `description`; at least one.
- **Success `200`:** `{ "message": "Product updated successfully", "product": { "id": 10, "name": "...", "price": 100, "quantity": 5, "description": "..." } }`
- **Errors:** `400` validation; `401`; `403`; `404` product not found; `409` ownership conflict, store not open, or duplicate name.
- **Notes:** Ownership conflict message is `You are not allowed to update this product` with status `409`.

### DELETE /products/:productId

- **Auth:** Bearer; `SELLER`.
- **Success `200`:** `{ "message": "Product deleted successfully", "product": { "id": 10, "name": "...", "price": 100, "quantity": 5, "description": "..." } }`
- **Errors:** `401`; `403`; `404`; `409` `You are not allowed to delete this product`.
- **Notes:** Soft delete. Does not require the store to be `OPEN`. Existing cart items referencing the product are not removed.

### PATCH /products/:productId/visibility

- **Auth:** Bearer; `SELLER`.
- **Body:** `{ "isHidden": true }` (JSON boolean).
- **Success `200`:** `{ "message": "Product visibility updated successfully", "product": { "id": 10, "name": "...", "price": 100, "quantity": 5, "description": "..." } }`
- **Errors:** `400` validation; `401`; `403`; `404`; `409` ownership conflict or store not open.
- **Notes:** The returned product does not include `isHidden`.

## Stores

### GET /stores/:storeId/products

- **Auth:** Public.
- **Query:** product query parameters.
- **Success `200`:**

```json
{
  "store": { "storeId": 1, "storeName": "Store name", "storeStatus": "OPEN" },
  "products": [
    {
      "id": 10,
      "name": "Product",
      "price": "100.00",
      "quantity": 5,
      "description": "",
      "updatedAt": "2026-12-27T00:00:00.000Z",
      "createdAt": "2026-12-27T00:00:00.000Z"
    }
  ],
  "pagination": { "totalItems": 1, "totalPages": 1, "page": 1, "limit": 10, "hasNextPage": false, "hasPreviousPage": false }
}
```

- **Errors:** `404` `Store not found`; `409` `Store is not open`; `400` invalid query.
- **Notes:** `price` is returned as a numeric string (the service does not call `Number()`). Only visible, non-deleted products are returned. There is no dedicated store metadata endpoint.

## Cart

All cart routes require authentication and act on the current user's cart.

### GET /carts

- **Success `200` with a cart:**

```json
{
  "cartId": 1,
  "items": [
    {
      "itemId": 1,
      "productId": 10,
      "productName": "Product",
      "productPrice": 100,
      "quantity": 2,
      "subTotal": 200
    }
  ],
  "total": 200
}
```

- **Success `200` without a cart:** `{ "cartId": null, "items": [], "total": 0 }`
- **Errors:** `401`.
- **Notes:** The query does not filter hidden/deleted products or closed stores, so stale items may appear.

### POST /carts/items

- **Body:** `{ "productId": 10, "quantity": 2 }` (both positive integers).
- **Success `201`:**

```json
{
  "message": "Cart item added successfully",
  "cartItem": { "id": 1, "productId": 10, "quantity": 2 }
}
```

- **When the product is already in the cart:** quantity is merged; message becomes `Cart item quantity updated successfully`; status is still `201`.
- **Errors:** `400` validation or `The required quantity is not available`; `401`; `404` `The product not found` for hidden/deleted/non-OPEN products.
- **Notes:** Stock check uses raw `products.quantity`, not reservation-aware availability.

### PATCH /carts/items/:productId

- **Body:** `{ "quantity": 3 }` (positive integer).
- **Success `200`:** `{ "message": "Cart item updated successfully", "cartItem": { "id": 1, "productId": 10, "quantity": 3 } }`
- **Errors:** `400` validation or insufficient quantity; `401`; `404` `The cart not found` or `The cart item not found`.
- **Notes:** Replaces quantity; it does not add to the existing quantity.

### DELETE /carts/items/:productId

- **Success `200`:** `{ "message": "Cart item deleted successfully" }`
- **Errors:** `401`; `404` cart or item not found.
- **Notes:** `:productId` is converted with `Number()`; there is no Zod params validation on this route.

### DELETE /carts

- **Success `200`:** `{ "message": "Cart deleted successfully" }`
- **Errors:** `401`; `404` `The cart not found`.
- **Notes:** Deletes the cart row; `cart_items` cascade.

## Checkout

### POST /checkout

- **Auth:** Bearer; any role.
- **Body:** `{ "addressId": 1, "method": "COD" }` where `method` is `COD` or `CARD`.
- **Success `201`:**

```json
{
  "message": "Order created successfully",
  "order": {
    "orderID": 1,
    "userId": 1,
    "addressId": 1,
    "totalPrice": 200,
    "createdAt": "2026-12-27T00:00:00.000Z"
  },
  "orderItems": [
    { "id": 1, "productId": 10, "quantity": 2, "itemPrice": 100 }
  ],
  "payment": {
    "id": 1,
    "orderId": 1,
    "amount": 200,
    "currency": "EGP",
    "method": "COD",
    "status": "PENDING",
    "createdAt": "2026-12-27T00:00:00.000Z"
  }
}
```

- **Errors:** `400` validation or insufficient available stock; `401`; `404` cart/address/no products/product unavailable; `409` store unavailable; `500`.
- **Notes:**
  - `order.orderID` uses a capital `D`; other endpoints use `orderId`.
  - Address ownership is checked, but there is no API to list or create addresses.
  - One order can contain items from multiple stores.
  - Inventory reservations expire 15 minutes after checkout.
  - There is no idempotency key.
  - On success, checked-out cart items are deleted; the cart row remains.

## Orders

### Order Query Parameters

Used by `GET /orders` and `GET /orders/:orderId`:

| Parameter | Type | Default | Notes |
| --- | --- | --- | --- |
| `page` | integer >= 1 | `1` | |
| `limit` | integer 1-100 | `10` | |
| `ordersSorting` | `totalPrice`, `createdAt` | `createdAt` | Used by the list endpoint. |
| `orderItemsSorting` | `quantity`, `itemPrice`, `updatedAt`, `status` | `updatedAt` | Used by the detail endpoint. |
| `sortOrder` | `asc`, `desc` | `asc` | |
| `minTotalPrice` | positive number | none | List endpoint only. |
| `maxTotalPrice` | positive number | none | List endpoint only. |
| `minItemPrice` | positive number | none | Detail endpoint only. |
| `maxItemPrice` | positive number | none | Detail endpoint only. |

The list endpoint ignores item filters and `orderItemsSorting`; the detail endpoint ignores total filters and `ordersSorting`.

### GET /orders

- **Auth:** Bearer; any role; returns only the current user's orders.
- **Success `200`:**

```json
{
  "message": "Orders found successfully",
  "orders": [
    {
      "orderId": 1,
      "userId": 1,
      "addressId": 1,
      "status": "ACTIVE",
      "totalPrice": 200,
      "createdAt": "2026-12-27T00:00:00.000Z"
    }
  ],
  "pagination": { "totalItems": 1, "totalPages": 1, "page": 1, "limit": 10, "hasNextPage": false, "hasPreviousPage": false }
}
```

- **Empty result:** `{ "message": "No orders found", "orders": [], "pagination": {...} }`
- **Errors:** `400` invalid query; `401`.
- **Notes:** No status filter, no search, no payment ID.

### GET /orders/:orderId

- **Auth:** Bearer; any role; order must belong to the current user.
- **Success `200`:**

```json
{
  "message": "Order found successfully",
  "order": {
    "orderId": 1,
    "userId": 1,
    "addressId": 1,
    "totalPrice": 200,
    "status": "ACTIVE",
    "createdAt": "2026-12-27T00:00:00.000Z",
    "items": [
      {
        "orderItems": {
          "itemId": 1,
          "productId": 10,
          "quantity": 2,
          "status": "PENDING",
          "itemPrice": 100
        }
      }
    ]
  },
  "pagination": { "totalItems": 1, "totalPages": 1, "page": 1, "limit": 10, "hasNextPage": false, "hasPreviousPage": false }
}
```

- **Errors:** `400` invalid params/query; `401`; `404` `Order not found`.
- **Notes:** Pagination applies to order items. Each item is nested under an `orderItems` key. Product name, image, store, payment, and address details are not included.

### PATCH /orders/order-items/:orderItemId/status

- **Auth:** Bearer; `SELLER`; the item's product must belong to the seller's store.
- **Body:** `{ "status": "CONFIRMED" }` where status is one of `PENDING`, `CONFIRMED`, `PROCESSING`, `SHIPPED`, `DELIVERED`, `CANCELLED`.
- **Allowed current statuses for the target status:**

| Target status | Allowed current statuses |
| --- | --- |
| `PENDING` | none |
| `CONFIRMED` | `PENDING` |
| `PROCESSING` | `CONFIRMED` |
| `SHIPPED` | `PROCESSING` |
| `DELIVERED` | `SHIPPED` |
| `CANCELLED` | `PENDING`, `CONFIRMED`, `PROCESSING` |

- **Success `200`:** `{ "message": "Order item status updated successfully", "orderItem": { "id": 1, "productId": 10, "status": "CONFIRMED" } }`
- **Errors:** `400` validation; `401`; `403`; `404` `Order item not found or status transition is not allowed`.
- **Notes:** No seller order-list endpoint exists to discover order item IDs.

### PATCH /orders/:orderId/cancel

- **Auth:** Bearer; any role; order must belong to the current user.
- **Body:** none.
- **Success `200`:** `{ "message": "Order cancelled successfully" }`
- **Errors:** `400` `Order is already cancelled`; `401`; `404` `Order not found`; `409` delivered items exist or payment is `PAID`.
- **Notes:** Cancels non-delivered order items, cancels a `PENDING`/`PROCESSING` payment, and releases active reservations.

## Payments

### POST /payments/:paymentId/card-intention

- **Auth:** Bearer; payment must belong to the current user's order.
- **Body:** none.
- **Success `200`:** `{ "paymentId": 1, "clientSecret": "<paymob-client-secret>" }`
- **Errors:** `400` payment is not `CARD`, payment is not `PENDING`, or amount mismatch; `401`; `404` `Payment not found`; `409` reservation expired or state conflict; `500` Paymob request/synchronization failure.
- **Notes:** Moves payment `PENDING -> PROCESSING`, creates a Paymob intention, stores the provider intention ID, and returns only the client secret. If the reservation is expired, payment becomes `EXPIRED`. If Paymob fails, payment is reset to `PENDING` where possible. The backend does not return an iframe URL.

### GET /payments/:paymentId

- **Auth:** Bearer; payment must belong to the current user's order.
- **Success `200`:** `{ "id": 1, "status": "PENDING" }` where status is one of `PENDING`, `PROCESSING`, `PAID`, `FAILED`, `EXPIRED`, `CANCELLED`, `REFUNDED`.
- **Errors:** `401`; `404` `Payment not found`.
- **Notes:** If status is `PROCESSING` and the order reservation has expired, the payment is marked `EXPIRED` and reservations are expired before returning. This is the polling endpoint after a Paymob redirect.

### PATCH /payments/:paymentId/confirm-cod

- **Auth:** Bearer; `ADMIN`.
- **Body:** none.
- **Success `200`:**

```json
{
  "message": "COD payment confirmed successfully",
  "payment": {
    "id": 1,
    "orderId": 1,
    "amount": 200,
    "currency": "EGP",
    "method": "COD",
    "status": "PAID",
    "createdAt": "2026-12-27T00:00:00.000Z",
    "updatedAt": "2026-12-27T00:00:00.000Z"
  }
}
```

- **Errors:** `400` not a COD payment or not `PENDING`; `401`; `403`; `404` `Payment not found`; `409` not all order items are `DELIVERED`; `409` concurrent status change.
- **Notes:** Consumes active reservations and decreases stock. There is no admin payment/order list to discover `paymentId`.

### POST /payments/paymob/webhook

- **Auth:** No JWT; Paymob HMAC in query string: `?hmac=<128-hex-chars>`.
- **Body:** Paymob transaction payload validated by `src/schemas/paymob/paymob-webhook.schema.ts`. Top-level shape: `{ "type": "TRANSACTION", "obj": { ... } }` with fields including `id`, `pending`, `amount_cents`, `success`, `currency`, `error_occured`, `is_voided`, `is_refunded`, `order.id`, `source_data`, and `payment_key_claims.next_payment_intention`.
- **Success `200`:** Empty body (`OK` text from `res.sendStatus(200)`).
- **Errors:** `400` `Missing HMAC`; `400` `Invalid Paymob webhook payload`; `400` missing intention ID or amount/currency mismatch; `401` `Invalid Paymob HMAC`; `404` payment not found.
- **Notes:** Server-to-server only. On a successful transaction, payment becomes `PAID`, active reservations are consumed, and stock is decreased. On a failed transaction, payment is reset to `PENDING`. Duplicate successful webhooks for the same transaction are ignored.

## Seller Onboarding

### POST /sellers

- **Auth:** Bearer; route allows `CUSTOMER` and `SELLER`; an existing seller receives `409`.
- **Body:**

```json
{
  "seller": {
    "nationalId": "12345678901234",
    "nationalIdImage": "https://example.com/id.jpg",
    "bankAccountNumber": "123456789",
    "bankName": "Bank name"
  },
  "store": { "name": "Store name" }
}
```

- **Validation:** `nationalId` exactly 14 characters; `nationalIdImage` any trimmed string (empty string currently allowed); `bankAccountNumber` 5-20 characters; `bankName` 3-50 characters; store `name` 3-50 characters.
- **Success `201`:**

```json
{
  "message": "Your application has been submitted successfully, and will be reviewed shortly.",
  "user": { "id": 1, "fullName": "...", "email": "...", "role": "CUSTOMER" },
  "seller": { "id": 1, "bankName": "Bank name", "status": "PENDING" },
  "store": { "id": 1, "name": "Store name", "sellerId": 1, "status": "PENDING" }
}
```

- **Errors:** `400` validation; `401`; `403`; `404` user not found; `409` already a seller, pending application, or approved application; `409` duplicate national ID or bank account number.
- **Notes:** No file upload endpoint exists. The user's role remains `CUSTOMER` until approval. A rejected applicant can reapply; the old seller profile/store is deleted first.

### GET /sellers/me

- **Auth:** Bearer; any role.
- **Success `200`:**

```json
{
  "message": "Seller application retrieved successfully",
  "application": {
    "userId": 1,
    "fullName": "...",
    "email": "...",
    "role": "CUSTOMER",
    "nationalId": "12345678901234",
    "nationalIdImage": "https://example.com/id.jpg",
    "bankName": "Bank name",
    "storeId": 1,
    "storeName": "Store name",
    "sellerStatus": "PENDING",
    "storeStatus": "PENDING"
  }
}
```

- **Errors:** `401`; `404` `Application not found`.
- **Notes:** Returns the current application regardless of status. Does not include the bank account number.

## Admin Seller Applications

All admin routes require Bearer + `ADMIN`. The `:id` parameter is the **user ID**, not the seller profile ID.

### GET /admin/seller-applications

- **Success `200`:** bare array:

```json
[
  {
    "id": 1,
    "fullName": "...",
    "email": "...",
    "role": "CUSTOMER",
    "nationalId": "12345678901234",
    "nationalIdImage": "https://example.com/id.jpg",
    "bankName": "Bank name",
    "storeName": "Store name",
    "status": "PENDING",
    "storeStatus": "PENDING"
  }
]
```

- **Errors:** `401`; `403`.
- **Notes:** Returns only seller profiles with status `PENDING`. No pagination or status filter.

### GET /admin/seller-applications/:id

- **Success `200`:** same object shape as a list item.
- **Errors:** `401`; `403`; `404` `Application not found`.
- **Notes:** Only returns `PENDING` applications. After approval or rejection the detail endpoint returns `404`.

### PATCH /admin/seller-applications/:id/approve

- **Body:** none.
- **Success `200`:**

```json
{
  "message": "The application has been approved successfully.",
  "user": { "id": 1, "fullName": "...", "email": "...", "role": "SELLER" },
  "seller": { "id": 1, "bankName": "Bank name", "status": "APPROVED" },
  "store": { "id": 1, "name": "Store name", "status": "OPEN" }
}
```

- **Errors:** `401`; `403`; `404` `application not found`; `409` `Application has already been reviewed`.
- **Notes:** Transaction updates seller profile, store, and user role. Existing user JWTs still carry the old role until login.

### PATCH /admin/seller-applications/:id/reject

- **Body:** none.
- **Success `200`:**

```json
{
  "message": "The application has been rejected successfully.",
  "user": { "id": 1, "fullName": "...", "email": "...", "role": "CUSTOMER" },
  "seller": { "id": 1, "bankName": "Bank name", "status": "REJECTED" },
  "store": { "id": 1, "name": "Store name", "status": "REJECTED" }
}
```

- **Errors:** `401`; `403`; `404` `application not found`; `409` `Application has already been reviewed`.
- **Notes:** No rejection reason is accepted or stored.

## Missing from the API

The following are not implemented and must not be called by the frontend:

- Address list/create/update/delete.
- Seller order list/detail.
- Admin order/payment list, user list, dashboard statistics.
- Product image upload/list/delete.
- Category list/create/update/delete.
- Product search.
- Public store metadata or store update.
- Payment refund or cancellation endpoints.
- Token refresh, logout, email verification, password reset.
- Admin creation or role management.
