export interface Product {
  id: number;
  name: string;
  price: number;
  quantity: number;
  description: string;
  createdAt: string;
  updatedAt: string;
}

export interface Store {
  id: number;
  name: string;
}

export interface ProductWithStore {
  product: Product;
  store: Store;
}

export interface Pagination {
  totalItems: number;
  totalPages: number;
  page: number;
  limit: number;
  hasNextPage: boolean;
  hasPreviousPage: boolean;
}

export interface ProductListResponse {
  products: ProductWithStore[];
  pagination: Pagination;
}

export interface ProductDetails {
  id: number;
  name: string;
  price: number;
  quantity: number;
  description: string;
  storeName: string;
  createdAt: string;
  updatedAt: string;
}
