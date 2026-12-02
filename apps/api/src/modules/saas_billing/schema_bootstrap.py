"""Auto-bootstrap idempotente das tabelas PostgreSQL do módulo SaaS Billing.

Se este módulo for adicionado a qualquer aplicação cujo banco ainda não possua
as tabelas `saas_plans`, `saas_subscriptions` e `saas_invoices`, o bootstrap
cria toda a estrutura automaticamente e faz o seed inicial dos planos.
"""

import json

from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession

_schema_initialized = False

DEFAULT_PLANS = [
    {
        "code": "starter",
        "name": "Starter Municipal",
        "description": "Ideal para campanhas municipais e institutos em início de operação.",
        "price_brl": 890.00,
        "billing_cycle": "MONTHLY",
        "max_active_surveys": 3,
        "max_interviews_month": 2500,
        "features": [
            "Até 3 pesquisas ativas simultâneas",
            "Até 2.500 entrevistas/mês",
            "Coleta PWA Offline (IndexedDB)",
            "Exportação CSV/Excel",
        ],
        "is_popular": False,
        "sort_order": 1,
    },
    {
        "code": "pro",
        "name": "Profissional Estadual",
        "description": "Para institutos com operações estaduais, raking IPF e auditoria TSE.",
        "price_brl": 2490.00,
        "billing_cycle": "MONTHLY",
        "max_active_surveys": 10,
        "max_interviews_month": 10000,
        "features": [
            "Até 10 pesquisas ativas simultâneas",
            "Até 10.000 entrevistas/mês",
            "Ponderação Raking (IPF) & Auditoria GPS",
            "Clone de ondas & Relatórios executivos",
        ],
        "is_popular": True,
        "sort_order": 2,
    },
    {
        "code": "enterprise",
        "name": "Enterprise Nacional TSE",
        "description": "Operação de larga escala multi-equipe com SLA dedicado e API completa.",
        "price_brl": 5990.00,
        "billing_cycle": "MONTHLY",
        "max_active_surveys": 100,
        "max_interviews_month": 100000,
        "features": [
            "Até 100 pesquisas ativas simultâneas",
            "Até 100.000 entrevistas/mês",
            "White-label completo (Logo & Branding)",
            "Suporte prioritário & Conformidade LGPD",
        ],
        "is_popular": False,
        "sort_order": 3,
    },
]

DEFAULT_PAYMENT_TYPES = [
    {
        "code": "RECORRENTE_MENSAL",
        "name": "Assinatura Recorrente Mensal",
        "description": "Cobrança automática mensal com renovação contínua.",
        "installments_allowed": False,
        "sort_order": 1,
    },
    {
        "code": "RECORRENTE_ANUAL",
        "name": "Assinatura Recorrente Anual",
        "description": "Cobrança anual com faturamento consolidado.",
        "installments_allowed": True,
        "sort_order": 2,
    },
    {
        "code": "AVISTA",
        "name": "Pagamento Avulso (À Vista)",
        "description": "Liquidação imediata de fatura única sem recorrência.",
        "installments_allowed": False,
        "sort_order": 3,
    },
    {
        "code": "PARCELADO",
        "name": "Pagamento Parcelado",
        "description": "Parcelamento em cartão de crédito conforme política comercial.",
        "installments_allowed": True,
        "sort_order": 4,
    },
]

DEFAULT_PAYMENT_METHODS = [
    {
        "code": "PIX",
        "name": "Pix (Aprovação Imediata)",
        "description": "Transferência instantânea via QR Code / Copia e Cola com emissão de NFS-e.",
        "requires_nfse_profile": True,
        "sort_order": 1,
    },
    {
        "code": "BOLETO",
        "name": "Boleto Bancário",
        "description": "Compensação bancária em até 2 dias úteis com emissão de NFS-e.",
        "requires_nfse_profile": True,
        "sort_order": 2,
    },
    {
        "code": "CREDIT_CARD",
        "name": "Cartão de Crédito",
        "description": "Cobrança imediata ou recorrente no cartão com emissão de NFS-e.",
        "requires_nfse_profile": True,
        "sort_order": 3,
    },
    {
        "code": "TRANSFERENCIA",
        "name": "Transferência Bancária (TED)",
        "description": "Transferência direta para conta corporativa com conciliação e NFS-e.",
        "requires_nfse_profile": True,
        "sort_order": 4,
    },
]

