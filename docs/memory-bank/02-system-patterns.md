# 02. System Patterns (Arquitetura e Padrões Técnicos)

## 1. Fluxo de Requisição (Backend)
`HTTP Request` → `CorrelationID & Auth Middleware` → `Router (DTO In)` → `Service (Unit of Work / RBAC / Business Rules)` → `Repository (SQLAlchemy Async)` → `PostgreSQL` → `Router (DTO Out)`.

## 2. Padrão de Paginação e Resposta de Coleções
Nenhum endpoint de listagem (`GET`) pode retornar listas abertas. Aceite parâmetros de consulta `limit` (padrão `20`, máximo `100`) e `offset` (padrão `0`) — ou `page`/`page_size` equivalentes — retornando sempre o envelope padronizado:
```json
{
  "items": [],
  "total": 0,
  "limit": 20,
  "offset": 0,
  "page": 1,
  "page_size": 20,
  "has_next": false
}
```

## 3. Padrão de Erros (RFC 7807 — Problem Details)
Toda exceção de domínio (`DomainError`) ou falha de validação deve retornar HTTP Status apropriado com payload:
```json
{
  "type": "https://pesquisamaster.local/errors/domain-error",
  "title": "Erro de Regra de Negócio",
  "status": 422,
  "detail": "Descrição clara da violação.",
  "instance": "/api/v1/recurso",
  "correlation_id": "00000000-0000-0000-0000-000000000000"
}
```

## 4. Parâmetros Obrigatórios de Arquitetura (Multi-Tenant, RBAC, Campo, Billing e Relatórios)
Estes invariantes são obrigatórios em qualquer nova rota, tela ou refatoração:

1. **Isolamento Multi-Tenant Estrito:**
   - Todo endpoint de negócio DEVE depender de `get_current_user` / `get_tenant_context` (sem fallback silencioso para `tenant_id=1`).
   - Toda consulta, alteração ou exclusão em tabelas multi-tenant (`pesq_*`, `form_*`, `campo_*`, `sys_*`, `saas_*`) DEVE filtrar explicitamente por `id_organizacao = :tid` e retornar `404` quando o recurso não pertencer ao tenant.
   - Evolução obrigatória (P1): ativar `get_tenant_db_session` (RLS PostgreSQL via `app.current_tenant_id`) em todas as rotas de `pesquisas/*`.
2. **RBAC Estrito por Cargo:**
   - Permissões administrativas (`PUT /rbac/*`, `POST /invoices/{id}/confirm-payment`, gestão de tenants) devem exigir `require_roles("master", "superadmin")` exclusivamente pelo campo `cargo` (nunca por substring no e-mail).
   - Operações sensíveis de pesquisa (`PATCH /bloqueio`, `PATCH /sessoes/{id}/auditoria`, `DELETE /usuarios/{id}`) devem exigir `require_roles(...)` compatível.
3. **Integridade de Amostragem, Formulários e Campo:**
   - `percentual_meta` em `pesq_amostras_cotas` representa o percentual da célula sobre `tamanho_amostral` (`soma = 100%` por dimensão), nunca o percentual bruto repetido por bairro.
   - Após a 1ª entrevista coletada ou lacre (`is_bloqueada = true`), alterações estruturais destrutivas no formulário/pesquisa devem ser bloqueadas (`409 Conflict`).
   - Novas entrevistas entram sempre com `status_auditoria = 'pendente'`, exigem `client_uuid` (idempotência) e **nunca** executam DDL (`ALTER TABLE`) em rotas quentes de coleta.
   - Reprovação/expurgo na homologação deve ajustar `quantidade_coletada` nas cotas correspondentes.
4. **Faturamento SaaS (Billing, Ciclo de Vida, Webhooks & Console Master):**
   - **Plano único e não cumulativo:** `saas_subscriptions` impõe `tenant_id UNIQUE`; `POST /checkout` reutiliza/atualiza eventual fatura `pendente` do mesmo `(tenant_id, plan_code)` (no máximo 1 fatura pendente por plano) e **nunca** ativa/troca o plano antes da confirmação de pagamento.
   - **Cancelamento e Vencimento:** `POST /cancel-subscription` marca `status = 'cancelada'` preservando `current_period_end` (acesso mantido até o fim do prazo pago); assinaturas não-`CREDIT_CARD` vencem automaticamente após `current_period_end` (`status = 'vencida'`).
   - **Trava de Criação de Pesquisas:** `POST /api/v1/pesquisas` bloqueia com `403 Forbidden` quando o tenant não possui assinatura ou está com plano vencido/suspenso/inativo (ou cancelado com prazo pago expirado).
   - **Webhooks e Console Master:** `POST .../webhook/asaas` exige `ASAAS_WEBHOOK_TOKEN` (`503`/`401`); o backend expõe o Console Master interativo em `/admin` e `/admin/saas-billing` (`admin_router.py`, restrito a `master`/`superadmin`) para reajuste de preços (`PUT /plans/{code}/price`), gestão global de assinaturas/faturas e bloqueio/desbloqueio de usuários (`PATCH /admin/users/{id}/access` com revogação imediata de refresh tokens).
5. **Origem 100% Banco de Dados & URLs de Ambiente:**
   - Relatórios e painéis comerciais devem consumir estritamente dados do PostgreSQL (sem dados mockados expostos no menu comercial) e unificar ponderação Raking (`peso_amostral`) entre Tabulação TSE, Dashboard e Relatório do Cliente.
   - Proibido hardcode de `http://127.0.0.1:8000` em código de produção: usar `API_BASE_URL` (`apps/web/src/lib/apiBase.ts`) no frontend e `PUBLIC_API_URL` no backend.
