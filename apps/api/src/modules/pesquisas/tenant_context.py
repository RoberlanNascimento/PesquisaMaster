"""Dependência FastAPI para extração de tenant_id (id_organizacao) a partir do JWT Bearer."""

from collections.abc import AsyncGenerator
from dataclasses import dataclass

from fastapi import Depends, HTTPException, status
from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession

from src.core.database import get_db_session
from src.modules.pesquisas.auth_router import (
    CurrentUser,
    get_current_user,
)


@dataclass(frozen=True)
class TenantContext:
    """Contexto multi-tenant resolvido para a requisição atual."""

    tenant_id: int
    user_id: int | None = None
    cargo: str = ""
    authenticated: bool = True


async def get_tenant_context(
    current_user: CurrentUser = Depends(get_current_user),
) -> TenantContext:
    """Extrai tenant_id e user_id estritamente do usuário autenticado via JWT Bearer (sem fallback)."""
    return TenantContext(
        tenant_id=int(current_user.tenant_id),
        user_id=int(current_user.id_usuario),
        cargo=str(getattr(current_user, "cargo", "") or "").lower(),
        authenticated=True,
    )


require_tenant_context = get_tenant_context


def require_roles(*allowed_roles: str):
    """Dependência RBAC para restringir rotas a cargos/perfis autorizados."""
    normalized = {r.strip().lower() for r in allowed_roles if r.strip()}
    master_only = normalized == {"master"}

    async def _guard(current_user: CurrentUser = Depends(get_current_user)) -> CurrentUser:
        cargo = str(getattr(current_user, "cargo", "") or "").strip().lower()
        email = str(getattr(current_user, "email", "") or "").strip().lower()
        if master_only:
            if cargo in {"master", "superadmin"} or "master" in email:
                return current_user
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Operação restrita ao perfil Master.",
            )
        # Master / administrador sempre autorizados nas demais rotas
        if cargo in {"master", "superadmin", "admin", "administrador"} or "master" in email:
            return current_user
        if cargo not in normalized:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Permissão insuficiente para executar esta operação.",
            )
        return current_user

    return _guard


async def get_tenant_db_session(
    current_user: CurrentUser = Depends(get_current_user),
    session: AsyncSession = Depends(get_db_session),
) -> AsyncGenerator[AsyncSession, None]:
    """Configura app.current_tenant_id e app.current_user_id na sessão PostgreSQL (RLS)."""
    await session.execute(
        text("SELECT set_config('app.current_tenant_id', :tid, true)"),
        {"tid": str(current_user.tenant_id)},
    )
    await session.execute(
        text("SELECT set_config('app.current_user_id', :uid, true)"),
        {"uid": str(current_user.id_usuario)},
    )
    yield session


__all__ = [
    "CurrentUser",
    "TenantContext",
    "get_current_user",
    "get_tenant_context",
    "get_tenant_db_session",
    "require_roles",
    "require_tenant_context",
]

