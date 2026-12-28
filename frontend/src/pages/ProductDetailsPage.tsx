import { Link, useParams } from "react-router-dom";

import { ApiError } from "../lib/api";
import { useProduct } from "../features/products/hooks/useProduct";

function ProductDetailsPage() {
  const { productId } = useParams();

  const parsedId = Number(productId);

  const isValidId =
    productId !== undefined && Number.isInteger(parsedId) && parsedId > 0;

  const { data, isPending, isError, error } = useProduct(
    isValidId ? parsedId : null,
  );

  if (!isValidId) {
    return (
      <main className="flex min-h-screen flex-col items-center justify-center gap-4 bg-slate-100">
        <h1 className="text-3xl font-bold text-slate-900">Product Not Found</h1>

        <Link to="/" className="text-blue-600 hover:underline">
          Back to Products
        </Link>
      </main>
    );
  }

  if (isPending) {
    return (
      <main className="min-h-screen bg-slate-100 p-8">
        <p className="text-lg text-slate-600">Loading product details...</p>
      </main>
    );
  }

  if (isError) {
    const isNotFound = error instanceof ApiError && error.status === 404;

    return (
      <main className="flex min-h-screen flex-col items-center justify-center gap-4 bg-slate-100">
        <h1 className="text-3xl font-bold text-slate-900">
          {isNotFound ? "Product Not Found" : "Something Went Wrong"}
        </h1>

        <p className="text-slate-600">{error.message}</p>

        <Link to="/" className="text-blue-600 hover:underline">
          Back to Products
        </Link>
      </main>
    );
  }

  const isInStock = data.quantity > 0;

  return (
    <main className="min-h-screen bg-slate-100 p-8">
      <div className="mx-auto max-w-3xl">
        <Link
          to="/"
          className="mb-6 inline-block text-blue-600 hover:underline"
        >
          &larr; Back to Products
        </Link>

        <article className="rounded-xl border border-slate-200 bg-white p-8 shadow-sm">
          <div className="mb-6 flex flex-wrap items-start justify-between gap-4">
            <h1 className="text-3xl font-bold text-slate-900">{data.name}</h1>

            <span
              className={`rounded-full px-3 py-1 text-sm font-semibold ${
                isInStock
                  ? "bg-green-100 text-green-700"
                  : "bg-red-100 text-red-700"
              }`}
            >
              {isInStock ? "In Stock" : "Out of Stock"}
            </span>
          </div>

          <p className="mb-8 leading-relaxed text-slate-600">
            {data.description || "No description available."}
          </p>

          <div className="space-y-4 border-t border-slate-200 pt-6">
            <div className="flex justify-between gap-4">
              <span className="text-slate-500">Price</span>
              <span className="font-bold text-blue-700">{data.price}</span>
            </div>

            <div className="flex justify-between gap-4">
              <span className="text-slate-500">Available Quantity</span>
              <span className="font-medium text-slate-900">
                {data.quantity}
              </span>
            </div>

            <div className="flex justify-between gap-4">
              <span className="text-slate-500">Store</span>
              <span className="font-medium text-slate-900">
                {data.storeName}
              </span>
            </div>

            <div className="flex justify-between gap-4">
              <span className="text-slate-500">Added On</span>
              <span className="text-slate-900">
                {new Date(data.createdAt).toLocaleDateString()}
              </span>
            </div>
          </div>
        </article>
      </div>
    </main>
  );
}

export default ProductDetailsPage;
