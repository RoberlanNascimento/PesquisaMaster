/**
 * Base URL centralizada da API PesquisaMaster.
 * Em produção/staging, defina VITE_API_URL no ambiente de build.
 */
const viteEnv = (import.meta as unknown as { env?: Record<string, string | undefined> }).env;

export const API_BASE_URL = (
  viteEnv?.VITE_API_URL || "http://127.0.0.1:8000"
).replace(/\/+$/, "");

export function apiUrl(path: string): string {
  const normalized = path.startsWith("/") ? path : `/${path}`;
  return `${API_BASE_URL}${normalized}`;
}
