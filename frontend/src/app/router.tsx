import { createBrowserRouter } from "react-router-dom";

import HomePage from "../pages/HomePage";
import ProductDetailsPage from "../pages/ProductDetailsPage";
import NotFoundPage from "../pages/NotFoundPage";

export const router = createBrowserRouter([
  {
    path: "/",
    element: <HomePage />,
  },
  {
    path: "/products/:productId",
    element: <ProductDetailsPage />,
  },
  {
    path: "*",
    element: <NotFoundPage />,
  },
]);

export default router;
