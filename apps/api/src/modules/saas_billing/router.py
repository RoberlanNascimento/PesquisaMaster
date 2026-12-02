"""Rotas REST portáveis do módulo de Assinatura e Faturamento SaaS (100% PostgreSQL)."""

from datetime import UTC, datetime, timedelta
from typing import Annotated
import uuid

import httpx
from fastapi import APIRouter, Depends, Header, HTTPException, Request, status
from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession

from src.core.config import get_settings
from src.core.database import get_db_session
from src.modules.pesquisas.tenant_context import (
    TenantContext,
    require_roles,
    require_tenant_context,
)
from src.modules.saas_billing.schema_bootstrap import ensure_saas_billing_schema
from src.modules.saas_billing.schemas import (
    SaasBillingOverviewOut,
    SaasBillingProfileIn,
    SaasBillingProfileOut,
    SaasCheckoutRequest,
    SaasInvoiceOut,
    SaasPaymentMethodOut,
    SaasPaymentTypeOut,
    SaasPlanOut,
    SaasPlanPriceUpdateIn,
    SaasSubscriptionOut,
)

saas_billing_router = APIRouter(prefix="/saas-billing", tags=["Assinatura SaaS (Módulo Portável)"])
DbSessionDep = Annotated[AsyncSession, Depends(get_db_session)]
TenantDep = Annotated[TenantContext, Depends(require_tenant_context)]
AdminTenantDep = Annotated[TenantContext, Depends(require_roles("master", "administrador"))]
SuperAdminDep = Annotated[TenantContext, Depends(require_roles("master", "superadmin"))]


async def _sync_host_organization(
    session: AsyncSession,
    tenant_id: int,
    plan_code: str | None = None,
    status_assinatura: str | None = None,
    max_surveys: int | None = None,
    max_interviews: int | None = None,
) -> None:
    """Sincroniza `sys_organizacoes` caso a tabela exista na aplicação hospedeira."""
    exists_res = await session.execute(
        text("SELECT to_regclass('public.sys_organizacoes') IS NOT NULL"),
    )
    if not bool(exists_res.scalar()):
        return

    updates: list[str] = []
    params: dict[str, object] = {"tid": tenant_id}
    if plan_code is not None:
        updates.append("plano_assinatura = :plan_code")
        params["plan_code"] = plan_code
    if status_assinatura is not None:
        updates.append("status_assinatura = :status_assinatura")
        params["status_assinatura"] = status_assinatura
    if max_surveys is not None:
        updates.append("limite_pesquisas_ativas = :max_surveys")
        params["max_surveys"] = max_surveys
    if max_interviews is not None:
        updates.append("limite_entrevistas_mes = :max_interviews")
        params["max_interviews"] = max_interviews
    if not updates:
        return

    await session.execute(
        text(f"UPDATE public.sys_organizacoes SET {', '.join(updates)} WHERE id_organizacao = :tid"),
        params,
    )


async def _ensure_tenant_subscription(session: AsyncSession, tenant_id: int) -> dict:
    """Garante que o tenant possua uma linha em `saas_subscriptions` (sem dados mockados)."""
    res = await session.execute(
        text("SELECT * FROM public.saas_subscriptions WHERE tenant_id = :tid"),
        {"tid": tenant_id},
    )
    row = res.mappings().first()
    if row:
        return dict(row)

    # Tenta ler o plano inicial da organização hospedeira (se existir)
    default_plan = "pro"
    default_status = "ativa"
    exists_res = await session.execute(
        text("SELECT to_regclass('public.sys_organizacoes') IS NOT NULL"),
    )
    if bool(exists_res.scalar()):
        org_res = await session.execute(
            text("""
                SELECT plano_assinatura, status_assinatura
                FROM public.sys_organizacoes
                WHERE id_organizacao = :tid
            """),
            {"tid": tenant_id},
        )
        org_row = org_res.mappings().first()
        if org_row:
            candidate_plan = str(org_row["plano_assinatura"] or "pro").strip().lower()
            plan_check = await session.execute(
                text("SELECT code FROM public.saas_plans WHERE code = :c"),
                {"c": candidate_plan},
            )
            if plan_check.scalar():
                default_plan = candidate_plan
            default_status = str(org_row["status_assinatura"] or "ativa").strip().lower()

    ins = await session.execute(
        text("""
            INSERT INTO public.saas_subscriptions (tenant_id, plan_code, status, billing_type, gateway)
            VALUES (:tid, :plan_code, :st, 'PIX', 'asaas')
            ON CONFLICT (tenant_id) DO UPDATE SET updated_at = NOW()
            RETURNING *
        """),
        {"tid": tenant_id, "plan_code": default_plan, "st": default_status},
    )
    await session.commit()
    return dict(ins.mappings().one())


