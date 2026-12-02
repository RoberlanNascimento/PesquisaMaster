"""Rotas de Autenticação JWT + Cookie HttpOnly via fn_autenticar_usuario (PostgreSQL)."""

from collections import defaultdict, deque
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
import time
from typing import Annotated

import jwt
from fastapi import APIRouter, Depends, HTTPException, Request, Response, status
from pydantic import BaseModel, EmailStr, Field
from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession

from src.core.config import get_settings
from src.core.database import get_db_session

auth_router = APIRouter(prefix="/auth", tags=["Autenticação & Sessão"])
DbSessionDep = Annotated[AsyncSession, Depends(get_db_session)]

_LOGIN_RATE_WINDOW_SECONDS = 300
_LOGIN_MAX_ATTEMPTS = 10
_login_attempts: dict[str, deque[float]] = defaultdict(deque)


def _check_login_rate_limit(key: str) -> None:
    now = time.monotonic()
    bucket = _login_attempts[key]
    while bucket and (now - bucket[0]) > _LOGIN_RATE_WINDOW_SECONDS:
        bucket.popleft()
    if len(bucket) >= _LOGIN_MAX_ATTEMPTS:
        retry_after = max(1, int(_LOGIN_RATE_WINDOW_SECONDS - (now - bucket[0])))
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail="Muitas tentativas de login. Aguarde alguns minutos e tente novamente.",
            headers={"Retry-After": str(retry_after)},
        )


def _record_login_failure(key: str) -> None:
    _login_attempts[key].append(time.monotonic())


def _clear_login_failures(key: str) -> None:
    _login_attempts.pop(key, None)


class LoginRequest(BaseModel):
    email: EmailStr
    senha: str = Field(..., min_length=1)


def _create_token(payload: dict, expires_delta: timedelta) -> str:
    settings = get_settings()
    to_encode = payload.copy()
    to_encode["exp"] = datetime.now(UTC) + expires_delta
    to_encode["iat"] = datetime.now(UTC)
    return jwt.encode(to_encode, settings.jwt_secret_key, algorithm=settings.jwt_algorithm)


@dataclass(frozen=True)
class CurrentUser:
    """Usuário autenticado extraído do JWT Bearer."""

    id_usuario: int
    tenant_id: int
    cargo: str
    email: str


def decode_access_token(token: str) -> dict:
    settings = get_settings()
    return jwt.decode(token, settings.jwt_secret_key, algorithms=[settings.jwt_algorithm])


async def get_current_user(request: Request) -> CurrentUser:
    """Valida Authorization: Bearer <access_token> e retorna o usuário autenticado."""
    auth_header = request.headers.get("authorization", "")
    if not auth_header.startswith("Bearer "):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Token de autenticação não fornecido.",
        )

    token = auth_header.removeprefix("Bearer ").strip()
    if not token:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Token de autenticação vazio.",
        )

    try:
        claims = decode_access_token(token)
    except jwt.ExpiredSignatureError as exc:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Sessão expirada.",
        ) from exc
    except jwt.InvalidTokenError as exc:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Token inválido.",
        ) from exc

    if claims.get("type") == "refresh":
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Refresh token não pode ser usado para acessar recursos da API.",
        )

    raw_uid = claims.get("id_usuario") or claims.get("sub")
    raw_tid = claims.get("tenant_id") or claims.get("id_organizacao")
    try:
        id_usuario = int(raw_uid)
        tenant_id = int(raw_tid)
    except (TypeError, ValueError) as exc:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Claims de identificação inválidas no token.",
        ) from exc

    return CurrentUser(
        id_usuario=id_usuario,
        tenant_id=tenant_id,
        cargo=str(claims.get("cargo") or ""),
        email=str(claims.get("email") or ""),
    )


@auth_router.post("/login", summary="Autentica usuário via fn_autenticar_usuario e emite JWT + Cookie HttpOnly")
async def login(
    payload: LoginRequest,
    request: Request,
    response: Response,
    session: DbSessionDep,
) -> dict:
    client_ip = request.client.host if request.client else "127.0.0.1"
    user_agent = request.headers.get("user-agent", "PesquisaMaster-Web")
    normalized_email = payload.email.strip().lower()
    rate_key = f"{client_ip}:{normalized_email}"
    _check_login_rate_limit(rate_key)

    res = await session.execute(
        text("""
            SELECT autenticado, mensagem_erro, id_usuario, id_organizacao,
                   nome_usuario, email_usuario, cargo, nome_organizacao,
                   plano_assinatura, exige_troca_senha
            FROM fn_autenticar_usuario(:email, :senha, :ip, :ua)
        """),
        {
            "email": normalized_email,
            "senha": payload.senha,
            "ip": client_ip,
            "ua": user_agent,
        },
    )
    row = res.fetchone()
    if not row:
        _record_login_failure(rate_key)
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Falha ao consultar serviço de autenticação.",
        )

    auth_data = dict(row._mapping)
    if not auth_data.get("autenticado"):
        _record_login_failure(rate_key)
        await session.commit()
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail=auth_data.get("mensagem_erro") or "E-mail ou senha inválidos.",
        )

    rev_res = await session.execute(
        text("SELECT revogado FROM sys_usuarios WHERE id_usuario = :id_u"),
        {"id_u": auth_data["id_usuario"]},
    )
    if bool(rev_res.scalar()):
        await session.commit()
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Acesso revogado pelo administrador. Aguarde nova autorização.",
        )

    org_res = await session.execute(
        text("""
            SELECT status_assinatura, ativo
            FROM public.sys_organizacoes
            WHERE id_organizacao = :id_org
        """),
        {"id_org": auth_data["id_organizacao"]},
    )
    org_row = org_res.mappings().first()
    if org_row and (
        not bool(org_row["ativo"])
        or str(org_row["status_assinatura"] or "").strip().lower() == "suspensa"
    ):
        await session.commit()
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Assinatura da organização suspensa. Regularize o pagamento para restabelecer o acesso.",
        )

    _clear_login_failures(rate_key)
    await session.commit()

    claims = {
        "sub": str(auth_data["id_usuario"]),
        "id_usuario": auth_data["id_usuario"],
        "tenant_id": auth_data["id_organizacao"],
        "email": auth_data["email_usuario"],
        "nome": auth_data["nome_usuario"],
        "cargo": auth_data["cargo"],
        "nome_organizacao": auth_data["nome_organizacao"],
        "plano": auth_data["plano_assinatura"],
    }

    access_token = _create_token(claims, timedelta(minutes=15))
    refresh_token = _create_token(
        {"sub": str(auth_data["id_usuario"]), "tenant_id": auth_data["id_organizacao"], "type": "refresh"},
        timedelta(days=7),
    )

    settings = get_settings()
    response.set_cookie(
        key="pm_refresh_token",
        value=refresh_token,
        httponly=True,
        samesite="lax",
        secure=(settings.ENV == "production"),
        max_age=7 * 24 * 3600,
        path="/",
    )

    return {
        "access_token": access_token,
        "token_type": "bearer",
        "expires_in": 900,
        "user": {
            "id_usuario": auth_data["id_usuario"],
            "id_organizacao": auth_data["id_organizacao"],
            "tenant_id": auth_data["id_organizacao"],
            "full_name": auth_data["nome_usuario"],
            "email": auth_data["email_usuario"],
            "role": auth_data["cargo"],
            "nome_organizacao": auth_data["nome_organizacao"],
            "plano_assinatura": auth_data["plano_assinatura"],
            "exige_troca_senha": False if auth_data["cargo"] == "administrador" else auth_data["exige_troca_senha"],
        },
    }


