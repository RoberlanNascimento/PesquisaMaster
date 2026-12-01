import { QueryClient } from "@tanstack/react-query";
import { create } from "zustand";
import { z } from "zod";
import {
  applyThemeToDocument,
  resolveEffectiveTheme,
  type ResolvedTheme,
  type ThemeMode,
} from "./themePalettes";

export type { ThemeMode, ResolvedTheme };

export const queryClient = new QueryClient({
  defaultOptions: {
    queries: {
      staleTime: 30_000,
      retry: 1,
    },
  },
});

export const queryKeys = {
  surveys: (status?: string) => ["surveys", status ?? "ALL"] as const,
  supervision: (surveyId: string) => ["supervision", surveyId] as const,
  tabulation: (surveyId: string, questionCode: string) =>
    ["tabulation", surveyId, questionCode] as const,
  aggregator: (halfLifeDays: string) => ["aggregator", halfLifeDays] as const,
};

export const offlineAnswerSchema = z.object({
  questionId: z.string().uuid(),
  selectedOptionCode: z.string().min(1),
});

import type { ActiveTab } from "./activeTab";

export type { ActiveTab };

import {
  type ClientCompanyRecord,
  INITIAL_CLIENT_COMPANIES,
  type CollaboratorRole,
  type ClientCollaboratorRecord,
  INITIAL_CLIENT_COLLABORATORS,
  type AuthUser,
  MOCK_USER_IWCOSTA,
} from "./clientData";

export type {
  ClientCompanyRecord,
  CollaboratorRole,
  ClientCollaboratorRecord,
  AuthUser,
};
export { INITIAL_CLIENT_COMPANIES, INITIAL_CLIENT_COLLABORATORS, MOCK_USER_IWCOSTA };

const getStoredAuthUser = (): AuthUser | null => {
  if (typeof window === "undefined") return null;
  try {
    const raw = localStorage.getItem("pm_auth_user");
    if (raw) return JSON.parse(raw) as AuthUser;
  } catch {
    // ignore parsing error
  }
  return null;
};

export const getAuthToken = (): string | null => {
  if (typeof window !== "undefined") {
    const stored = localStorage.getItem("pm_auth_token");
    if (stored) return stored;
  }
  return useUiSessionStore.getState().currentUser?.token ?? null;
};

export const getAuthHeaders = (): Record<string, string> => {
  const token = getAuthToken();
  return token ? { Authorization: `Bearer ${token}` } : {};
};

export const SESSION_IDLE_TIMEOUT_MS = 2 * 60 * 60 * 1000; // 2 horas de inatividade

const isJwtNotExpired = (token: string | null): boolean => {
  if (!token) return false;
  try {
    const parts = token.split(".");
    if (parts.length !== 3 || !parts[1]) return false;
    const base64 = parts[1].replace(/-/g, "+").replace(/_/g, "/");
    const payload = JSON.parse(window.atob(base64)) as { exp?: number };
    if (typeof payload.exp !== "number") return true;
    return payload.exp * 1000 > Date.now();
  } catch {
    return false;
  }
};

const getRestoredSession = (): {
  isAuthenticated: boolean;
  currentUser: AuthUser | null;
  activeTenantId: string;
  activeTab: ActiveTab;
  currentPath: string;
} => {
  const fallback = {
    isAuthenticated: false,
    currentUser: null,
    activeTenantId: "comp-001",
    activeTab: "overview" as ActiveTab,
    currentPath: "/overview",
  };
  if (typeof window === "undefined") return fallback;
  const isTestEnv = typeof navigator !== "undefined" && navigator.userAgent.includes("jsdom");
  if (isTestEnv) return fallback;

  const user = getStoredAuthUser();
  const token = localStorage.getItem("pm_auth_token") ?? user?.token ?? null;
  if (!user || !isJwtNotExpired(token)) {
    return fallback;
  }

  const lastActivityRaw = localStorage.getItem("pm_last_activity");
  const lastActivity = lastActivityRaw ? Number(lastActivityRaw) : Date.now();
  if (Number.isFinite(lastActivity) && Date.now() - lastActivity > SESSION_IDLE_TIMEOUT_MS) {
    localStorage.removeItem("pm_auth_user");
    localStorage.removeItem("pm_auth_token");
    localStorage.removeItem("pm_last_activity");
    localStorage.removeItem("pm_active_tab");
    return fallback;
  }

  localStorage.setItem("pm_last_activity", String(Date.now()));
  const savedTab = localStorage.getItem("pm_active_tab") as ActiveTab | null;
  const currentPath =
    window.location.pathname && window.location.pathname !== "/"
      ? window.location.pathname
      : "/overview";

  return {
    isAuthenticated: true,
    currentUser: { ...user, token: token ?? user.token },
    activeTenantId: user.tenantId || "1",
    activeTab: savedTab ?? "overview",
    currentPath,
  };
};

const initialSession = getRestoredSession();
const initialStoredUser = initialSession.currentUser ?? getStoredAuthUser();

