# Database

Source: `database(v2).txt` (PostgreSQL dump) and SQL usage in `src/repositories/**`. PostgreSQL 18 is stated in the project README. The backend uses `pg` with raw parameterized SQL; there is no ORM.

## Schema at a Glance

| Table | Purpose | Used by API? |
| --- | --- | --- |
| `users` | Accounts and roles. | Yes |
| `addresses` | Customer delivery addresses. | Checkout reads; no address endpoints |
| `seller_profiles` | Seller application and bank details. | Yes |
| `stores` | One store per seller profile. | Yes |
| `products` | Store products, price, stock, visibility, soft delete. | Yes |
| `categories` | Product category names. | Filtering only; no list endpoint |
| `product_categories` | Many-to-many product/category join. | Filtering only |
| `product_images` | Product image URLs. | No; table is unused by code |
| `carts` | One cart per user. | Yes |
| `cart_items` | Products and quantities in a cart. | Yes |
| `orders` | Customer orders. | Yes |
| `order_items` | Order line items with price snapshot and status. | Yes |
| `inventory_reservations` | Time-limited stock reservations per order item. | Yes |
| `payments` | One payment attempt per order; Paymob/COD state. | Yes |

## Enums

| Enum | Values | Used by |
| --- | --- | --- |
| `role_status` | `CUSTOMER`, `SELLER`, `ADMIN` | `users.role` |
| `seller_profile_status` | `PENDING`, `APPROVED`, `REJECTED` | `seller_profiles.status` |
| `store_status` | `PENDING`, `OPEN`, `HIDDEN`, `REJECTED` | `stores.status` |
| `order_status` | `ACTIVE`, `CANCELLED` | `orders.status` |
| `order_item_status` | `PENDING`, `CONFIRMED`, `PROCESSING`, `SHIPPED`, `DELIVERED`, `CANCELLED` | `order_items.status` |
| `inventory_reservation_status` | `ACTIVE`, `EXPIRED`, `RELEASED`, `CONSUMED` | `inventory_reservations.status` |
| `payment_method` | `CARD`, `COD` | `payments.method` |
| `payment_status` | `PENDING`, `PROCESSING`, `PAID`, `FAILED`, `EXPIRED`, `CANCELLED`, `REFUNDED` | `payments.status` |
| `order_payment_status` | `PENDING`, `PAID`, `FAILED`, `REFUNDED` | Defined in dump but not used by any table or source file |

The code constants live in `src/constants/status.ts`, `src/constants/payment-status.ts`, and `src/constants/allowed-status.transactions.ts`.

## Tables

### users

| Column | Type | Constraints / default |
| --- | --- | --- |
| `id` | integer identity | Primary key |
| `full_name` | varchar(100) | Not null |
| `email` | varchar(100) | Not null, unique (`users_email_key`) |
| `password_hash` | varchar(255) | Not null |
| `role` | `role_status` | Not null, default `CUSTOMER` |
| `created_at` | timestamp without time zone | Not null, default `CURRENT_TIMESTAMP` |
| `updated_at` | timestamp without time zone | Not null, default `CURRENT_TIMESTAMP` |

**Drift:** the dump does not include `deleted_at`, but `src/repositories/user.repository.ts`, `src/repositories/seller.repository.ts`, `src/repositories/admin.repository.ts`, and `src/repositories/payment.repository.ts` reference `deleted_at`. See "Schema Drift" below.

### addresses

| Column | Type | Constraints / default |
| --- | --- | --- |
| `id` | integer identity | Primary key |
| `user_id` | integer | Not null, FK -> `users.id` |
| `governorate` | varchar(50) | Not null |
| `district` | varchar(100) | Not null |
| `street` | varchar(100) | Not null |
| `building_number` | varchar(20) | Not null |
| `floor` | varchar(10) | Nullable |
| `apartment` | varchar(20) | Nullable |
| `phone_number` | varchar(20) | Not null |
| `notes` | text | Not null, default `''` |
| `is_default` | boolean | Not null, default `false` |
| `city` | varchar(50) | Not null |

There is no address repository CRUD beyond `getAddressId` and `getAddress` in `src/repositories/address.repository.ts`, and no address route.

### seller_profiles

| Column | Type | Constraints / default |
| --- | --- | --- |
| `id` | integer identity | Primary key |
| `national_id` | varchar(14) | Not null, unique (`national_id`) |
| `national_id_image` | varchar(255) | Not null |
| `bank_account_number` | varchar(30) | Not null, unique (`bank_account_number`) |
| `bank_name` | varchar(50) | Not null |
| `status` | `seller_profile_status` | Not null, default `PENDING` |
| `created_at` | timestamp without time zone | Not null, default `CURRENT_TIMESTAMP` |
| `updated_at` | timestamp without time zone | Not null, default `CURRENT_TIMESTAMP` |
| `user_id` | integer | Not null, unique, FK -> `users.id` with `ON UPDATE CASCADE ON DELETE CASCADE` |

### stores

