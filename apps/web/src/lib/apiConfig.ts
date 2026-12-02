const viteEnv = (import.meta as { env?: Record<string, string> }).env;

export const API_BASE_URL: string = (
  viteEnv?.VITE_API_URL || "http://127.0.0.1:8000"
).replace(/\/+$/, "");
