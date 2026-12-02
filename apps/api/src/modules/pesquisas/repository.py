"""Repositório de acesso assíncrono aos dados da base PostgreSQL 'pesquisas'."""

import hashlib
import re
import time
from collections.abc import Sequence
from datetime import UTC, datetime
from typing import Any

from sqlalchemy import func, select, text
from sqlalchemy.ext.asyncio import AsyncSession

from src.modules.pesquisas.models import (
    AmostraDbModel,
    MunicipioDbModel,
    PesquisaDbModel,
    ProfissionalDbModel,
)
from src.modules.pesquisas.schemas import PesquisaCreate, PesquisaUpdate


class PesquisasRepository:
    """Operações CRUD e consultas no banco de dados pesquisas."""

    def __init__(self, session: AsyncSession) -> None:
        self.session = session

    async def list_pesquisas(
        self,
        search: str | None = None,
        limit: int = 50,
        offset: int = 0,
        tenant_id: int = 1,
    ) -> Sequence[PesquisaDbModel]:
        stmt = (
            select(PesquisaDbModel)
            .where(PesquisaDbModel.id_organizacao == tenant_id)
            .order_by(PesquisaDbModel.id_pesquisa.desc())
            .offset(offset)
            .limit(limit)
        )
        if search:
            stmt = stmt.where(PesquisaDbModel.nome.ilike(f"%{search}%"))
        res = await self.session.execute(stmt)
        return res.scalars().all()

    async def get_by_id(
        self, id_pesquisa: int, tenant_id: int = 1
    ) -> PesquisaDbModel | None:
        stmt = select(PesquisaDbModel).where(
            PesquisaDbModel.id_pesquisa == id_pesquisa,
            PesquisaDbModel.id_organizacao == tenant_id,
        )
        res = await self.session.execute(stmt)
        return res.scalar_one_or_none()

    async def create(
        self,
        payload: PesquisaCreate,
        tenant_id: int = 1,
        user_id: int | None = None,
    ) -> PesquisaDbModel:
        data = payload.model_dump()
        data["id_organizacao"] = tenant_id
        if user_id is not None:
            data["id_usuario"] = user_id
            data["id_usuario_criador"] = user_id
        elif data.get("id_usuario_criador") is None:
            data["id_usuario_criador"] = data.get("id_usuario") or 1
        model = PesquisaDbModel(**data)
        self.session.add(model)
        await self.session.commit()
        await self.session.refresh(model)
        return model

    async def update(
        self, id_pesquisa: int, payload: PesquisaUpdate, tenant_id: int = 1
    ) -> PesquisaDbModel | None:
        model = await self.get_by_id(id_pesquisa, tenant_id=tenant_id)
        if not model:
            return None
        data = payload.model_dump(exclude_unset=True)
        for k, v in data.items():
            setattr(model, k, v)
        await self.session.commit()
        await self.session.refresh(model)
        return model

    async def set_bloqueio(
        self,
        id_pesquisa: int,
        is_bloqueada: bool,
        motivo: str | None = None,
        tenant_id: int = 1,
        user_id: int | None = None,
    ) -> PesquisaDbModel | None:
        model = await self.get_by_id(id_pesquisa, tenant_id=tenant_id)
        if not model:
            return None
        model.is_bloqueada = is_bloqueada
        if motivo:
            model.motivo_fechamento = motivo
        if is_bloqueada:
            now_utc = datetime.now(UTC)
            model.fechada_em = now_utc
            if user_id is not None:
                model.fechada_por = user_id
            counts_res = await self.session.execute(
                text(
                    """
                    SELECT
                        (SELECT COUNT(*)::int FROM public.campo_questionarios_pessoas WHERE id_pesquisa = :pid AND id_organizacao = :tid) AS n_entrevistas,
                        (SELECT COUNT(*)::int FROM public.campo_respostas r
                         JOIN public.campo_questionarios_pessoas qp ON qp.id_questionario_pessoa = r.id_questionario_pessoa
                         WHERE qp.id_pesquisa = :pid AND qp.id_organizacao = :tid) AS n_respostas
                    """
                ),
                {"pid": id_pesquisa, "tid": tenant_id},
            )
            counts = counts_res.mappings().first() or {}
            canonical = (
                f"pesquisa:{model.id_pesquisa}|org:{tenant_id}|nome:{model.nome}|"
                f"inicio:{model.data_inicio}|fim:{model.data_fim}|mun:{model.id_municipio}|"
                f"amostra:{model.id_amostra}|tse:{model.numero_registro_tse or ''}|"
                f"entrevistas:{counts.get('n_entrevistas', 0)}|respostas:{counts.get('n_respostas', 0)}|"
                f"ts:{now_utc.isoformat()}"
            )
            model.hash_integridade = hashlib.sha256(canonical.encode("utf-8")).hexdigest()
        await self.session.commit()
        await self.session.refresh(model)
        return model

    async def clone_pesquisa(
        self,
        id_pesquisa: int,
        tenant_id: int = 1,
        user_id: int | None = None,
    ) -> PesquisaDbModel | None:
        src = await self.get_by_id(id_pesquisa, tenant_id=tenant_id)
        if not src:
            return None

        onda_match = re.search(r"\(Onda\s+(\d+)\)\s*$", src.nome, flags=re.IGNORECASE)
        if onda_match:
            next_onda = int(onda_match.group(1)) + 1
            cloned_name = re.sub(
                r"\(Onda\s+\d+\)\s*$", f"(Onda {next_onda})", src.nome, flags=re.IGNORECASE
            )
        else:
            cloned_name = f"{src.nome} (Onda 2)"

        new_model = PesquisaDbModel(
            nome=cloned_name[:255],
            data_inicio=src.data_inicio,
            data_fim=src.data_fim,
            status="processando",
            tse_status=None,
            numero_registro_tse=None,
            data_registro_tse=None,
            data_divulgacao=None,
            id_municipio=src.id_municipio,
            id_amostra=src.id_amostra,
            id_profissional=src.id_profissional,
            id_usuario=user_id or src.id_usuario,
            id_usuario_criador=user_id or src.id_usuario_criador or src.id_usuario,
            id_organizacao=tenant_id,
            is_bloqueada=False,
            hash_integridade=None,
            fechada_em=None,
            fechada_por=None,
            motivo_fechamento=None,
        )
        self.session.add(new_model)
        await self.session.flush()

        cenarios_res = await self.session.execute(
            text(
                """
                SELECT id_cenario, identificador, tipo_cenario, ativo
                FROM public.pesq_cenarios_pesquisa
                WHERE id_pesquisa = :pid AND id_organizacao = :tid
                ORDER BY id_cenario ASC
                """
            ),
            {"pid": id_pesquisa, "tid": tenant_id},
        )
        for cen in cenarios_res.mappings().all():
            new_cen_res = await self.session.execute(
                text(
                    """
                    INSERT INTO public.pesq_cenarios_pesquisa (id_pesquisa, identificador, tipo_cenario, ativo, id_organizacao)
                    VALUES (:new_pid, :identificador, :tipo_cenario, :ativo, :tid)
                    RETURNING id_cenario
                    """
                ),
                {
                    "new_pid": new_model.id_pesquisa,
                    "identificador": cen["identificador"],
                    "tipo_cenario": cen["tipo_cenario"],
                    "ativo": cen["ativo"],
                    "tid": tenant_id,
                },
            )
            new_id_cenario = int(new_cen_res.scalar_one())

            cands_res = await self.session.execute(
                text(
                    """
                    SELECT id_candidato_produto, ordem_apresentacao
                    FROM public.pesq_cenario_candidatos
                    WHERE id_cenario = :old_cid
                    ORDER BY ordem_apresentacao ASC
                    """
                ),
                {"old_cid": cen["id_cenario"]},
            )
            for cand in cands_res.mappings().all():
                await self.session.execute(
                    text(
                        """
                        INSERT INTO public.pesq_cenario_candidatos (id_cenario, id_candidato_produto, ordem_apresentacao, id_organizacao)
                        VALUES (:new_cid, :id_cand, :ordem, :tid)
                        """
                    ),
                    {
                        "new_cid": new_id_cenario,
                        "id_cand": cand["id_candidato_produto"],
                        "ordem": cand["ordem_apresentacao"],
                        "tid": tenant_id,
                    },
                )

        await self.session.commit()
        await self.session.refresh(new_model)
        return new_model

    async def list_municipios(self) -> Sequence[MunicipioDbModel]:
        stmt = select(MunicipioDbModel).order_by(MunicipioDbModel.nome.asc()).limit(100)
        res = await self.session.execute(stmt)
        return res.scalars().all()

    async def list_amostras(self, tenant_id: int = 1) -> Sequence[AmostraDbModel]:
        stmt = (
            select(AmostraDbModel)
            .where(AmostraDbModel.id_organizacao == tenant_id)
            .order_by(AmostraDbModel.descricao.asc())
            .limit(100)
        )
        res = await self.session.execute(stmt)
        return res.scalars().all()

    async def list_profissionais(self, tenant_id: int = 1) -> Sequence[ProfissionalDbModel]:
        stmt = (
            select(ProfissionalDbModel)
            .where(ProfissionalDbModel.id_organizacao == tenant_id)
            .order_by(ProfissionalDbModel.nome.asc())
            .limit(100)
        )
        res = await self.session.execute(stmt)
        return res.scalars().all()

    async def get_db_health(self) -> dict[str, Any]:
        t0 = time.perf_counter()
        ver_res = await self.session.execute(text("SELECT version();"))
        ver = ver_res.scalar() or "Unknown"

        count_p = await self.session.execute(select(func.count(PesquisaDbModel.id_pesquisa)))
        count_m = await self.session.execute(select(func.count(MunicipioDbModel.id_municipio)))
        count_a = await self.session.execute(select(func.count(AmostraDbModel.id_amostra)))
        latency = (time.perf_counter() - t0) * 1000

        return {
            "status": "connected",
            "database": "pesquisas",
            "host": "localhost:5432",
            "server_version": str(ver).split(",")[0],
            "total_pesquisas": count_p.scalar() or 0,
            "total_municipios": count_m.scalar() or 0,
            "total_amostras": count_a.scalar() or 0,
            "latency_ms": round(latency, 2),
        }