async def _reconcile_subscription_expiration(session: AsyncSession, sub: dict) -> dict:
    """Vence automaticamente assinaturas não-cartão de crédito após current_period_end, liberando todos os planos."""
    status_cur = str(sub.get("status") or "").strip().lower()
    billing_type = str(sub.get("billing_type") or "").strip().upper()
    period_end = sub.get("current_period_end")
    if status_cur == "ativa" and billing_type != "CREDIT_CARD" and isinstance(period_end, datetime):
        now_utc = datetime.now(UTC)
        period_end_utc = period_end if period_end.tzinfo else period_end.replace(tzinfo=UTC)
        if period_end_utc < now_utc:
            upd = await session.execute(
                text("""
                    UPDATE public.saas_subscriptions
                    SET status = 'vencida', updated_at = NOW()
                    WHERE id_subscription = :id_sub
                    RETURNING *
                """),
                {"id_sub": sub["id_subscription"]},
            )
            await _sync_host_organization(
                session,
                tenant_id=int(sub["tenant_id"]),
                status_assinatura="vencida",
            )
            await session.commit()
            updated_row = upd.mappings().first()
            if updated_row:
                return dict(updated_row)
    return sub


@saas_billing_router.get(
    "/overview",
    response_model=SaasBillingOverviewOut,
    summary="Retorna planos, assinatura ativa e faturas reais do PostgreSQL (auto-bootstrap de tabelas)",
)
async def get_billing_overview(session: DbSessionDep, tenant: TenantDep) -> SaasBillingOverviewOut:
    await ensure_saas_billing_schema(session)
    sub = await _ensure_tenant_subscription(session, tenant.tenant_id)
    sub = await _reconcile_subscription_expiration(session, sub)
    sub = await _reconcile_subscription_expiration(session, sub)

    plans_res = await session.execute(
        text("""
            SELECT id_plan, code, name, description, price_brl, billing_cycle,
                   max_active_surveys, max_interviews_month, features, is_popular
            FROM public.saas_plans
            WHERE is_active = TRUE
            ORDER BY sort_order ASC, id_plan ASC
        """),
    )
    plans = [
        SaasPlanOut(
            id_plan=r["id_plan"],
            code=r["code"],
            name=r["name"],
            description=r["description"],
            price_brl=float(r["price_brl"]),
            billing_cycle=r["billing_cycle"],
            max_active_surveys=r["max_active_surveys"],
            max_interviews_month=r["max_interviews_month"],
            features=list(r["features"] or []),
            is_popular=bool(r["is_popular"]),
        )
        for r in plans_res.mappings().all()
    ]

    inv_res = await session.execute(
        text("""
            SELECT id_invoice, tenant_id, invoice_number, plan_code, amount_brl,
                   billing_type, payment_type_code, status, nfse_status,
                   nfse_number, nfse_pdf_url, due_date, paid_at, payment_url, created_at
            FROM public.saas_invoices
            WHERE tenant_id = :tid
            ORDER BY created_at DESC, id_invoice DESC
            LIMIT 50
        """),
        {"tid": tenant.tenant_id},
    )
    invoices = [
        SaasInvoiceOut(
            id_invoice=r["id_invoice"],
            tenant_id=r["tenant_id"],
            invoice_number=r["invoice_number"],
            plan_code=r["plan_code"],
            amount_brl=float(r["amount_brl"]),
            billing_type=r["billing_type"],
            payment_type_code=r["payment_type_code"] or "RECORRENTE_MENSAL",
            status=r["status"],
            nfse_status=r["nfse_status"] or "pronta_emissao",
            nfse_number=r["nfse_number"],
            nfse_pdf_url=r["nfse_pdf_url"],
            due_date=r["due_date"],
            paid_at=r["paid_at"],
            payment_url=r["payment_url"],
            created_at=r["created_at"],
        )
        for r in inv_res.mappings().all()
    ]

    ptypes_res = await session.execute(
        text("""
            SELECT id_payment_type, code, name, description, installments_allowed
            FROM public.saas_payment_types
            WHERE is_active = TRUE
            ORDER BY sort_order ASC, id_payment_type ASC
        """),
    )
    payment_types = [SaasPaymentTypeOut(**dict(r)) for r in ptypes_res.mappings().all()]

    pmethods_res = await session.execute(
        text("""
            SELECT id_payment_method, code, name, description, requires_nfse_profile
            FROM public.saas_payment_methods
            WHERE is_active = TRUE
            ORDER BY sort_order ASC, id_payment_method ASC
        """),
    )
    payment_methods = [SaasPaymentMethodOut(**dict(r)) for r in pmethods_res.mappings().all()]

    prof_res = await session.execute(
        text("SELECT * FROM public.saas_billing_profiles WHERE tenant_id = :tid"),
        {"tid": tenant.tenant_id},
    )
    prof_row = prof_res.mappings().first()
    billing_profile = SaasBillingProfileOut(**dict(prof_row)) if prof_row else None

    settings = get_settings()
    return SaasBillingOverviewOut(
        plans=plans,
        payment_types=payment_types,
        payment_methods=payment_methods,
        billing_profile=billing_profile,
        subscription=SaasSubscriptionOut(**sub),
        invoices=invoices,
        gateway_configured=bool(settings.ASAAS_API_KEY),
        schema_bootstrapped=True,
    )


