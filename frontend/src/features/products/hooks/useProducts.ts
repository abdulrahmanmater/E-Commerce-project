import { useQuery, keepPreviousData } from "@tanstack/react-query";
import { apiRequest } from "../../../lib/api";
import type { ProductListResponse } from "../types";

export function useProducts(page: number) {
  return useQuery({
    queryKey: ["products", page],
    queryFn: () =>
      apiRequest<ProductListResponse>(`/products?page=${page}&limit=5`),
    placeholderData: keepPreviousData,
  });
}
