/**
 * Global fetch interceptor for PesquisaMaster:
 * 1. Rewrites hardcoded `http://127.0.0.1:8000` / `http://localhost:8000` to `API_BASE_URL`
 *    so production deployments using `VITE_API_URL` work seamlessly.
 * 2. Injects `Authorization: Bearer <pm_auth_token>` on all API/auth requests.
 * 3. On `401 Unauthorized` (excluding `/auth/login` and `/auth/refresh`), performs a single
 *    silent `POST ${API_BASE_URL}/auth/refresh` (`credentials: "include"`), updates
 *    `pm_auth_token`, and retries the original request once.
 */

import { API_BASE_URL } from "./apiConfig";

const LOCAL_ORIGIN_RE = /^https?:\/\/(127\.0\.0\.1|localhost):8000/i;

let isInstalled = false;
let inflightRefresh: Promise<string | null> | null = null;

function extractRequestUrl(input: RequestInfo | URL): string {
  if (typeof input === "string") return input;
  if (input instanceof URL) return input.toString();
  return input.url;
}

function rewriteUrl(url: string): string {
  if (LOCAL_ORIGIN_RE.test(url)) {
    return url.replace(LOCAL_ORIGIN_RE, API_BASE_URL);
  }
  return url;
}

function isApiRequest(url: string): boolean {
  return (
    url.startsWith(API_BASE_URL) ||
    LOCAL_ORIGIN_RE.test(url) ||
    url.startsWith("/api/") ||
    url.startsWith("/auth/")
  );
}

function isAuthRefreshExcluded(url: string): boolean {
  return url.includes("/auth/login") || url.includes("/auth/refresh");
}

async function silentRefreshToken(
  originalFetch: typeof window.fetch,
): Promise<string | null> {
  if (inflightRefresh) return inflightRefresh;

  inflightRefresh = (async () => {
    try {
      const res = await originalFetch(`${API_BASE_URL}/auth/refresh`, {
        method: "POST",
        credentials: "include",
      });
      if (!res.ok) return null;
      const data = (await res.json().catch(() => ({}))) as { access_token?: string };
      if (!data.access_token) return null;
      window.localStorage.setItem("pm_auth_token", data.access_token);
      return data.access_token;
    } catch {
      return null;
    } finally {
      inflightRefresh = null;
    }
  })();

  return inflightRefresh;
}

export function installAuthFetchInterceptor(): void {
  if (isInstalled || typeof window === "undefined" || typeof window.fetch !== "function") {
    return;
  }
  isInstalled = true;

  const originalFetch = window.fetch.bind(window);

  window.fetch = async (input: RequestInfo | URL, init?: RequestInit): Promise<Response> => {
    const rawUrl = extractRequestUrl(input);
    const targetUrl = rewriteUrl(rawUrl);

    if (!isApiRequest(targetUrl)) {
      return originalFetch(input, init);
    }

    const effectiveInput: RequestInfo | URL =
      typeof input === "string"
        ? targetUrl
        : input instanceof URL
          ? new URL(targetUrl)
          : input;

    const buildInit = (overrideToken?: string): RequestInit => {
      const mergedHeaders = new Headers(
        init?.headers ?? (input instanceof Request ? input.headers : undefined),
      );
      const token = overrideToken ?? window.localStorage.getItem("pm_auth_token");
      if (token && (overrideToken || !mergedHeaders.has("Authorization"))) {
        mergedHeaders.set("Authorization", `Bearer ${token}`);
      }
      return {
        ...init,
        headers: mergedHeaders,
      };
    };

    const response = await originalFetch(effectiveInput, buildInit());

    if (response.status === 401 && !isAuthRefreshExcluded(targetUrl)) {
      const newToken = await silentRefreshToken(originalFetch);
      if (newToken) {
        return originalFetch(effectiveInput, buildInit(newToken));
      }
    }

    return response;
  };
}