@saas_billing_router.put(
    "/billing-profile",
    response_model=SaasBillingProfileOut,
    summary="Salva os dados fiscais do tomador para emissão de NFS-e (Pix, Boleto e Cartão)",
)
async def upsert_billing_profile(
    payload: SaasBillingProfileIn,
    session: DbSessionDep,
    tenant: AdminTenantDep,
) -> SaasBillingProfileOut:
    await ensure_saas_billing_schema(session)
    res = await session.execute(
        text("""
            INSERT INTO public.saas_billing_profiles (
                tenant_id, person_type, document_number, legal_name,
                municipal_registration, email_nfse, phone, cep,
                street, number, complement, neighborhood, city,
                ibge_city_code, state, updated_at
            )
            VALUES (
                :tid, :person_type, :document_number, :legal_name,
                :municipal_registration, :email_nfse, :phone, :cep,
                :street, :number, :complement, :neighborhood, :city,
                :ibge_city_code, :state, NOW()
            )
            ON CONFLICT (tenant_id) DO UPDATE SET
                person_type = EXCLUDED.person_type,
                document_number = EXCLUDED.document_number,
                legal_name = EXCLUDED.legal_name,
                municipal_registration = EXCLUDED.municipal_registration,
                email_nfse = EXCLUDED.email_nfse,
                phone = EXCLUDED.phone,
                cep = EXCLUDED.cep,
                street = EXCLUDED.street,
                number = EXCLUDED.number,
                complement = EXCLUDED.complement,
                neighborhood = EXCLUDED.neighborhood,
                city = EXCLUDED.city,
                ibge_city_code = EXCLUDED.ibge_city_code,
                state = EXCLUDED.state,
                updated_at = NOW()
            RETURNING *
        """),
        {"tid": tenant.tenant_id, **payload.model_dump()},
    )
    await session.commit()
    return SaasBillingProfileOut(**dict(res.mappings().one()))


