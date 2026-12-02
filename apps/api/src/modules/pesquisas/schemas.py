"""Schemas Pydantic para validação e serialização do banco 'pesquisas'."""

from datetime import date
from decimal import Decimal

from pydantic import BaseModel, ConfigDict, Field, model_validator


class MunicipioOut(BaseModel):
    id_municipio: int
    nome: str
    estado: str
    codigo_ibge: int

    model_config = ConfigDict(from_attributes=True)


class AmostraOut(BaseModel):
    id_amostra: int
    descricao: str
    tamanho_amostral: int
    margem_erro: Decimal
    nivel_confianca: Decimal

    model_config = ConfigDict(from_attributes=True)


class ProfissionalOut(BaseModel):
    id_profissional: int
    nome: str
    registro_profissional: str | None = None

    model_config = ConfigDict(from_attributes=True)


class UsuarioOut(BaseModel):
    id_usuario: int
    nome: str
    email: str

    model_config = ConfigDict(from_attributes=True)


class PesquisaOut(BaseModel):
    id_pesquisa: int
    nome: str
    data_inicio: date
    data_fim: date
    status: str
    tse_status: str | None = None
    numero_registro_tse: str | None = None
    data_registro_tse: date | None = None
    data_divulgacao: date | None = None
    is_bloqueada: bool = False
    hash_integridade: str | None = None
    motivo_fechamento: str | None = None
    municipio: MunicipioOut | None = None
    amostra: AmostraOut | None = None
    profissional: ProfissionalOut | None = None
    usuario: UsuarioOut | None = None
    id_usuario_criador: int | None = None
    usuario_criador_nome: str | None = None

    model_config = ConfigDict(from_attributes=True)


class PesquisaCreate(BaseModel):
    nome: str = Field(..., min_length=3, max_length=255)
    data_inicio: date
    data_fim: date
    tse_status: str | None = None
    numero_registro_tse: str | None = None
    data_registro_tse: date | None = None
    data_divulgacao: date | None = None
    id_municipio: int
    id_amostra: int
    id_profissional: int
    id_usuario: int = 1
    id_usuario_criador: int | None = None
    status: str = "processando"

    @model_validator(mode="after")
    def _validate_dates(self) -> "PesquisaCreate":
        if self.data_fim < self.data_inicio:
            raise ValueError("data_fim não pode ser anterior a data_inicio.")
        if self.data_registro_tse and self.data_divulgacao:
            if (self.data_divulgacao - self.data_registro_tse).days < 5:
                raise ValueError(
                    "A data de divulgação deve respeitar o prazo legal mínimo de 5 dias após o registro no TSE."
                )
        return self


class PesquisaUpdate(BaseModel):
    nome: str | None = None
    data_inicio: date | None = None
    data_fim: date | None = None
    tse_status: str | None = None
    numero_registro_tse: str | None = None
    data_registro_tse: date | None = None
    data_divulgacao: date | None = None
    id_municipio: int | None = None
    id_amostra: int | None = None
    id_profissional: int | None = None
    status: str | None = None

    @model_validator(mode="after")
    def _validate_dates(self) -> "PesquisaUpdate":
        if self.data_inicio and self.data_fim and self.data_fim < self.data_inicio:
            raise ValueError("data_fim não pode ser anterior a data_inicio.")
        if self.data_registro_tse and self.data_divulgacao:
            if (self.data_divulgacao - self.data_registro_tse).days < 5:
                raise ValueError(
                    "A data de divulgação deve respeitar o prazo legal mínimo de 5 dias após o registro no TSE."
                )
        return self


class DbHealthOut(BaseModel):
    status: str
    database: str
    host: str
    server_version: str
    total_pesquisas: int
    total_municipios: int
    total_amostras: int
    latency_ms: float
