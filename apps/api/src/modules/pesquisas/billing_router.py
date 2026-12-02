"""Rotas de faturamento SaaS e integração com gateway Asaas (Pix, Boleto e Cartão)."""

from datetime import UTC, datetime, timedelta
from typing import Annotated, Literal

import httpx
from fastapi import APIRouter, Depends, Header, HTTPException, Request, status
from pydantic import BaseModel
from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession

from src.core.config import get_settings
from src.core.database import get_db_session
from src.modules.pesquisas.tenant_context import (
    TenantContext,
    require_roles,
    require_tenant_context,
)

billing_router = APIRouter(prefix="/billing", tags=["Faturamento SaaS (Asaas)"])
DbSessionDep = Annotated[AsyncSession, Depends(get_db_session)]
TenantDep = Annotated[TenantContext, Depends(require_tenant_context)]
AdminTenantDep = Annotated[TenantContext, Depends(require_roles("master", "administrador"))]

PLAN_SPECS: dict[str, dict[str, int | float | str]] = {
    "starter": {
        "name": "Starter Municipal",
        "price_brl": 890.0,
        "limite_pesquisas_ativas": 3,
        "limite_entrevistas_mes": 2500,
    },
    "pro": {
        "name": "Profissional Estadual",
        "price_brl": 2490.0,
        "limite_pesquisas_ativas": 10,
        "limite_entrevistas_mes": 10000,
    },
    "enterprise": {
        "name": "Enterprise Nacional TSE",
        "price_brl": 5990.0,
        "limite_pesquisas_ativas": 100,
        "limite_entrevistas_mes": 100000,
    },
}


class CheckoutRequest(BaseModel):
    plano_id: Literal["starter", "pro", "enterprise"]
    billing_type: Literal["PIX", "BOLETO", "CREDIT_CARD"] = "PIX"


@billing_router.get("/assinatura", summary="Retorna o plano e status de assinatura da organização logada")
async def get_assinatura(session: DbSessionDep, tenant: TenantDep) -> dict:
    settings = get_settings()
    res = await session.execute(
        text("""
            SELECT id_organizacao, nome_fantasia, razao_social, cnpj,
                   plano_assinatura, status_assinatura,
                   limite_pesquisas_ativas, limite_entrevistas_mes, ativo
            FROM public.sys_organizacoes
            WHERE id_organizacao = :tid
        """),
        {"tid": tenant.tenant_id},
    )
    row = res.mappings().first()
    if not row:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Organização não encontrada.")
    data = dict(row)
    data["asaas_configured"] = bool(settings.ASAAS_API_KEY)
    return data