@saas_billing_router.post(
    "/checkout",
    summary="Cria/atualiza assinatura no PostgreSQL, gera fatura real e integra com Asaas se configurado",
)
async def create_saas_checkout(
    payload: SaasCheckoutRequest,
    session: DbSessionDep,
    tenant: AdminTenantDep,
) -> dict:
    await ensure_saas_billing_schema(session)
    sub = await _ensure_tenant_subscription(session, tenant.tenant_id)
    sub = await _reconcile_subscription_expiration(session, sub)

    plan_res = await session.execute(
        text("""
            SELECT code, name, price_brl, max_active_surveys, max_interviews_month
            FROM public.saas_plans
            WHERE code = :code AND is_active = TRUE
        """),
        {"code": payload.plan_code.strip().lower()},
    )
    plan = plan_res.mappings().first()
    if not plan:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Plano não encontrado.")

    method_res = await session.execute(
        text("""
            SELECT code, requires_nfse_profile
            FROM public.saas_payment_methods
            WHERE code = :code AND is_active = TRUE
        """),
        {"code": payload.billing_type.strip().upper()},
    )
    method_row = method_res.mappings().first()
    if not method_row:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Forma de pagamento inválida.")

    ptype_res = await session.execute(
        text("""
            SELECT code FROM public.saas_payment_types
            WHERE code = :code AND is_active = TRUE
        """),
        {"code": payload.payment_type_code.strip().upper()},
    )
    if not ptype_res.scalar():
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Tipo de pagamento inválido.")

    prof_res = await session.execute(
        text("SELECT * FROM public.saas_billing_profiles WHERE tenant_id = :tid"),
        {"tid": tenant.tenant_id},
    )
    billing_profile = prof_res.mappings().first()
    if bool(method_row["requires_nfse_profile"]) and not billing_profile:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail="Preencha os Dados Fiscais para NFS-e (CPF/CNPJ, e-mail e endereço) antes de gerar a cobrança.",
        )

    settings = get_settings()
    payment_url: str | None = None
    external_sub_id: str | None = None
    external_customer_id: str | None = None
    mode = "database"
    due_date = (datetime.now(UTC) + timedelta(days=3)).date()

    if settings.ASAAS_API_KEY:
        headers = {
            "access_token": settings.ASAAS_API_KEY,
            "Content-Type": "application/json",
        }
        base_url = settings.ASAAS_API_URL.rstrip("/")
        async with httpx.AsyncClient(timeout=15.0) as client:
            cust_resp = await client.post(
                f"{base_url}/customers",
                headers=headers,
                json={
                    "name": f"Organizacao #{tenant.tenant_id}",
                    "externalReference": f"org:{tenant.tenant_id}",
                },
            )
            if cust_resp.status_code < 400:
                external_customer_id = cust_resp.json().get("id")
                sub_resp = await client.post(
                    f"{base_url}/subscriptions",
                    headers=headers,
                    json={
                        "customer": external_customer_id,
                        "billingType": payload.billing_type,
                        "value": float(plan["price_brl"]),
                        "nextDueDate": due_date.isoformat(),
                        "cycle": "MONTHLY",
                        "description": f"Assinatura SaaS — {plan['name']}",
                        "externalReference": f"org:{tenant.tenant_id}",
                    },
                )
                if sub_resp.status_code < 400:
                    sub_json = sub_resp.json()
                    external_sub_id = sub_json.get("id")
                    payment_url = sub_json.get("invoiceUrl") or sub_json.get("bankSlipUrl")
                    mode = "asaas"

    await session.execute(
        text("""
            UPDATE public.saas_subscriptions
            SET billing_type = :billing_type,
                external_customer_id = COALESCE(:ext_cust, external_customer_id),
                external_subscription_id = COALESCE(:ext_sub, external_subscription_id),
                updated_at = NOW()
            WHERE id_subscription = :id_sub
        """),
        {
            "billing_type": payload.billing_type,
            "ext_cust": external_customer_id,
            "ext_sub": external_sub_id,
            "id_sub": sub["id_subscription"],
        },
    )

    # Garante apenas 1 fatura pendente por tipo de plano (sem acumular duplicatas/canceladas):
    # se já existe uma fatura pendente para este mesmo plano, atualiza e reutiliza em vez de duplicar.
    existing_pending = (
        await session.execute(
            text("""
                SELECT id_invoice, invoice_number, status, nfse_status, amount_brl, due_date, payment_url
                FROM public.saas_invoices
                WHERE tenant_id = :tid AND plan_code = :plan_code AND status = 'pendente'
                ORDER BY created_at DESC
                LIMIT 1
            """),
            {"tid": tenant.tenant_id, "plan_code": plan["code"]},
        )
    ).mappings().first()

    if existing_pending:
        upd_inv = await session.execute(
            text("""
                UPDATE public.saas_invoices
                SET amount_brl = :amount,
                    billing_type = :billing_type,
                    payment_type_code = :payment_type_code,
                    nfse_status = :nfse_status,
                    due_date = :due_date,
                    payment_url = COALESCE(:payment_url, payment_url)
                WHERE id_invoice = :id_inv
                RETURNING id_invoice, invoice_number, status, nfse_status, amount_brl, due_date, payment_url
            """),
            {
                "id_inv": existing_pending["id_invoice"],
                "amount": plan["price_brl"],
                "billing_type": payload.billing_type.strip().upper(),
                "payment_type_code": payload.payment_type_code.strip().upper(),
                "nfse_status": "pronta_emissao" if billing_profile else "pendente_dados",
                "due_date": due_date,
                "payment_url": payment_url,
            },
        )
        invoice = dict(upd_inv.mappings().one())
        await session.commit()
        return {
            "status": "ok",
            "mode": mode,
            "plan_code": plan["code"],
            "invoice": {
                **invoice,
                "amount_brl": float(invoice["amount_brl"]),
                "due_date": invoice["due_date"].isoformat(),
            },
        }

    invoice_number = f"FAT-{datetime.now(UTC).strftime('%Y%m')}-{uuid.uuid4().hex[:6].upper()}"
    inv_res = await session.execute(
        text("""
            INSERT INTO public.saas_invoices (
                tenant_id, id_subscription, invoice_number, plan_code,
                amount_brl, billing_type, payment_type_code, status,
                nfse_status, due_date, payment_url
            )
            VALUES (
                :tid, :id_sub, :inv_num, :plan_code,
                :amount, :billing_type, :payment_type_code, 'pendente',
                :nfse_status, :due_date, :payment_url
            )
            RETURNING id_invoice, invoice_number, status, nfse_status, amount_brl, due_date, payment_url
        """),
        {
            "tid": tenant.tenant_id,
            "id_sub": sub["id_subscription"],
            "inv_num": invoice_number,
            "plan_code": plan["code"],
            "amount": plan["price_brl"],
            "billing_type": payload.billing_type.strip().upper(),
            "payment_type_code": payload.payment_type_code.strip().upper(),
            "nfse_status": "pronta_emissao" if billing_profile else "pendente_dados",
            "due_date": due_date,
            "payment_url": payment_url,
        },
    )
    invoice = dict(inv_res.mappings().one())

    await session.commit()

    return {
        "status": "ok",
        "mode": mode,
        "plan_code": plan["code"],
        "invoice": {
            **invoice,
            "amount_brl": float(invoice["amount_brl"]),
            "due_date": invoice["due_date"].isoformat(),
        },
    }


