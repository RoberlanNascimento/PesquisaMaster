# 04. Active Context (Estado Atual de Trabalho)

## 1. Foco da Sessão Atual
- **Módulo Ativo:** `Camada de Interface Corporativa & Hierarquia Territorial Completa (Pilar 6)`
- **Objetivo Imediato:** Consistência e alinhamento integral entre Backend (`apps/api/`), Frontend (`apps/web/`) e documentação de governança (`docs/memory-bank/` e `.clinerules`/`CLAUDE.md`), garantindo 100% de conformidade com `07-design.md`, limites de modularidade ($\le 250$ linhas por arquivo) e testes automatizados.

## 2. Últimas Alterações Realizadas
- **Pilar 6 (`01-project-brief.md`) — Hierarquia Territorial & 5 Telas Exclusivas de CRUD (`regions`):**
  - **Menu `⚙️ Configurações` (`SidebarNavItems.ts`, `SidebarNav.tsx`, `AppShellNavItems.ts`, `AppShellSidebar.tsx`, `store.ts`, `App.tsx`):**
    - Contém os itens **`Planejamento Amostral`** (`/plano-amostral`) e **`Regiões`**, que aninha os 5 subitens com telas exclusivas de CRUD:
      1. **`🌎 País`** (`/regioes/pais` — `CountriesCrudScreen.tsx`): Configurado por padrão com o **Brasil (`BR` — TSE)**;
      2. **`🏛️ Estados`** (`/regioes/estados` — `StatesCrudScreen.tsx`): CRUD exclusivo de UFs com combobox de País (padrão Brasil);
      3. **`🏙️ Municípios`** (`/regioes/municipios` — `MunicipalitiesCrudScreen.tsx` & `MunicipalityDrawerForm.tsx`): CRUD exclusivo de Municípios com comboboxes em cascata (**País $\rightarrow$ Estado/UF**);
      4. **`🗺️ Regiões`** (`/regioes-municipais` — `MunicipalRegionsFeature.tsx` & `RegionDrawerForm.tsx`): CRUD exclusivo de Regiões Municipais com comboboxes em cascata (**País $\rightarrow$ Estado/UF $\rightarrow$ Município**);
      5. **`🏘️ Bairros`** (`/regioes/bairros` — `NeighborhoodsCrudScreen.tsx` & `TerritorialCrudDrawers.tsx`): CRUD exclusivo de Bairros com 4 comboboxes em cascata (**País $\rightarrow$ Estado/UF $\rightarrow$ Município $\rightarrow$ Região Municipal**).
  - **Estado Reativo Compartilhado (`regionsStore.ts`):** Store Zustand (`useTerritorialStore`) mantendo País padrão (`Brasil`), Estados, Municípios, Regiões e Bairros sincronizados entre todas as 5 telas.
  - **Backend FastAPI (`apps/api/src/modules/regions/`):** Modelos SQLAlchemy 2.0 (`CountryModel`, `StateModel`, `MunicipalityModel`, `MunicipalRegionModel`, `NeighborhoodModel`), schemas (`schemas.py`, `schemas_hierarchy.py`), repositórios (`repository.py`, `repository_hierarchy.py`), serviços (`service.py`, `service_hierarchy.py`) e rotas REST completas (`router.py`, `router_hierarchy.py`) registradas em `main.py` com precisão `NUMERIC(19, 4)` / `Decimal` e auditoria SHA-256.
