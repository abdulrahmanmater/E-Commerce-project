import { apiRequest } from "../../lib/api";

import type {
  AuthResponse,
  CurrentUserResponse,
  LoginCredentials,
  RegisterCredentials,
} from "./types";

export function loginRequest(
  credentials: LoginCredentials,
): Promise<AuthResponse> {
  return apiRequest<AuthResponse>("/auth/login", {
    method: "POST",
    body: JSON.stringify(credentials),
    auth: false,
  });
}

export function registerRequest(
  credentials: RegisterCredentials,
): Promise<AuthResponse> {
  return apiRequest<AuthResponse>("/auth/register", {
    method: "POST",
    body: JSON.stringify(credentials),
    auth: false,
  });
}

export function getCurrentUser(token: string): Promise<CurrentUserResponse> {
  return apiRequest<CurrentUserResponse>("/users/me", {
    method: "GET",
    headers: {
      Authorization: `Bearer ${token}`,
    },
    skipUnauthorizedEvent: true,
  });
}
