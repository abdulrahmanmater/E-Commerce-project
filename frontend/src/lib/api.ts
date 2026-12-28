import { getAccessToken } from "./auth-token";

const API_BASE_URL = import.meta.env.VITE_API_BASE_URL ?? "/api";

interface ApiRequestOptions extends RequestInit {
  auth?: boolean;
  skipUnauthorizedEvent?: boolean;
  token?: string;
}

export class ApiError extends Error {
  public status: number;
  public data: unknown;

  constructor(message: string, status: number, data: unknown = null) {
    super(message);
    this.name = "ApiError";
    this.status = status;
    this.data = data;
  }
}

export async function apiRequest<T>(
  endpoint: string,
  options: ApiRequestOptions = {},
): Promise<T> {
  const {
    auth = true,
    skipUnauthorizedEvent = false,
    token,
    headers: customHeaders,
    body,
    ...requestOptions
  } = options;

  const headers = new Headers(customHeaders);

  if (body !== undefined && !(body instanceof FormData)) {
    if (!headers.has("Content-Type")) {
      headers.set("Content-Type", "application/json");
    }
  }

  if (auth) {
    const accessToken = token ?? getAccessToken();

    if (accessToken) {
      headers.set("Authorization", `Bearer ${accessToken}`);
    }
  }

  const normalizedEndpoint = endpoint.startsWith("/")
    ? endpoint
    : `/${endpoint}`;

  const response = await fetch(`${API_BASE_URL}${normalizedEndpoint}`, {
    ...requestOptions,
    headers,
    body:
      body === undefined
        ? undefined
        : body instanceof FormData || typeof body === "string"
          ? body
          : JSON.stringify(body),
  });

  if (response.status === 401 && auth && !skipUnauthorizedEvent) {
    window.dispatchEvent(new Event("auth:unauthorized"));
  }

  if (response.status === 204) {
    if (!response.ok) {
      throw new ApiError("Request failed", response.status);
    }

    return undefined as T;
  }

  const responseText = await response.text();

  let responseData: unknown = null;

  if (responseText) {
    try {
      responseData = JSON.parse(responseText);
    } catch {
      throw new ApiError(
        "The server returned an invalid JSON response.",
        response.status,
        responseText,
      );
    }
  }

  if (!response.ok) {
    const message =
      typeof responseData === "object" &&
      responseData !== null &&
      "message" in responseData &&
      typeof responseData.message === "string"
        ? responseData.message
        : `Request failed with status ${response.status}`;

    throw new ApiError(message, response.status, responseData);
  }

  if (responseData === null) {
    throw new ApiError(
      "The server returned an empty response.",
      response.status,
    );
  }

  return responseData as T;
}