- **Página Padrão (`StandardPageTemplate`) e Design System Nocturne Editorial (`06-ui-design-system.md` & `07-design.md`):**
  - `docs/memory-bank/06-ui-design-system.md` e `07-design.md`: Documentos mestres do sistema de design **Nocturne Editorial** com suporte completo aos esquemas **Escuro (`dark` — `#131313` $\rightarrow$ `#202020`)**, **Claro (`light` — `#f8f9fa` $\rightarrow$ `#ffffff`)** e **Sistema (`system` — `prefers-color-scheme`)**, preservando primário `#8ab4f8`, sucesso `#81c995`/`#a8dab5`, amarelo pastel `#fde293`/`#3b2e08` para alertas e botões `✏️ Editar`, erro `#f28b82` e fonte `Roboto Flex`.
  - `src/lib/themePalettes.ts`, `src/lib/designTokens.ts` e `src/nocturne-theme.css`: Tokens tipados (`NOCTURNE_TOKENS`, `NOCTURNE_BUTTON_STYLES`, `THEME_PALETTES`) e folha de estilo global reativa a `:root[data-theme="dark"]` e `:root[data-theme="light"]`.
  - `src/components/ui/ThemeModeSwitcher.tsx` e `src/components/ui/DesignSchemeShowcasePanel.tsx`: Seletor interativo de tema (**🌙 Escuro**, **☀️ Claro**, **💻 Sistema**) e painel comparativo de amostras cromáticas integrados à `<SidebarNav>` (`top: 0`, com região de topo contendo apenas logo `PM`, nome da empresa `PesquisaMaster` e botão de lupa de pesquisa `🔍`) e `<AppShellLayout>`.
  - `src/components/layout/StandardPageTemplate.tsx`: Template padrão enxuto que envolve todas as rotas em `App.tsx` e `AppShellLayout.tsx` na área central à direita da `<SidebarNav />`, sem navbar superior nem cabeçalho interno redundante.
- **Etapas 1 a 7 da Esteira Operacional (`mapa-sequencia-saas-relatorio.md`):**
  - **Etapa 1 (Módulo Comercial SaaS & Clientes):** `ClientSubscriptionSubscreen.tsx`, `ClientCompanyRegistrationFeature.tsx` e módulo backend `apps/api/src/modules/clients/` (`/api/v1/clients` e `/api/v1/saas/plans`).
  - **Etapa 2 a 7:** Anexo do Espelho PesqEle TSE em PDF, Editor Visual de Lógica de Salto Branching If/Else, Carga Dinâmica de Questionário e Captura Automática de GPS no PWA (`ResearcherPwaFeature.tsx`), Auditoria de Áudio e Assinatura Digital ECDSA (`PackageInspectionDrawer.tsx`), Exportador de Matriz de Contingência XLSX (`TseTabulationFeature.tsx`) e Dossiê Executivo em PDF (`IntegratedOverviewFeature.tsx` & `OverviewCharts.tsx` com gráficos verticais 1 por linha).
