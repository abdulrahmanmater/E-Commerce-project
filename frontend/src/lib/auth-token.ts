const ACCESS_TOKEN_KEY = "ecommerce_access_token";

export function setAccessToken(token: string): void {
  localStorage.setItem(ACCESS_TOKEN_KEY, token);
}

export function getAccessToken(): string | null {
  const token = localStorage.getItem(ACCESS_TOKEN_KEY);

  if (!token || isAccessTokenExpired(token)) {
    clearAccessToken();
    return null;
  }

  return token;
}

export function clearAccessToken(): void {
  localStorage.removeItem(ACCESS_TOKEN_KEY);
}

export function isAccessTokenExpired(token: string): boolean {
  try {
    const payload = token.split(".")[1];

    if (!payload) return true;

    const base64 = payload
      .replace(/-/g, "+")
      .replace(/_/g, "/")
      .padEnd(Math.ceil(payload.length / 4) * 4, "=");
    const decoded = JSON.parse(atob(base64));

    if (typeof decoded.exp !== "number") return true;

    return Date.now() >= decoded.exp * 1000;
  } catch {
    return true;
  }
}
