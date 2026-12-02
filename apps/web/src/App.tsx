import React, { useEffect } from "react";
import { QueryClientProvider } from "@tanstack/react-query";
import { SidebarNav } from "./components/ui/SidebarNav";
import { GlobalConfirmHost } from "./components/ui/GlobalConfirmModal";
import { StandardPageTemplate } from "./components/layout/StandardPageTemplate";
import { WorkspaceTabResolver } from "./components/layout/WorkspaceTabResolver";
import { RbacProvider } from "./components/security/RbacGuard";
import { LoginFeature } from "./features/auth/LoginFeature";
import { NOCTURNE_TOKENS } from "./lib/designTokens";
import { queryClient, SESSION_IDLE_TIMEOUT_MS, useUiSessionStore } from "./lib/store";
import { PATH_TO_TAB, TAB_METADATA } from "./lib/appRoutes";

function MainWorkspace(): React.JSX.Element {
  const isAuthenticated = useUiSessionStore((state) => state.isAuthenticated);
  const activeTab = useUiSessionStore((state) => state.activeTab);
  const setActiveTab = useUiSessionStore((state) => state.setActiveTab);
  const isSidebarCollapsed = useUiSessionStore((state) => state.isSidebarCollapsed);
  const themeMode = useUiSessionStore((state) => state.themeMode);
  const syncSystemTheme = useUiSessionStore((state) => state.syncSystemTheme);

  useEffect(() => {
    syncSystemTheme();
    if (typeof window === "undefined" || typeof window.matchMedia !== "function") return;
    const mql = window.matchMedia("(prefers-color-scheme: light)");
    const handleChange = (): void => {
      syncSystemTheme();
    };
    if (typeof mql.addEventListener === "function") {
      mql.addEventListener("change", handleChange);
      return () => mql.removeEventListener("change", handleChange);
    }
    return undefined;
  }, [themeMode, syncSystemTheme]);

  useEffect(() => {
    if (typeof window === "undefined") return;
    const pathname = window.location.pathname;
    const matched = PATH_TO_TAB[pathname];
    if (matched) {
      setActiveTab(matched);
    }

    const handlePopState = (): void => {
      const p = window.location.pathname;
      const tab = PATH_TO_TAB[p];
      if (tab) setActiveTab(tab);
    };

    const handleSessionExpired = (): void => {
      useUiSessionStore.getState().logout();
    };

    window.addEventListener("popstate", handlePopState);
    window.addEventListener("pm:session-expired", handleSessionExpired);
    return () => {
      window.removeEventListener("popstate", handlePopState);
      window.removeEventListener("pm:session-expired", handleSessionExpired);
    };
  }, [setActiveTab]);

  useEffect(() => {
    if (!isAuthenticated || typeof window === "undefined") return;

    let lastWrite = Date.now();
    localStorage.setItem("pm_last_activity", String(lastWrite));

    const recordActivity = (): void => {
      const now = Date.now();
      if (now - lastWrite >= 15_000) {
        lastWrite = now;
        localStorage.setItem("pm_last_activity", String(now));
      }
    };

    const events: Array<keyof WindowEventMap> = ["mousemove", "keydown", "click", "scroll", "touchstart"];
    for (const ev of events) {
      window.addEventListener(ev, recordActivity, { passive: true });
    }

    const intervalId = window.setInterval(() => {
      const raw = localStorage.getItem("pm_last_activity");
      const last = raw ? Number(raw) : Date.now();
      if (Number.isFinite(last) && Date.now() - last > SESSION_IDLE_TIMEOUT_MS) {
        useUiSessionStore.getState().logout();
      }
    }, 60_000);

    return () => {
      for (const ev of events) {
        window.removeEventListener(ev, recordActivity);
      }
      window.clearInterval(intervalId);
    };
  }, [isAuthenticated]);

  if (!isAuthenticated) {
    return <LoginFeature />;
  }

  const meta = TAB_METADATA[activeTab] ?? {
    domain: "Plataforma Eleitoral TSE",
    label: activeTab,
  };

  return (
    <div
      style={{
        display: "flex",
        minHeight: "100vh",
        backgroundColor: NOCTURNE_TOKENS.colors.surfaceBase,
        color: NOCTURNE_TOKENS.colors.textPrimary,
        fontFamily: NOCTURNE_TOKENS.typography.fontFamily,
      }}
    >
      <SidebarNav />
      <main
        data-testid="central-page-presentation-area"
        style={{
          marginLeft: isSidebarCollapsed ? "72px" : "260px",
          flex: 1,
          minWidth: 0,
          display: "flex",
          justifyContent: "center",
          backgroundColor: NOCTURNE_TOKENS.colors.surfaceBase,
          transition: "margin-left 0.2s ease",
        }}
      >
        <StandardPageTemplate
          activeTab={activeTab}
          domainLabel={meta.domain}
          pageLabel={meta.label}
        >
          <WorkspaceTabResolver activeTab={activeTab} />
        </StandardPageTemplate>
      </main>
    </div>
  );
}

export function App(): React.JSX.Element {
  return (
    <QueryClientProvider client={queryClient}>
      <RbacProvider>
        <MainWorkspace />
        <GlobalConfirmHost />
      </RbacProvider>
    </QueryClientProvider>
  );
}