| Column | Type | Constraints / default |
| --- | --- | --- |
| `id` | integer identity | Primary key |
| `seller_profile_id` | integer | Not null, unique, FK -> `seller_profiles.id` with `ON UPDATE CASCADE ON DELETE CASCADE` |
| `name` | varchar(100) | Not null |
| `status` | `store_status` | Not null |
| `created_at` | timestamp without time zone | Not null, default `CURRENT_TIMESTAMP` |
| `updated_at` | timestamp without time zone | Not null, default `CURRENT_TIMESTAMP` |
| `deleted_at` | timestamp without time zone | Nullable |

A seller profile has exactly one store. There is no store update or public store metadata endpoint.

### products

| Column | Type | Constraints / default |
| --- | --- | --- |
| `id` | integer identity | Primary key |
| `store_id` | integer | Not null, FK -> `stores.id` |
| `name` | varchar(100) | Not null |
| `price` | numeric(10,2) | Not null, check `price > 0` |
| `quantity` | integer | Not null, check `quantity >= 0` |
| `description` | text | Not null, default `''` |
| `is_hidden` | boolean | Not null, default `false` |
| `created_at` | timestamp without time zone | Not null, default `CURRENT_TIMESTAMP` |
| `updated_at` | timestamp without time zone | Not null, default `CURRENT_TIMESTAMP` |
| `deleted_at` | timestamp without time zone | Nullable |

Indexes:

- `idx_products_store_id` on `(store_id)`.
- `unique_product_name_per_store` unique partial index on `(store_id, name) WHERE deleted_at IS NULL`.

The API create schema requires `quantity > 0`, although the database permits `0`.

### categories and product_categories

`categories`: `id` identity primary key, `name` varchar(100) not null unique (`categories_name_key`).

`product_categories`: `product_id` integer, `category_id` integer, composite primary key `(product_id, category_id)`, FKs to `products.id` and `categories.id`.

There is no category router. Category names are only used by the `category` filter in product queries; category names must already exist and match exactly after lowercasing.

### product_images

`product_images`: `id` identity primary key, `product_id` integer not null FK -> `products.id`, `image_url` varchar(255) not null.

No source file reads or writes this table. No upload or static serving exists.

### carts and cart_items

`carts`: `id` identity primary key, `user_id` integer not null unique (`carts_user_id_key`), FK -> `users.id`.

`cart_items`:

| Column | Type | Constraints / default |
| --- | --- | --- |
| `id` | integer identity | Primary key |
| `cart_id` | integer | Not null, FK -> `carts.id` `ON DELETE CASCADE` |
| `product_id` | integer | Not null, FK -> `products.id` |
| `quantity` | integer | Not null, check `quantity > 0` |
| `created_at` | timestamp without time zone | Default `now()` |
| `updated_at` | timestamp without time zone | Default `now()` |

Unique constraint `cart_items_cart_id_product_id_key` on `(cart_id, product_id)`.

Cart items do not store a price snapshot; totals use the current `products.price`. Deleting a product is a soft delete and does not remove cart items.

### orders and order_items

`orders`:

| Column | Type | Constraints / default |
| --- | --- | --- |
| `id` | integer identity | Primary key |
| `user_id` | integer | Not null, FK -> `users.id` |
| `address_id` | integer | Not null, FK -> `addresses.id` |
| `total_price` | numeric(10,2) | Not null |
| `created_at` | timestamp without time zone | Not null, default `CURRENT_TIMESTAMP` |
| `status` | `order_status` | Not null, default `ACTIVE` |

`order_items`:

| Column | Type | Constraints / default |
| --- | --- | --- |
| `id` | integer identity | Primary key |
| `order_id` | integer | Not null, FK -> `orders.id` |
| `product_id` | integer | Not null, FK -> `products.id` |
| `quantity` | integer | Not null, check `quantity > 0` |
| `item_price` | numeric(10,2) | Not null, check `item_price > 0` |
| `created_at` | timestamp without time zone | Default `now()` |
| `updated_at` | timestamp without time zone | Default `now()` |
| `status` | `order_item_status` | Not null, default `PENDING` |

There is no product-name or image snapshot in `order_items`; order detail only exposes `productId`.

### inventory_reservations

| Column | Type | Constraints / default |
| --- | --- | --- |
| `id` | integer identity | Primary key |
| `order_item_id` | integer | Not null, FK -> `order_items.id` `ON DELETE RESTRICT` |
| `quantity` | integer | Not null, check `quantity > 0` |
| `status` | `inventory_reservation_status` | Not null, default `ACTIVE` |
| `created_at` | timestamp without time zone | Not null, default `CURRENT_TIMESTAMP` |
| `updated_at` | timestamp without time zone | Not null, default `CURRENT_TIMESTAMP` |
| `expired_at` | timestamp without time zone | Not null, check `expired_at > created_at` |

Indexes:

- `inventory_reservations_active_order_item_idx` on `(order_item_id) WHERE status = 'ACTIVE'`.
- `inventory_reservations_expiration_idx` on `(expired_at) WHERE status = 'ACTIVE'`.
- `inventory_reservations_one_active_per_order_item` unique partial index on `(order_item_id) WHERE status = 'ACTIVE'`.
- Duplicate legacy index `idx_inventory_reservations_active_order_item` also exists in the dump.