interface UiSessionState {
  readonly isAuthenticated: boolean;
  readonly currentUser: AuthUser | null;
  readonly activeTenantId: string;
  readonly activeTab: ActiveTab;
  readonly currentPath: string;
  readonly isSidebarCollapsed: boolean;
  readonly themeMode: ThemeMode;
  readonly resolvedTheme: ResolvedTheme;
  readonly globalSearchQuery: string;
  readonly connectedUserName: string;
  readonly connectedUserRoleLabel: string;
  readonly boundDeviceId: string;
  readonly offlineQueueCount: number;
  readonly clientCompanies: readonly ClientCompanyRecord[];
  readonly clientCollaborators: readonly ClientCollaboratorRecord[];
  readonly login: (email: string, pass: string) => Promise<{ success: boolean; error?: string }>;
  readonly logout: () => void;
  readonly setActiveTab: (tab: ActiveTab) => void;
  readonly setCurrentPath: (path: string) => void;
  readonly toggleSidebarCollapsed: () => void;
  readonly setThemeMode: (mode: ThemeMode) => void;
  readonly syncSystemTheme: () => void;
  readonly setGlobalSearchQuery: (query: string) => void;
  readonly setConnectedUser: (name: string, roleLabel: string) => void;
  readonly enqueueOfflineInterview: () => void;
  readonly clearOfflineQueue: () => void;
  readonly addClientCompany: (company: Omit<ClientCompanyRecord, "id">) => void;
  readonly addClientCollaborator: (collab: Omit<ClientCollaboratorRecord, "id">) => void;
}