- **Mapa Completo de Telas Corporativas Integradas:**
  - **TELA 0 (`/overview`):** Dashboard Executivo & Síntese da Última Pesquisa (`IntegratedOverviewFeature.tsx` & `OverviewCharts.tsx`).
  - **TELA 1 (`/pesquisas`):** Gestão de Pesquisas Eleitorais e Registro TSE (`SurveysManagementFeature.tsx` & `SurveyDrawerForm.tsx` conectado às amostras reais do PostgreSQL).
  - **TELA 1B (`/composicao-pesquisas`, `/pesquisas/cenario-candidatos`, `/pesquisas/disco-candidatos`):** Composição de Pesquisas (`SurveyCompositionFeature.tsx`), Cartelas (`ScenarioCandidatesFeature.tsx`) e Disco de Candidatos.
  - **TELA 1C (`/distribuicao`):** Distribuição Visual de Pesquisas & Profissionais Aptos (`DistribuicaoPesquisasFeature.tsx`), com seleção de pesquisa, bairros/setores (`bairros_ibge`), vinculação em lote em `atribuicao_pesquisadores` e desvinculação imediata.
  - **TELA 2 (`/questionarios`, `/questionarios/roteamento`):** Construtor de Questionários Dinâmicos (`QuestionnairesBuilderFeature.tsx`) e Roteamento & Saltos.
  - **TELA 3 (`/plano-amostral`, `/amostragem/variaveis-controle`, `/amostragem/matriz-cotas`):** Planejamento Amostral & Cotas Hare-Niemeyer (`SamplingQuotasFeature.tsx`) conectado ao PostgreSQL (`amostras`, `amostras_dimensao`, `amostras_cotas`) e conferência oficial TSE/IBGE (`POST /api/v1/integracoes/conferir-municipio/{id_municipio}`), com cálculo em tela, salvamento, edição, reversão e distribuição proporcional por bairros.
  - **TELA 4 (`/pesquisadores`):** Controle de Pesquisadores e Vínculo de Aparelhos (`ResearchersManagementFeature.tsx` & `ResearcherDrawerForm.tsx` com criação/edição no banco) + Operações de Campo, Transferências, Reatribuições, Sessões e Logs (`CampoOperacoesFeature.tsx`).
  - **TELA 5 (`/homologacao-campo`, `/coleta-pwa`, `/supervisao`):** Coleta PWA Offline/GPS (`ResearcherPwaFeature.tsx`), Mesa de Homologação de Campo (`FieldHomologationFeature.tsx`) e Supervisão.
  - **TELA 6 (`/tabulacao-tse`, `/tabulacao/ficha-eleitor`, `/tabulacao/sessoes-campo`, `/tabulacao/respostas`, `/tabulacao/relatorios`):** Motor de Tabulação TSE, Raking (IPF) e Relatórios Cruzados (`TseTabulationFeature.tsx`, `VoterRespondentsFeature.tsx`, `FieldSessionsFeature.tsx`, `RawAnswersFeature.tsx`).
  - **TELA 7 (`/agregador`, `/usuarios-rbac`, `/auditoria`, `/auditoria/reatribuicao`):** Agregador Eleitoral (`AggregatorContainer.tsx`), Gestão de Usuários RBAC com revogação/estatístico (`RbacUsersFeature.tsx`) e Auditoria (`SecurityAuditFeature.tsx`, `AuditReassignmentFeature.tsx`).
  - **TELA 8 (`/clientes`):** Gestão da Empresa Contratante (`organizacoes`), Colaboradores (`usuarios`) e Assinatura SaaS (`ClientCompanyRegistrationFeature.tsx`).
  - **TELA 9 (`/regioes/pais`, `/regioes/estados`, `/regioes/municipios`, `/regioes-municipais`, `/regioes/bairros`, `/geografia/demografia-ibge`, `/geografia/eleitorado-tse`):** Hierarquia Territorial & Zonas Municipais (`CountriesCrudScreen.tsx`, `StatesCrudScreen.tsx`, `MunicipalitiesCrudScreen.tsx`, `MunicipalRegionsFeature.tsx` conectado a `regiao_zonas`, `NeighborhoodsCrudScreen.tsx`, `DemographyIbgeFeature.tsx`, `ElectorateTseFeature.tsx`).
  - **TELA 10 (`/catalogo/*`):** Catálogos de Candidatos/Produtos, Perguntas, Itens de Bateria, Escalas e Opções de Resposta.