@saas_billing_router.put(
    "/plans/{plan_code}/price",
    response_model=SaasPlanOut,
    summary="Reajusta preço e limites de um plano SaaS no PostgreSQL (restrito a master/superadmin)",
)
async def update_saas_plan_price(
    plan_code: str,
    payload: SaasPlanPriceUpdateIn,
    session: DbSessionDep,
    _admin: SuperAdminDep,
) -> SaasPlanOut:
    await ensure_saas_billing_schema(session)
    res = await session.execute(
        text("""
            UPDATE public.saas_plans
            SET price_brl = :price_brl,
                name = COALESCE(:name, name),
                max_active_surveys = COALESCE(:max_surveys, max_active_surveys),
                max_interviews_month = COALESCE(:max_interviews, max_interviews_month)
            WHERE code = :code
            RETURNING id_plan, code, name, description, price_brl, billing_cycle,
                      max_active_surveys, max_interviews_month, features, is_popular
        """),
        {
            "code": plan_code.strip().lower(),
            "price_brl": round(float(payload.price_brl), 2),
            "name": payload.name.strip() if payload.name else None,
            "max_surveys": payload.max_active_surveys,
            "max_interviews": payload.max_interviews_month,
        },
    )
    row = res.mappings().first()
    if not row:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Plano não encontrado.")
    await session.commit()
    return SaasPlanOut(
        id_plan=row["id_plan"],
        code=row["code"],
        name=row["name"],
        description=row["description"],
        price_brl=float(row["price_brl"]),
        billing_cycle=row["billing_cycle"],
        max_active_surveys=row["max_active_surveys"],
        max_interviews_month=row["max_interviews_month"],
        features=list(row["features"] or []),
        is_popular=bool(row["is_popular"]),
    )