Reservations are created at checkout with `expired_at = NOW() + INTERVAL '15 minutes'` (`src/repositories/checkout.repository.ts`).

### payments

| Column | Type | Constraints / default |
| --- | --- | --- |
| `id` | integer identity | Primary key |
| `order_id` | integer | Not null, FK -> `orders.id` `ON DELETE RESTRICT` |
| `amount` | numeric(10,2) | Not null, check `amount > 0` |
| `currency` | varchar(3) | Not null, default `'EGP'`, check uppercase |
| `method` | `payment_method` | Not null |
| `status` | `payment_status` | Not null, default `PENDING` |
| `provider_transaction_id` | varchar(255) | Nullable |
| `paid_at` | timestamp without time zone | Nullable |
| `created_at` | timestamp without time zone | Default `now()` |
| `updated_at` | timestamp without time zone | Default `now()` |
| `provider` | varchar(50) | Nullable; set to `PAYMOB` for card intentions |
| `provider_intention_id` | varchar(255) | Nullable |

Indexes:

- `payments_one_valid_per_order` unique partial index on `(order_id) WHERE status IN ('PENDING', 'PROCESSING', 'PAID')`.
- `payments_provider_intention_id_unique` unique partial index on `(provider_intention_id) WHERE provider_intention_id IS NOT NULL`.
- `payments_provider_transaction_id_unique` unique partial index on `(provider_transaction_id) WHERE provider_transaction_id IS NOT NULL`.

## Relationships

```text
users 1---1 seller_profiles 1---1 stores 1---* products
users 1---1 carts 1---* cart_items *---1 products
users 1---* addresses 1---* orders 1---* order_items *---1 products
orders 1---* payments
order_items 1---* inventory_reservations
products *---* categories (product_categories)
products 1---* product_images (unused)
```

## Transactions and Locking

| Flow | Transaction behavior | Source |
| --- | --- | --- |
| Seller application | Lock user row, delete rejected profile, insert profile and store, commit. | `src/services/seller.service.ts` |
| Admin review | Lock application rows, update seller/store/user, commit. | `src/services/admin.service.ts` |
| Cart add/update/remove/clear | Lock cart row; mutations commit or roll back. | `src/services/cart.service.ts` |
| Checkout | Lock cart and products; validate address, stock, stores; create order/items/reservations/payment; delete cart items; commit. | `src/services/checkout.service.ts` |
| Card intention | Lock payment/order/address/item rows, mark `PROCESSING`, commit; call Paymob outside the transaction; persist provider data. | `src/services/payment.service.ts` |
| COD confirmation | Lock payment; require all items delivered; mark `PAID`; consume reservations; decrease stock; commit. | `src/services/payment.service.ts` |
| Paymob webhook | Lock payment; validate amount/currency; mark `PAID` or reset `PENDING`; consume reservations/decrease stock; commit. | `src/services/paymob-webhook.service.ts` |
| Order cancellation | Lock order and payment; cancel order/items; cancel payment if pending/processing; release reservations; commit. | `src/services/order.service.ts` |

## Soft Delete

- `products.deleted_at`: set by `DELETE /products/:productId`; public and seller product queries filter it.
- `stores.deleted_at`: exists in schema and is checked by public queries/checkout; no API sets it.
- `users.deleted_at`: referenced by source queries after the "add soft delete for users" change, but absent from `database(v2).txt`.
- Seller profiles are hard-deleted when a rejected applicant reapplies; stores cascade from the seller profile.

## Schema Drift and Migration State

1. `database(v2).txt` defines `users` without `deleted_at`, while `src/repositories/user.repository.ts:36`, `src/repositories/user.repository.ts:51`, `src/repositories/user.repository.ts:62`, `src/repositories/user.repository.ts:93`, `src/repositories/user.repository.ts:141`, `src/repositories/seller.repository.ts:38`, `src/repositories/seller.repository.ts:130`, `src/repositories/admin.repository.ts:24`, `src/repositories/admin.repository.ts:37`, `src/repositories/admin.repository.ts:51`, `src/repositories/admin.repository.ts:103`, and `src/repositories/payment.repository.ts:192` use `deleted_at`.
2. `database/migrations/001_add_soft_delete_and_token_version.sql` contains only a comment. No migration adds `deleted_at` to `users` or a `token_version` column.
3. A fresh database created only from `database(v2).txt` will fail on user queries that reference `users.deleted_at`.
4. `order_payment_status` is defined in the dump but unused.
5. `product_images` and `categories` exist in the dump, but there are no product-image or category endpoints.
6. There is no migration runner or migration history table.

Verify the live database schema before frontend integration or any change to user queries.

## Serialization Notes

- PostgreSQL `numeric` values are returned by `pg` as strings. Services convert most money values with `Number()`, but `GET /stores/:storeId/products` returns `price` as a string.
- `timestamp without time zone` values are parsed into JavaScript `Date` objects and serialized as ISO strings.
- Enum values are serialized as their string names.
- Identity columns are integers.