@auth_router.get("/me", summary="Retorna dados do usuário autenticado pelo Bearer JWT")
async def get_me(request: Request) -> dict:
    auth_header = request.headers.get("authorization", "")
    if not auth_header.startswith("Bearer "):
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Token não fornecido.")

    token = auth_header.removeprefix("Bearer ").strip()
    try:
        claims = decode_access_token(token)
    except jwt.ExpiredSignatureError:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Sessão expirada.")
    except jwt.InvalidTokenError:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Token inválido.")

    if claims.get("type") == "refresh":
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Refresh token não é aceito neste endpoint.",
        )

    return {
        "id_usuario": claims.get("id_usuario"),
        "id_organizacao": claims.get("tenant_id"),
        "tenant_id": claims.get("tenant_id"),
        "full_name": claims.get("nome"),
        "email": claims.get("email"),
        "role": claims.get("cargo"),
        "nome_organizacao": claims.get("nome_organizacao"),
        "plano_assinatura": claims.get("plano"),
    }


@auth_router.post("/refresh", summary="Renova o access_token usando o cookie HttpOnly pm_refresh_token")
async def refresh_access_token(
    request: Request,
    response: Response,
    session: DbSessionDep,
) -> dict:
    refresh_cookie = request.cookies.get("pm_refresh_token")
    if not refresh_cookie:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Refresh token ausente.",
        )

    try:
        claims = decode_access_token(refresh_cookie)
    except jwt.ExpiredSignatureError:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Refresh token expirado.")
    except jwt.InvalidTokenError:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Refresh token inválido.")

    if claims.get("type") != "refresh":
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Token não é do tipo refresh.")

    user_id = int(claims.get("sub") or 0)
    res = await session.execute(
        text("""
            SELECT u.id_usuario, u.id_organizacao, u.nome, u.email, u.cargo, u.ativo, u.revogado,
                   o.nome_fantasia AS nome_organizacao, o.plano_assinatura,
                   o.status_assinatura, o.ativo AS org_ativa
            FROM public.sys_usuarios u
            LEFT JOIN public.sys_organizacoes o ON o.id_organizacao = u.id_organizacao
            WHERE u.id_usuario = :id_u
        """),
        {"id_u": user_id},
    )
    row = res.mappings().first()
    if not row or not row["ativo"] or row["revogado"]:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Usuário inativo ou revogado.",
        )
    if not bool(row["org_ativa"]) or str(row["status_assinatura"] or "").strip().lower() == "suspensa":
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Assinatura da organização suspensa. Regularize o pagamento para restabelecer o acesso.",
        )

    new_claims = {
        "sub": str(row["id_usuario"]),
        "id_usuario": row["id_usuario"],
        "tenant_id": row["id_organizacao"],
        "email": row["email"],
        "nome": row["nome"],
        "cargo": row["cargo"],
        "nome_organizacao": row["nome_organizacao"],
        "plano": row["plano_assinatura"],
    }
    new_access_token = _create_token(new_claims, timedelta(minutes=15))
    new_refresh_token = _create_token(
        {"sub": str(row["id_usuario"]), "tenant_id": row["id_organizacao"], "type": "refresh"},
        timedelta(days=7),
    )
    settings = get_settings()
    response.set_cookie(
        key="pm_refresh_token",
        value=new_refresh_token,
        httponly=True,
        samesite="lax",
        secure=(settings.ENV == "production"),
        max_age=7 * 24 * 3600,
        path="/",
    )
    return {
        "access_token": new_access_token,
        "token_type": "bearer",
        "expires_in": 900,
    }


@auth_router.post("/logout", summary="Encerra sessão e remove Cookie HttpOnly")
async def logout(response: Response) -> dict:
    response.delete_cookie(key="pm_refresh_token", path="/")
    return {"status": "ok"}

