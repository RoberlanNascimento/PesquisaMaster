"""Schemas Pydantic do módulo portável de Assinatura SaaS e Dados Fiscais (NFS-e)."""

from datetime import date, datetime
from typing import Literal

from pydantic import BaseModel, EmailStr, Field, field_validator


class SaasPaymentTypeOut(BaseModel):
    id_payment_type: int
    code: str
    name: str
    description: str | None = None
    installments_allowed: bool = False


class SaasPaymentMethodOut(BaseModel):
    id_payment_method: int
    code: str
    name: str
    description: str | None = None
    requires_nfse_profile: bool = True


class SaasBillingProfileIn(BaseModel):
    person_type: Literal["PF", "PJ"] = "PJ"
    document_number: str = Field(..., min_length=11, max_length=20)
    legal_name: str = Field(..., min_length=3, max_length=200)
    municipal_registration: str | None = Field(default=None, max_length=40)
    email_nfse: EmailStr
    phone: str | None = Field(default=None, max_length=30)
    cep: str = Field(..., min_length=8, max_length=12)
    street: str = Field(..., min_length=2, max_length=180)
    number: str = Field(..., min_length=1, max_length=20)
    complement: str | None = Field(default=None, max_length=80)
    neighborhood: str = Field(..., min_length=2, max_length=100)
    city: str = Field(..., min_length=2, max_length=100)
    ibge_city_code: str | None = Field(default=None, max_length=10)
    state: str = Field(..., min_length=2, max_length=2)

    @field_validator("document_number")
    @classmethod
    def validate_cpf_cnpj(cls, value: str) -> str:
        digits = "".join(ch for ch in value if ch.isdigit())
        if len(digits) not in {11, 14}:
            raise ValueError("Informe um CPF (11 dígitos) ou CNPJ (14 dígitos) válido para NFS-e.")
        return value.strip()

    @field_validator("state")
    @classmethod
    def normalize_uf(cls, value: str) -> str:
        return value.strip().upper()


class SaasBillingProfileOut(SaasBillingProfileIn):
    id_billing_profile: int
    tenant_id: int
    updated_at: datetime


class SaasPlanOut(BaseModel):
    id_plan: int
    code: str
    name: str
    description: str | None = None
    price_brl: float
    billing_cycle: str
    max_active_surveys: int
    max_interviews_month: int
    features: list[str] = Field(default_factory=list)
    is_popular: bool = False


class SaasSubscriptionOut(BaseModel):
    id_subscription: int
    tenant_id: int
    plan_code: str
    status: str
    billing_type: str
    gateway: str
    current_period_start: datetime
    current_period_end: datetime
    updated_at: datetime


class SaasInvoiceOut(BaseModel):
    id_invoice: int
    tenant_id: int
    invoice_number: str
    plan_code: str
    amount_brl: float
    billing_type: str
    payment_type_code: str = "RECORRENTE_MENSAL"
    status: str
    nfse_status: str = "pronta_emissao"
    nfse_number: str | None = None
    nfse_pdf_url: str | None = None
    due_date: date
    paid_at: datetime | None = None
    payment_url: str | None = None
    created_at: datetime


class SaasBillingOverviewOut(BaseModel):
    plans: list[SaasPlanOut]
    payment_types: list[SaasPaymentTypeOut]
    payment_methods: list[SaasPaymentMethodOut]
    billing_profile: SaasBillingProfileOut | None = None
    subscription: SaasSubscriptionOut
    invoices: list[SaasInvoiceOut]
    gateway_configured: bool
    schema_bootstrapped: bool = True


class SaasCheckoutRequest(BaseModel):
    plan_code: str = Field(..., min_length=2, max_length=40)
    billing_type: str = Field(default="PIX", min_length=2, max_length=40)
    payment_type_code: str = Field(default="RECORRENTE_MENSAL", min_length=2, max_length=40)


class SaasPlanPriceUpdateIn(BaseModel):
    price_brl: float = Field(..., gt=0, description="Novo preço mensal do plano em reais (BRL)")
    name: str | None = Field(default=None, min_length=2, max_length=120)
    max_active_surveys: int | None = Field(default=None, ge=1)
    max_interviews_month: int | None = Field(default=None, ge=100)
