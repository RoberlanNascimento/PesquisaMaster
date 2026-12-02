"""Módulo portável de Assinatura e Faturamento SaaS (plug-and-play para qualquer app FastAPI + PostgreSQL)."""

from .router import saas_billing_router
from .schema_bootstrap import ensure_saas_billing_schema

__all__ = ["saas_billing_router", "ensure_saas_billing_schema"]