@saas_billing_router.post(
    "/cancel-subscription",
    summary="Cancela a assinatura ativa preservando o acesso até o fim do prazo pago (current_period_end)",
)
async def cancel_saas_subscription(
    session: DbSessionDep,
    tenant: AdminTenantDep,
) -> dict:
    await ensure_saas_billing_schema(session)
    sub = await _ensure_tenant_subscription(session, tenant.tenant_id)
    upd = await session.execute(
        text("""
            UPDATE public.saas_subscriptions
            SET status = 'cancelada', updated_at = NOW()
            WHERE id_subscription = :id_sub AND tenant_id = :tid
            RETURNING id_subscription, plan_code, status, current_period_end
        """),
        {"id_sub": sub["id_subscription"], "tid": tenant.tenant_id},
    )
    row = upd.mappings().first()
    await session.execute(
        text("""
            UPDATE public.saas_invoices
            SET status = 'cancelada'
            WHERE tenant_id = :tid AND status = 'pendente'
        """),
        {"tid": tenant.tenant_id},
    )
    await _sync_host_organization(
        session,
        tenant_id=tenant.tenant_id,
        status_assinatura="cancelada",
    )
    await session.commit()
    period_end = row["current_period_end"] if row else sub.get("current_period_end")
    return {
        "status": "ok",
        "subscription_status": "cancelada",
        "valid_until": period_end.isoformat() if isinstance(period_end, datetime) else str(period_end or ""),
    }


@saas_billing_router.post(
    "/invoices/{id_invoice}/confirm-payment",
    summary="Confirma pagamento de uma fatura pendente no PostgreSQL e ativa a assinatura (restrito a master/superadmin)",
)
async def confirm_invoice_payment(
    id_invoice: int,
    session: DbSessionDep,
    tenant: SuperAdminDep,
) -> dict:
    await ensure_saas_billing_schema(session)
    res = await session.execute(
        text("""
            UPDATE public.saas_invoices
            SET status = 'paga', paid_at = NOW()
            WHERE id_invoice = :id_inv AND tenant_id = :tid
            RETURNING id_invoice, invoice_number, plan_code, status, paid_at
        """),
        {"id_inv": id_invoice, "tid": tenant.tenant_id},
    )
    row = res.mappings().first()
    if not row:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Fatura não encontrada.")

    plan_res = await session.execute(
        text("""
            SELECT code, max_active_surveys, max_interviews_month
            FROM public.saas_plans
            WHERE code = :code
        """),
        {"code": row["plan_code"]},
    )
    plan = plan_res.mappings().first()

    await session.execute(
        text("""
            UPDATE public.saas_subscriptions
            SET plan_code = :plan_code,
                status = 'ativa',
                current_period_start = NOW(),
                current_period_end = NOW() + INTERVAL '30 days',
                updated_at = NOW()
            WHERE tenant_id = :tid
        """),
        {"plan_code": row["plan_code"], "tid": tenant.tenant_id},
    )
    await _sync_host_organization(
        session,
        tenant_id=tenant.tenant_id,
        plan_code=row["plan_code"],
        status_assinatura="ativa",
        max_surveys=int(plan["max_active_surveys"]) if plan else None,
        max_interviews=int(plan["max_interviews_month"]) if plan else None,
    )
    await session.commit()
    return {
        "status": "ok",
        "id_invoice": row["id_invoice"],
        "invoice_number": row["invoice_number"],
        "invoice_status": row["status"],
    }


