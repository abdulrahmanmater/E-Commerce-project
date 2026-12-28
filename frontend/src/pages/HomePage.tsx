import { useSearchParams } from "react-router-dom";

import ProductCard from "../features/products/components/ProductCard";
import { useProducts } from "../features/products/hooks/useProducts";

import { useEffect } from "react";

function HomePage() {
  const [searchParams, setSearchParams] = useSearchParams();

  const rawPage = searchParams.get("page");
  const parsedPage = Number(rawPage);

  const isValidPage =
    rawPage === null || (Number.isInteger(parsedPage) && parsedPage > 0);

  const page = isValidPage ? parsedPage || 1 : 1;

  const { data, isPending, isError, error, isPlaceholderData } =
    useProducts(page);

  useEffect(() => {
    if (!isValidPage) {
      setSearchParams({}, { replace: true });
    }
  }, [isValidPage, setSearchParams]);

  function changePage(newPage: number) {
    setSearchParams({ page: String(newPage) });
  }

  if (isPending) {
    return <p className="p-8">Loading products...</p>;
  }

  if (isError) {
    return <p className="p-8">Error: {error.message}</p>;
  }

  if (page > data.pagination.totalPages && data.pagination.totalPages > 0) {
    return (
      <main className="min-h-screen flex flex-col items-center justify-center gap-4">
        <h1 className="text-2xl font-bold">Page not found</h1>

        <button
          onClick={() => changePage(1)}
          className="rounded-lg bg-blue-600 px-4 py-2 text-white"
        >
          Go to first page
        </button>
      </main>
    );
  }

  return (
    <main className="min-h-screen bg-slate-100 p-8">
      <h1 className="mb-6 text-3xl font-bold text-slate-900">
        E-Commerce Store
      </h1>
      {isPlaceholderData && (
        <p className="mb-4 text-sm text-blue-600">Loading next page...</p>
      )}
      <div className="grid grid-cols-1 gap-6 sm:grid-cols-2 lg:grid-cols-3 xl:grid-cols-4">
        {data.products.map((item) => (
          <ProductCard key={item.product.id} item={item} />
        ))}
      </div>

      <div className="mt-8 flex items-center justify-center gap-4">
        <button
          onClick={() => changePage(page - 1)}
          disabled={!data.pagination.hasPreviousPage || isPlaceholderData}
          className="rounded-lg bg-blue-600 px-4 py-2 text-white disabled:cursor-not-allowed disabled:opacity-40"
        >
          Previous
        </button>

        <span className="font-medium text-slate-700">
          Page {data.pagination.page} of {data.pagination.totalPages}
        </span>

        <button
          onClick={() => changePage(page + 1)}
          disabled={!data.pagination.hasNextPage || isPlaceholderData}
          className="rounded-lg bg-blue-600 px-4 py-2 text-white disabled:cursor-not-allowed disabled:opacity-40"
        >
          Next
        </button>
      </div>
    </main>
  );
}

export default HomePage;