- **Padronização Física das Tabelas PostgreSQL (`pesquisas`) nos 5 Grupos de Prefixos (`sys_*`, `geo_*`, `form_*`, `pesq_*`, `campo_*`) e Telas Dedicadas:**
  - **Grupo `geo_*` (Geografia e Censitário):**
    - `geo_estados`: `/regioes/estados` (`StatesCrudScreen.tsx`)
    - `geo_municipios`: `/regioes/municipios` (`MunicipalitiesCrudScreen.tsx`)
    - `geo_regiao_zonas`: `/regioes-municipais` (`MunicipalRegionsFeature.tsx`)
    - `geo_bairros_ibge`: `/regioes/bairros` (`NeighborhoodsCrudScreen.tsx`)
    - `geo_demografia_ibge`: `/censo/demografia` (`DemographicsFeature.tsx`)
    - `geo_eleitorado_tse`: `/censo/eleitorado` (`ElectorateTseFeature.tsx`)
  - **Grupo `pesq_*` (Amostras, Pesquisas, Cenários & Relatórios):**
    - `pesq_amostras`: `/plano-amostral` (`SamplingQuotasFeature.tsx`)
    - `pesq_amostras_dimensao`: `/amostras/dimensoes` (`SampleDimensionsFeature.tsx`)
    - `pesq_amostras_cotas`: `/amostras/cotas` (`SampleQuotasFeature.tsx`)
    - `pesq_pesquisas`: `/pesquisas` (`SurveysManagementFeature.tsx`)
    - `pesq_candidatos_produtos`: `/catalogo/candidatos` (`CandidatesCatalogFeature.tsx`)
    - `pesq_cenarios_pesquisa`: `/pesquisas/cenarios` (`ScenariosCatalogFeature.tsx`)
    - `pesq_cenario_candidatos`: `/pesquisas/cenario-candidatos` (`ScenarioCandidatesFeature.tsx`)
    - `pesq_relatorios_tabulacao`: `/tabulacao/relatorios` (`TabulationReportsFeature.tsx`)
  - **Grupo `form_*` (Formulários & Questionários):**
    - `form_perguntas_grupos_opcoes`: `/catalogo/escalas` (`ScalesCatalogFeature.tsx`)
    - `form_opcoes_resposta`: `/catalogo/opcoes-resposta` (`AnswerOptionsCatalogFeature.tsx`)
    - `form_perguntas`: `/catalogo/perguntas` (`QuestionsCatalogFeature.tsx`)
    - `form_perguntas_itens_bateria`: `/catalogo/itens-bateria` (`BatteryItemsCatalogFeature.tsx`)
    - `form_questionarios`: `/questionarios` (`QuestionnairesBuilderFeature.tsx`)
    - `form_questionario_perguntas`: `/composicao-pesquisas` (`SurveyCompositionFeature.tsx`)
  - **Grupo `sys_*` (Sistema, Multi-Tenant, RBAC & Auditoria):**
    - `sys_organizacoes`: `/clientes` (`ClientCompanyRegistrationFeature.tsx`)
    - `sys_papeis_rbac`: `/usuarios-rbac` (`RbacUsersFeature.tsx`)
    - `sys_permissoes_rbac`: `/usuarios-rbac` (`RolePermissionsModal.tsx`)
    - `sys_papel_permissoes`: `/usuarios-rbac` (`RolePermissionsModal.tsx`)
    - `sys_usuarios`: `/usuarios-rbac` (`RbacUsersFeature.tsx`)
    - `sys_sessoes_refresh_tokens`: `/pesquisadores` (`CampoOperacoesFeature.tsx`)
    - `sys_logs_autenticacao`: `/pesquisadores` (`CampoOperacoesFeature.tsx`)
    - `sys_historico_desbloqueio_pesquisas`: `/auditoria/desbloqueios` (`UnlockHistoryFeature.tsx`)
  - **Grupo `campo_*` (Equipe de Campo, Atribuições & Coleta):**
    - `campo_profissionais`: `/cadastros/profissionais` (`ProfessionalsFeature.tsx`)
    - `campo_atribuicao_pesquisadores`: `/pesquisadores` (`ResearchersManagementFeature.tsx`)
    - `campo_transferencias_atribuicao`: `/logistica/transferencia-saldo` (`FieldTransferFeature.tsx`)
    - `campo_historico_reatribuicao_questionarios`: `/auditoria/reatribuicoes` (`ReassignmentHistoryFeature.tsx`)
    - `campo_pessoas`: `/coleta/entrevistados` (`InterviewsAuditFeature.tsx`)
    - `campo_questionarios_pessoas`: `/homologacao-campo` (`FieldHomologationFeature.tsx`)
    - `campo_respostas`: `/auditoria/respostas` (`AnswersFeature.tsx`)