DDL_STATEMENTS = [
    """
    CREATE TABLE IF NOT EXISTS public.saas_payment_types (
        id_payment_type SERIAL PRIMARY KEY,
        code VARCHAR(40) UNIQUE NOT NULL,
        name VARCHAR(120) NOT NULL,
        description TEXT,
        installments_allowed BOOLEAN NOT NULL DEFAULT FALSE,
        is_active BOOLEAN NOT NULL DEFAULT TRUE,
        sort_order SMALLINT NOT NULL DEFAULT 0
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS public.saas_payment_methods (
        id_payment_method SERIAL PRIMARY KEY,
        code VARCHAR(40) UNIQUE NOT NULL,
        name VARCHAR(120) NOT NULL,
        description TEXT,
        requires_nfse_profile BOOLEAN NOT NULL DEFAULT TRUE,
        is_active BOOLEAN NOT NULL DEFAULT TRUE,
        sort_order SMALLINT NOT NULL DEFAULT 0
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS public.saas_billing_profiles (
        id_billing_profile SERIAL PRIMARY KEY,
        tenant_id INTEGER UNIQUE NOT NULL,
        person_type VARCHAR(2) NOT NULL DEFAULT 'PJ',
        document_number VARCHAR(20) NOT NULL,
        legal_name VARCHAR(200) NOT NULL,
        municipal_registration VARCHAR(40),
        email_nfse VARCHAR(160) NOT NULL,
        phone VARCHAR(30),
        cep VARCHAR(12) NOT NULL,
        street VARCHAR(180) NOT NULL,
        number VARCHAR(20) NOT NULL,
        complement VARCHAR(80),
        neighborhood VARCHAR(100) NOT NULL,
        city VARCHAR(100) NOT NULL,
        ibge_city_code VARCHAR(10),
        state VARCHAR(2) NOT NULL,
        updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS public.saas_plans (
        id_plan SERIAL PRIMARY KEY,
        code VARCHAR(40) UNIQUE NOT NULL,
        name VARCHAR(120) NOT NULL,
        description TEXT,
        price_brl NUMERIC(12, 2) NOT NULL,
        billing_cycle VARCHAR(20) NOT NULL DEFAULT 'MONTHLY',
        max_active_surveys INTEGER NOT NULL DEFAULT 3,
        max_interviews_month INTEGER NOT NULL DEFAULT 2500,
        features JSONB NOT NULL DEFAULT '[]'::jsonb,
        is_popular BOOLEAN NOT NULL DEFAULT FALSE,
        is_active BOOLEAN NOT NULL DEFAULT TRUE,
        sort_order SMALLINT NOT NULL DEFAULT 0,
        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS public.saas_subscriptions (
        id_subscription SERIAL PRIMARY KEY,
        tenant_id INTEGER UNIQUE NOT NULL,
        plan_code VARCHAR(40) NOT NULL REFERENCES public.saas_plans(code),
        status VARCHAR(30) NOT NULL DEFAULT 'ativa',
        billing_type VARCHAR(20) NOT NULL DEFAULT 'PIX',
        gateway VARCHAR(30) NOT NULL DEFAULT 'asaas',
        external_customer_id VARCHAR(120),
        external_subscription_id VARCHAR(120),
        current_period_start TIMESTAMPTZ NOT NULL DEFAULT NOW(),
        current_period_end TIMESTAMPTZ NOT NULL DEFAULT (NOW() + INTERVAL '30 days'),
        updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS public.saas_invoices (
        id_invoice SERIAL PRIMARY KEY,
        tenant_id INTEGER NOT NULL,
        id_subscription INTEGER REFERENCES public.saas_subscriptions(id_subscription) ON DELETE SET NULL,
        invoice_number VARCHAR(60) UNIQUE NOT NULL,
        plan_code VARCHAR(40) NOT NULL,
        amount_brl NUMERIC(12, 2) NOT NULL,
        billing_type VARCHAR(20) NOT NULL DEFAULT 'PIX',
        status VARCHAR(30) NOT NULL DEFAULT 'pendente',
        due_date DATE NOT NULL,
        paid_at TIMESTAMPTZ,
        payment_url TEXT,
        external_payment_id VARCHAR(120),
        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
    )
    """,
    "CREATE INDEX IF NOT EXISTS idx_saas_invoices_tenant ON public.saas_invoices (tenant_id, created_at DESC)",
    "ALTER TABLE public.saas_invoices ADD COLUMN IF NOT EXISTS payment_type_code VARCHAR(40) NOT NULL DEFAULT 'RECORRENTE_MENSAL'",
    "ALTER TABLE public.saas_invoices ADD COLUMN IF NOT EXISTS nfse_status VARCHAR(30) NOT NULL DEFAULT 'pronta_emissao'",
    "ALTER TABLE public.saas_invoices ADD COLUMN IF NOT EXISTS nfse_number VARCHAR(40)",
    "ALTER TABLE public.saas_invoices ADD COLUMN IF NOT EXISTS nfse_pdf_url TEXT",
]


async def ensure_saas_billing_schema(session: AsyncSession) -> None:
    """Cria as tabelas de billing SaaS e faz o seed inicial caso não existam."""
    global _schema_initialized
    if _schema_initialized:
        return

    for stmt in DDL_STATEMENTS:
        await session.execute(text(stmt))

    for ptype in DEFAULT_PAYMENT_TYPES:
        await session.execute(
            text("""
                INSERT INTO public.saas_payment_types (
                    code, name, description, installments_allowed, is_active, sort_order
                )
                VALUES (:code, :name, :description, :installments_allowed, TRUE, :sort_order)
                ON CONFLICT (code) DO NOTHING
            """),
            ptype,
        )

    for pmethod in DEFAULT_PAYMENT_METHODS:
        await session.execute(
            text("""
                INSERT INTO public.saas_payment_methods (
                    code, name, description, requires_nfse_profile, is_active, sort_order
                )
                VALUES (:code, :name, :description, :requires_nfse_profile, TRUE, :sort_order)
                ON CONFLICT (code) DO NOTHING
            """),
            pmethod,
        )

    for plan in DEFAULT_PLANS:
        await session.execute(
            text("""
                INSERT INTO public.saas_plans (
                    code, name, description, price_brl, billing_cycle,
                    max_active_surveys, max_interviews_month, features,
                    is_popular, is_active, sort_order
                )
                VALUES (
                    :code, :name, :description, :price_brl, :billing_cycle,
                    :max_active_surveys, :max_interviews_month, CAST(:features AS JSONB),
                    :is_popular, TRUE, :sort_order
                )
                ON CONFLICT (code) DO NOTHING
            """),
            {
                **plan,
                "features": json.dumps(plan["features"], ensure_ascii=False),
            },
        )

    await session.commit()
    _schema_initialized = True
