import type { ProductWithStore } from "../types";
import { Link } from "react-router-dom";
interface ProductCardProps {
  item: ProductWithStore;
}

function ProductCard({ item }: ProductCardProps) {
  const { product, store } = item;

  const isInStock = product.quantity > 0;

  return (
    <Link
      to={`/products/${product.id}`}
      className="block rounded-xl focus-visible:outline-2 focus-visible:outline-blue-600"
    >
      <article className="flex h-full flex-col rounded-xl border border-slate-200 bg-white p-5 shadow-sm transition-shadow hover:shadow-lg">
        <article className="flex flex-col rounded-xl border border-slate-200 bg-white p-5 shadow-sm transition-shadow hover:shadow-lg">
          <div className="mb-4 flex items-start justify-between gap-3">
            <h2 className="text-xl font-bold text-slate-900">{product.name}</h2>

            <span
              className={`shrink-0 rounded-full px-3 py-1 text-xs font-semibold ${
                isInStock
                  ? "bg-green-100 text-green-700"
                  : "bg-red-100 text-red-700"
              }`}
            >
              {isInStock ? "In Stock" : "Out of Stock"}
            </span>
          </div>

          <p className="mb-5 text-sm leading-relaxed text-slate-600">
            {product.description}
          </p>

          <div className="mt-auto space-y-3 border-t border-slate-100 pt-4">
            <div className="flex items-center justify-between">
              <span className="text-sm text-slate-500">Price</span>
              <span className="text-lg font-bold text-blue-700">
                {product.price}
              </span>
            </div>

            <div className="flex items-center justify-between">
              <span className="text-sm text-slate-500">Quantity</span>
              <span className="text-sm font-medium text-slate-800">
                {product.quantity}
              </span>
            </div>

            <div className="flex items-center justify-between">
              <span className="text-sm text-slate-500">Store</span>
              <span className="text-sm font-medium text-slate-800">
                {store.name}
              </span>
            </div>
          </div>
        </article>
      </article>
    </Link>
  );
}

export default ProductCard;