- **Prontidão Comercial SaaS (Segurança, Faturamento Asaas, PWA Offline, UX & Docker):**
  - **Segurança & Autenticação (`apps/api/src/modules/pesquisas/auth_router.py`, `tenant_context.py`, `apps/web/src/lib/authFetchInterceptor.ts`):**
    - Rate limiting em janela deslizante no `POST /auth/login` (`10` falhas por `IP + e-mail` em `5 min` $\rightarrow$ `429 Too Many Requests` + `Retry-After`).
    - Bloqueio automático de login e refresh (`403 Forbidden`) quando `sys_organizacoes.status_assinatura = 'suspensa'` ou `ativo = false`.
    - Auto-refresh silencioso via `POST /auth/refresh` (cookie HttpOnly `pm_refresh_token` com `Secure` em `ENV=production`) + `VITE_API_URL` centralizado em `apps/web/src/lib/apiConfig.ts`.
    - Botões e badge de **Credenciais Rápidas de Desenvolvimento** em `LoginFeature.tsx` exibidos exclusivamente quando `import.meta.env.DEV` é `true` (ocultados automaticamente em build de produção).
  - **Módulo Portável de Assinatura SaaS, Pagamentos & NFS-e (`apps/api/src/modules/saas_billing/`, `apps/web/src/modules/saas-billing/`):**
    - Projetado como módulo independente e plug-and-play para qualquer aplicação FastAPI + React + PostgreSQL, 100% persistido no banco de dados (zero dados mockados).
    - **Auto-Bootstrap de Banco (`schema_bootstrap.py`):** ao ser conectado a qualquer banco sem as tabelas necessárias, `ensure_saas_billing_schema()` cria automaticamente e de forma idempotente as 6 tabelas (`saas_plans`, `saas_subscriptions`, `saas_invoices`, `saas_payment_types`, `saas_payment_methods`, `saas_billing_profiles`) e realiza o seed inicial de planos (`starter`, `pro`, `enterprise`), tipos de pagamento (`RECORRENTE_MENSAL`, `RECORRENTE_ANUAL`, `AVISTA`, `PARCELADO`) e formas de pagamento (`PIX`, `BOLETO`, `CREDIT_CARD`, `TRANSFERENCIA`).
    - **Conformidade Fiscal (NFS-e):** `PUT /api/v1/saas-billing/billing-profile` persiste os dados fiscais obrigatórios do tomador (`PF`/`PJ`, CPF/CNPJ validado, razão social, inscrição municipal, e-mail NFS-e, CEP e endereço completo); `POST /api/v1/saas-billing/checkout` bloqueia com `422` se a forma de pagamento exigir NFS-e (ex.: Pix) e o perfil fiscal não estiver preenchido.
    - **Endpoints & UI:** `GET /api/v1/saas-billing/overview`, `PUT /api/v1/saas-billing/billing-profile`, `POST /api/v1/saas-billing/checkout`, `POST /api/v1/saas-billing/invoices/{id}/confirm-payment` e `POST /api/v1/saas-billing/webhook/asaas`, consumidos pelo componente portável `<SaasBillingWidget />` (integrado em `ClientSubscriptionSubscreen.tsx`).
    - **Variáveis de ambiente:** `ASAAS_API_KEY`, `ASAAS_API_URL` e `ASAAS_WEBHOOK_TOKEN` em `apps/api/src/core/config.py`; enforce de `limite_pesquisas_ativas` em `POST /api/v1/pesquisas` (`403`) e anonimização LGPD em `POST /api/v1/pesquisas-tabelas/organizacoes/lgpd/anonimizar`.
  - **Coleta Offline-First PWA (`apps/web/public/manifest.webmanifest`, `sw.js`, `offlineQueueDb.ts`, `ResearcherPwaFeature.tsx`):**
    - Service Worker + fila real em `IndexedDB` (`pesquisamaster_offline`) com `client_uuid` (idempotência no `POST /entrevistas`) e `duracao_segundos`.
  - **UX Corporativa & Infraestrutura Docker (`GlobalConfirmModal.tsx`, `apps/api/Dockerfile`, `apps/web/Dockerfile`, `docker-compose.yml`):**
    - Serviço global de confirmação (`confirmAction`) em todos os botões de Salvar/Excluir; alertas/toasts padronizados com auto-dismiss de `3000ms` em todas as telas; stack completa (`db`, `redis`, `api`, `web`) pronta para `docker compose up --build`.