@billing_router.post("/checkout", summary="Inicia assinatura ou alteração de plano via Asaas (ou sandbox local)")
async def create_checkout(
    payload: CheckoutRequest,
    session: DbSessionDep,
    tenant: AdminTenantDep,
) -> dict:
    spec = PLAN_SPECS[payload.plano_id]
    settings = get_settings()

    org_res = await session.execute(
        text("""
            SELECT id_organizacao, nome_fantasia, razao_social, cnpj
            FROM public.sys_organizacoes
            WHERE id_organizacao = :tid
        """),
        {"tid": tenant.tenant_id},
    )
    org = org_res.mappings().first()
    if not org:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Organização não encontrada.")

    checkout_url: str | None = None
    mode = "sandbox"

    if settings.ASAAS_API_KEY:
        headers = {
            "access_token": settings.ASAAS_API_KEY,
            "Content-Type": "application/json",
        }
        base_url = settings.ASAAS_API_URL.rstrip("/")
        next_due = (datetime.now(UTC) + timedelta(days=3)).strftime("%Y-%m-%d")
        async with httpx.AsyncClient(timeout=15.0) as client:
            cust_resp = await client.post(
                f"{base_url}/customers",
                headers=headers,
                json={
                    "name": org["razao_social"] or org["nome_fantasia"],
                    "cpfCnpj": "".join(ch for ch in str(org["cnpj"] or "") if ch.isdigit()),
                    "externalReference": f"org:{tenant.tenant_id}",
                },
            )
            if cust_resp.status_code >= 400:
                raise HTTPException(
                    status_code=status.HTTP_502_BAD_GATEWAY,
                    detail=f"Erro ao criar cliente no Asaas (HTTP {cust_resp.status_code}).",
                )
            customer_id = cust_resp.json().get("id")
            sub_resp = await client.post(
                f"{base_url}/subscriptions",
                headers=headers,
                json={
                    "customer": customer_id,
                    "billingType": payload.billing_type,
                    "value": spec["price_brl"],
                    "nextDueDate": next_due,
                    "cycle": "MONTHLY",
                    "description": f"PesquisaMaster SaaS — {spec['name']}",
                    "externalReference": f"org:{tenant.tenant_id}",
                },
            )
            if sub_resp.status_code >= 400:
                raise HTTPException(
                    status_code=status.HTTP_502_BAD_GATEWAY,
                    detail=f"Erro ao criar assinatura no Asaas (HTTP {sub_resp.status_code}).",
                )
            sub_data = sub_resp.json()
            checkout_url = sub_data.get("invoiceUrl") or sub_data.get("bankSlipUrl")
            mode = "asaas"

    await session.execute(
        text("""
            UPDATE public.sys_organizacoes
            SET plano_assinatura = :plano,
                status_assinatura = 'ativa',
                limite_pesquisas_ativas = :lim_pesq,
                limite_entrevistas_mes = :lim_ent
            WHERE id_organizacao = :tid
        """),
        {
            "plano": payload.plano_id,
            "lim_pesq": spec["limite_pesquisas_ativas"],
            "lim_ent": spec["limite_entrevistas_mes"],
            "tid": tenant.tenant_id,
        },
    )
    await session.commit()

    return {
        "status": "ok",
        "mode": mode,
        "plano_assinatura": payload.plano_id,
        "status_assinatura": "ativa",
        "limite_pesquisas_ativas": spec["limite_pesquisas_ativas"],
        "limite_entrevistas_mes": spec["limite_entrevistas_mes"],
        "checkout_url": checkout_url,
    }


@billing_router.post("/webhook/asaas", summary="Webhook Asaas para ativar/suspender assinatura automaticamente")
async def asaas_webhook(
    request: Request,
    session: DbSessionDep,
    asaas_access_token: str | None = Header(default=None, alias="asaas-access-token"),
) -> dict:
    settings = get_settings()
    if settings.ASAAS_WEBHOOK_TOKEN and asaas_access_token != settings.ASAAS_WEBHOOK_TOKEN:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Webhook token inválido.")

    body = await request.json()
    event = str(body.get("event") or "").upper()
    payment = body.get("payment") or body.get("subscription") or {}
    ext_ref = str(payment.get("externalReference") or "")
    if not ext_ref.startswith("org:"):
        return {"status": "ignored", "reason": "missing_org_reference"}

    try:
        org_id = int(ext_ref.split(":", 1)[1])
    except ValueError:
        return {"status": "ignored", "reason": "invalid_org_id"}

    if event in {"PAYMENT_CONFIRMED", "PAYMENT_RECEIVED"}:
        new_status = "ativa"
    elif event in {"PAYMENT_OVERDUE", "SUBSCRIPTION_DELETED", "SUBSCRIPTION_INACTIVATED"}:
        new_status = "suspensa"
    else:
        return {"status": "ignored", "event": event}

    await session.execute(
        text("""
            UPDATE public.sys_organizacoes
            SET status_assinatura = :st
            WHERE id_organizacao = :id_org
        """),
        {"st": new_status, "id_org": org_id},
    )
    await session.commit()
    return {"status": "processed", "id_organizacao": org_id, "status_assinatura": new_status}