@saas_billing_router.post(
    "/webhook/asaas",
    summary="Webhook Asaas para conciliação automática de faturas e status de assinatura",
)
async def saas_asaas_webhook(
    request: Request,
    session: DbSessionDep,
    asaas_access_token: str | None = Header(default=None, alias="asaas-access-token"),
) -> dict:
    await ensure_saas_billing_schema(session)
    settings = get_settings()
    if not settings.ASAAS_WEBHOOK_TOKEN:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Webhook Asaas não configurado.",
        )
    if not asaas_access_token or asaas_access_token != settings.ASAAS_WEBHOOK_TOKEN:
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
        inv_status = "paga"
    elif event in {"PAYMENT_OVERDUE", "SUBSCRIPTION_DELETED", "SUBSCRIPTION_INACTIVATED"}:
        new_status = "suspensa"
        inv_status = "vencida"
    else:
        return {"status": "ignored", "event": event}

    inv_upd = await session.execute(
        text("""
            UPDATE public.saas_invoices
            SET status = :inv_st,
                paid_at = CASE WHEN :inv_st = 'paga' THEN NOW() ELSE paid_at END
            WHERE id_invoice = (
                SELECT id_invoice FROM public.saas_invoices
                WHERE tenant_id = :tid
                ORDER BY created_at DESC LIMIT 1
            )
            RETURNING plan_code
        """),
        {"inv_st": inv_status, "tid": org_id},
    )
    inv_row = inv_upd.mappings().first()
    confirmed_plan_code = inv_row["plan_code"] if (inv_row and inv_status == "paga") else None

    if confirmed_plan_code:
        plan_res = await session.execute(
            text("""
                SELECT code, max_active_surveys, max_interviews_month
                FROM public.saas_plans
                WHERE code = :code
            """),
            {"code": confirmed_plan_code},
        )
        plan = plan_res.mappings().first()
        await session.execute(
            text("""
                UPDATE public.saas_subscriptions
                SET plan_code = :plan_code,
                    status = :st,
                    current_period_start = NOW(),
                    current_period_end = NOW() + INTERVAL '30 days',
                    updated_at = NOW()
                WHERE tenant_id = :tid
            """),
            {"plan_code": confirmed_plan_code, "st": new_status, "tid": org_id},
        )
        await _sync_host_organization(
            session,
            tenant_id=org_id,
            plan_code=confirmed_plan_code,
            status_assinatura=new_status,
            max_surveys=int(plan["max_active_surveys"]) if plan else None,
            max_interviews=int(plan["max_interviews_month"]) if plan else None,
        )
    else:
        await session.execute(
            text("""
                UPDATE public.saas_subscriptions
                SET status = :st, updated_at = NOW()
                WHERE tenant_id = :tid
            """),
            {"st": new_status, "tid": org_id},
        )
        await _sync_host_organization(session, tenant_id=org_id, status_assinatura=new_status)

    await session.commit()
    return {"status": "processed", "tenant_id": org_id, "subscription_status": new_status}