## 3. Próximos Passos Imediatos (Status Atual: **GO CONDICIONAL** após fechamento dos 5 P0)
- **Bloqueadores P0 Sanados (02/12):**
  - Removida escalação Master por e-mail (`tenant_context.py`); RBAC estrito em `/rbac/*`, `/confirm-payment`, `/bloqueio`, `/auditoria` e `DELETE /usuarios/*`.
  - Isolamento multi-tenant (`id_organizacao = :tid`) fechado em `campo_operacoes_router.py` (`/logs-autenticacao`, `/apresentacao-dados`), `questionarios_db_router.py` (17 rotas de escrita/exclusão) e `amostragem_router.py`; DDL removido da rota quente `POST /entrevistas`.
  - **Billing, Ciclo de Vida & Console Master (`/admin`):**
    - `POST /checkout` mantém fatura `pendente` (reutilizando fatura pendente do mesmo plano, sem duplicatas), `confirm-payment` restrito a `master`/`superadmin`, webhook Asaas exige `ASAAS_WEBHOOK_TOKEN` (`503`/`401`).
    - Cancelamento (`POST /cancel-subscription`) preserva acesso até `current_period_end`; vencimento automático para modalidades não-cartão (`_reconcile_subscription_expiration`); `POST /api/v1/pesquisas` bloqueia criação (`403`) sem assinatura válida ou vencida.
    - Console Master interativo servido diretamente pelo backend em `/admin` e `/admin/saas-billing` (`apps/api/src/modules/saas_billing/admin_router.py`) para reajuste de preços (`PUT /plans/{code}/price`), status global de assinaturas, confirmação de faturas e bloqueio/desbloqueio de usuários (`PATCH /admin/users/{id}/access`).
  - Infra & Frontend: `apps/api/Dockerfile` corrigido (`migrations/`), `CORS_ORIGINS` + trava de segredos default em `production` + `/docs` desabilitado em prod; URLs `127.0.0.1:8000` em `<img>` migradas para `API_BASE_URL` (`apiBase.ts`).
- **Backlog P1/P2 para Escala Comercial Completa:**
  1. **Higiene de Repositório & Go-Live:** remover `.env` e `backup_db/*.sql/.backup` do rastreamento Git, configurar HTTPS + segredos reais e backup automático diário do PostgreSQL (PITR/GCS).
  2. **Relatórios & Exportações:** aplicar `peso_amostral` (seletor Bruto/Ponderado) no Dashboard e Relatório do Cliente; implementar exportação real **XLSX** e **PPTX** (e PDF server-side).
  3. **Campo Offline & Formulário Avançado:** cache offline dos questionários no Service Worker/IndexedDB, persistência de Skip Logic e registro da ordem do rodízio de disco por entrevista, e recálculo de todas as dimensões de cota na homologação.
  4. **SaaS & Qualidade:** fluxo *"Esqueci minha senha"* (SMTP/Resend), enforcement de `limite_entrevistas_mes`, rate-limit distribuído em Redis, ativação de RLS (`get_tenant_db_session`) e cobertura de testes automatizados (`pytest`) nos routers ativos (`pesquisas/*` e `saas_billing/*`).
- Todas as 36 tabelas físicas do banco de dados (`sys_*`, `geo_*`, `form_*`, `pesq_*`, `campo_*`) e os 6 Pilares de Domínio (`01-project-brief.md`) possuem telas dedicadas, rotas no roteador do cliente, endpoints backend assíncronos e itens nos menus de navegação (`PRIMARY_NAV_ITEMS` e `SidebarSettingsDropdown.tsx`).
