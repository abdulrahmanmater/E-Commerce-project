import { useCallback, useEffect, useState, type ReactNode } from "react";

import {
  clearAccessToken,
  getAccessToken,
  isAccessTokenExpired,
  setAccessToken,
} from "../../lib/auth-token";

import { getCurrentUser, loginRequest, registerRequest } from "./auth-service";

import { AuthContext } from "./auth-context";

import type { AuthContextValue } from "./auth-context";

import type { AuthUser, LoginCredentials, RegisterCredentials } from "./types";

interface AuthProviderProps {
  children: ReactNode;
}

export function AuthProvider({ children }: AuthProviderProps) {
  const [user, setUser] = useState<AuthUser | null>(null);
  const [accessToken, setAccessTokenState] = useState<string | null>(null);
  const [isLoading, setIsLoading] = useState(true);

  const logout = useCallback(() => {
    clearAccessToken();
    setAccessTokenState(null);
    setUser(null);
  }, []);

  useEffect(() => {
    function handleUnauthorized() {
      logout();
    }

    window.addEventListener("auth:unauthorized", handleUnauthorized);

    return () => {
      window.removeEventListener("auth:unauthorized", handleUnauthorized);
    };
  }, [logout]);

  const login = useCallback(async (credentials: LoginCredentials) => {
    const response = await loginRequest(credentials);

    setAccessToken(response.tokens.accessToken);
    setAccessTokenState(response.tokens.accessToken);
    setUser(response.user);
  }, []);

  const register = useCallback(async (credentials: RegisterCredentials) => {
    const response = await registerRequest(credentials);

    setAccessToken(response.tokens.accessToken);
    setAccessTokenState(response.tokens.accessToken);
    setUser(response.user);
  }, []);

  useEffect(() => {
    let cancelled = false;

    async function restoreSession() {
      const token = getAccessToken();

      if (!token) {
        if (!cancelled) setIsLoading(false);
        return;
      }

      try {
        const response = await getCurrentUser(token);

        if (cancelled) return;

        setAccessTokenState(token);
        setUser(response.user);
      } catch {
        if (!cancelled) {
          clearAccessToken();
          setAccessTokenState(null);
          setUser(null);
        }
      } finally {
        if (!cancelled) {
          setIsLoading(false);
        }
      }
    }

    void restoreSession();

    return () => {
      cancelled = true;
    };
  }, []);

  useEffect(() => {
    function handleVisibilityChange() {
      if (document.visibilityState !== "visible") return;

      if (accessToken && isAccessTokenExpired(accessToken)) {
        logout();
      }
    }

    document.addEventListener("visibilitychange", handleVisibilityChange);

    return () => {
      document.removeEventListener("visibilitychange", handleVisibilityChange);
    };
  }, [accessToken, logout]);

  const value: AuthContextValue = {
    user,
    accessToken,
    isAuthenticated: Boolean(user && accessToken),
    isLoading,
    login,
    register,
    logout,
  };

  return (
    <AuthContext.Provider value={value}>
      {isLoading ? (
        <div className="flex min-h-screen items-center justify-center">
          <p>Loading...</p>
        </div>
      ) : (
        children
      )}
    </AuthContext.Provider>
  );
}
