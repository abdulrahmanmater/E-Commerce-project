import { useQuery } from "@tanstack/react-query";

import { apiRequest } from "../../../lib/api";
import type { ProductDetails } from "../types";

export function useProduct(productId: number | null) {
  return useQuery({
    queryKey: ["product", productId],

    queryFn: () => apiRequest<ProductDetails>(`/products/${productId}`),

    enabled: productId !== null,
  });
}
