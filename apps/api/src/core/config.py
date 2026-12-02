"""Configurações globais da aplicação validadas via Pydantic Settings."""

from functools import lru_cache
from typing import Literal

from pydantic import Field, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict

_DEFAULT_JWT_SECRET = "dev-only-secret-key-change-in-production-at-least-32-chars"
_DEFAULT_HMAC_SECRET = "dev-only-hmac-field-secret-change-in-production-32-chars"


class Settings(BaseSettings):
    """Variáveis de ambiente e parâmetros operacionais da API."""

    model_config = SettingsConfigDict(
        env_file=("../../.env", ".env"),
        env_file_encoding="utf-8",
        extra="ignore",
        case_sensitive=False,
    )

    app_name: str = "PesquisaMaster API"
    app_version: str = "0.1.0"
    environment: Literal["development", "staging", "production", "test"] = "development"
    ENV: str = "development"
    PUBLIC_API_URL: str = "http://127.0.0.1:8000"
    cors_origins: str = "http://localhost:5173,http://127.0.0.1:5173,http://localhost:3000"
    debug: bool = False
    api_v1_prefix: str = "/api/v1"

    database_url: str = Field(
        default="postgresql+asyncpg://postgres:123456@localhost:5432/pesquisas"
    )
    redis_url: str = Field(default="redis://localhost:6379/0")

    jwt_secret_key: str = Field(
        default=_DEFAULT_JWT_SECRET,
        min_length=32,
    )
    jwt_algorithm: str = "HS256"
    jwt_access_token_expire_minutes: int = 30
    hmac_field_secret: str = Field(
        default=_DEFAULT_HMAC_SECRET,
        min_length=32,
    )

    # Google Cloud Storage (GCS)
    gcs_project_id: str | None = "Pesquisas"
    gcs_bucket_name: str | None = "pesquisas_candidatos"
    gcs_credentials_path: str | None = None
    google_application_credentials: str | None = None
    gcs_signed_url_expiration_minutes: int = 60

    # Asaas SaaS Billing Gateway
    ASAAS_API_KEY: str | None = None
    ASAAS_API_URL: str = "https://sandbox.asaas.com/api/v3"
    ASAAS_WEBHOOK_TOKEN: str | None = None

    @model_validator(mode="after")
    def validate_production_secrets(self) -> "Settings":
        """Impede inicialização em produção com segredos padrão de desenvolvimento."""
        is_prod = self.environment == "production" or self.ENV.strip().lower() == "production"
        if is_prod:
            if self.jwt_secret_key == _DEFAULT_JWT_SECRET:
                raise ValueError(
                    "jwt_secret_key não pode usar o valor padrão de desenvolvimento em produção."
                )
            if self.hmac_field_secret == _DEFAULT_HMAC_SECRET:
                raise ValueError(
                    "hmac_field_secret não pode usar o valor padrão de desenvolvimento em produção."
                )
        return self


@lru_cache
def get_settings() -> Settings:
    """Retorna instância singleton das configurações da aplicação."""
    return Settings()