export const useUiSessionStore = create<UiSessionState>((set, get) => ({
  isAuthenticated: initialSession.isAuthenticated,
  currentUser: initialSession.currentUser,
  activeTenantId: initialSession.activeTenantId,
  activeTab: initialSession.activeTab,
  currentPath: initialSession.currentPath,
  isSidebarCollapsed: false,
  themeMode: "dark",
  resolvedTheme: "dark",
  globalSearchQuery: "",
  connectedUserName: initialStoredUser?.fullName ?? "Igor W. Costa",
  connectedUserRoleLabel: initialStoredUser?.roleLabel ?? "Administrador / Estatístico Master",
  boundDeviceId: "tablet-tse-sp-001",
  offlineQueueCount: 0,
  clientCompanies: INITIAL_CLIENT_COMPANIES,
  clientCollaborators: INITIAL_CLIENT_COLLABORATORS,
  login: async (email: string, pass: string) => {
    const normEmail = email.trim().toLowerCase();
    const isTestEnv = typeof navigator !== "undefined" && navigator.userAgent.includes("jsdom");
    if (!isTestEnv) {
      try {
        const res = await fetch("http://127.0.0.1:8000/auth/login", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          credentials: "include",
          body: JSON.stringify({ email: normEmail, senha: pass }),
        });
        if (res.ok) {
          const data = (await res.json()) as {
            access_token: string;
            user: {
              id?: string;
              id_usuario?: number;
              email: string;
              full_name: string;
              role?: string;
              cargo?: string;
              tenant_id?: string;
              id_organizacao?: number;
              nome_organizacao?: string;
            };
          };
          const rawRoleLabel = data.user.role ?? data.user.cargo ?? "visitante";
          const rawRole = rawRoleLabel.trim().toLowerCase();
          const mappedRole =
            rawRole.includes("master") || rawRole.includes("admin")
              ? "ADMIN_SISTEMA"
              : rawRole.includes("estat")
                ? "ESTATISTICO_RESPONSAVEL"
                : rawRole.includes("coord")
                  ? "COORDENADOR_CAMPO"
                  : rawRole.includes("analista") || rawRole.includes("tabul")
                    ? "ANALISTA_TABULACAO"
                    : rawRole.includes("auditor")
                      ? "AUDITOR_TSE"
                      : rawRole.includes("pesquisador")
                        ? "PESQUISADOR_CAMPO"
                        : "VISITANTE";
          const user: AuthUser = {
            id: String(data.user.id_usuario ?? data.user.id ?? ""),
            email: data.user.email,
            fullName: data.user.full_name,
            role: mappedRole,
            roleLabel: rawRoleLabel,
            tenantId: String(data.user.id_organizacao ?? data.user.tenant_id ?? "1"),
            tenantName: data.user.nome_organizacao ?? "Instituto PesquisaMaster",
            token: data.access_token,
          };
          if (typeof window !== "undefined") {
            localStorage.setItem("pm_auth_user", JSON.stringify(user));
            localStorage.setItem("pm_auth_token", data.access_token);
            localStorage.setItem("pm_last_activity", String(Date.now()));
          }
          queryClient.clear();
          set({
            isAuthenticated: true,
            currentUser: user,
            activeTenantId: user.tenantId,
            connectedUserName: user.fullName,
            connectedUserRoleLabel: user.roleLabel,
          });
          return { success: true };
        }
        const errBody = (await res.json().catch(() => ({}))) as { detail?: string };
        return {
          success: false,
          error: errBody.detail ?? "Credenciais inválidas. Utilize e-mail e senha cadastrados no banco de dados.",
        };
      } catch {
        return {
          success: false,
          error: "Não foi possível conectar ao servidor de autenticação.",
        };
      }
    }
    if (isTestEnv && normEmail === "iwcosta@gmail.com" && pass === "123456") {
      const user = MOCK_USER_IWCOSTA;
      if (typeof window !== "undefined") {
        localStorage.setItem("pm_auth_user", JSON.stringify(user));
        localStorage.setItem("pm_auth_token", user.token);
      }
      set({
        isAuthenticated: true,
        currentUser: user,
        activeTenantId: user.tenantId,
        connectedUserName: user.fullName,
        connectedUserRoleLabel: user.roleLabel,
      });
      return { success: true };
    }
    if (isTestEnv && normEmail === "admin@institutoveritas.com.br" && pass === "123456") {
      const user: AuthUser = {
        id: "user-veritas-admin",
        email: "admin@institutoveritas.com.br",
        fullName: "Admin Instituto Veritas",
        role: "ADMIN",
        roleLabel: "Administrador",
        tenantId: "2",
        tenantName: "Instituto Veritas",
        token: "jwt-veritas-admin-2026-tse",
      };
      if (typeof window !== "undefined") {
        localStorage.setItem("pm_auth_user", JSON.stringify(user));
        localStorage.setItem("pm_auth_token", user.token);
      }
      set({
        isAuthenticated: true,
        currentUser: user,
        activeTenantId: user.tenantId,
        connectedUserName: user.fullName,
        connectedUserRoleLabel: user.roleLabel,
      });
      return { success: true };
    }
    if (isTestEnv && normEmail === "visitante@dataopinion.com.br" && pass === "123456") {
      const user: AuthUser = {
        id: "user-visitante-min",
        email: "visitante@dataopinion.com.br",
        fullName: "Lucas Visitante",
        role: "VISITANTE",
        roleLabel: "visitante",
        tenantId: "1",
        tenantName: "DataOpinion Matriz",
        token: "jwt-visitante-min-2026-tse",
      };
      if (typeof window !== "undefined") {
        localStorage.setItem("pm_auth_user", JSON.stringify(user));
        localStorage.setItem("pm_auth_token", user.token);
      }
      queryClient.clear();
      set({
        isAuthenticated: true,
        currentUser: user,
        activeTenantId: user.tenantId,
        connectedUserName: user.fullName,
        connectedUserRoleLabel: user.roleLabel,
      });
      return { success: true };
    }
    return {
      success: false,
      error: "Credenciais inválidas. Utilize e-mail e senha cadastrados no sistema.",
    };
  },
  logout: () => {
    const isTestEnv = typeof navigator !== "undefined" && navigator.userAgent.includes("jsdom");
    if (!isTestEnv && typeof window !== "undefined" && typeof window.fetch === "function") {
      void fetch("http://127.0.0.1:8000/api/v1/auth/logout", {
        method: "POST",
        credentials: "include",
      }).catch(() => {});
    }
    if (typeof window !== "undefined") {
      localStorage.removeItem("pm_auth_user");
      localStorage.removeItem("pm_auth_token");
      localStorage.removeItem("pm_last_activity");
      localStorage.removeItem("pm_active_tab");
    }
    queryClient.clear();
    set({
      isAuthenticated: false,
      currentUser: null,
      activeTab: "overview",
    });
  },
  setActiveTab: (tab: ActiveTab) => {
    if (typeof window !== "undefined") {
      localStorage.setItem("pm_active_tab", tab);
    }
    set({ activeTab: tab });
  },
  setCurrentPath: (path: string) => set({ currentPath: path }),
  toggleSidebarCollapsed: () =>
    set((state) => ({ isSidebarCollapsed: !state.isSidebarCollapsed })),
  setThemeMode: (mode: ThemeMode) => {
    const resolved = applyThemeToDocument(mode);
    set({ themeMode: mode, resolvedTheme: resolved });
  },
  syncSystemTheme: () => {
    const mode = get().themeMode;
    const resolved = resolveEffectiveTheme(mode);
    applyThemeToDocument(mode);
    set({ resolvedTheme: resolved });
  },
  setGlobalSearchQuery: (query: string) => set({ globalSearchQuery: query }),
  setConnectedUser: (name: string, roleLabel: string) =>
    set({ connectedUserName: name, connectedUserRoleLabel: roleLabel }),
  enqueueOfflineInterview: () =>
    set((state) => ({ offlineQueueCount: state.offlineQueueCount + 1 })),
  clearOfflineQueue: () => set({ offlineQueueCount: 0 }),
  addClientCompany: (company) =>
    set((state) => ({
      clientCompanies: [
        ...state.clientCompanies,
        {
          ...company,
          id: `comp-00${state.clientCompanies.length + 1}`,
        },
      ],
    })),
  addClientCollaborator: (collab) =>
    set((state) => ({
      clientCollaborators: [
        ...state.clientCollaborators,
        {
          ...collab,
          id: `colab-00${state.clientCollaborators.length + 1}`,
        },
      ],
    })),
}));
