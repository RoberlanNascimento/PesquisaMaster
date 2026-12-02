--
-- PostgreSQL database dump
--

\restrict ENEhMuISwp3avDozjpQkj9t0nbXmbfxQ0ffrWXiP85pIthU4Zp1Sg6Lt7Vb1ee9

-- Dumped from database version 18.6
-- Dumped by pg_dump version 18.6

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: public; Type: SCHEMA; Schema: -; Owner: postgres
--

-- *not* creating schema, since initdb creates it


ALTER SCHEMA public OWNER TO postgres;

--
-- Name: SCHEMA public; Type: COMMENT; Schema: -; Owner: postgres
--

COMMENT ON SCHEMA public IS '';


--
-- Name: pgcrypto; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;


--
-- Name: EXTENSION pgcrypto; Type: COMMENT; Schema: -; Owner: 
--

COMMENT ON EXTENSION pgcrypto IS 'cryptographic functions';


--
-- Name: uuid-ossp; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA public;


--
-- Name: EXTENSION "uuid-ossp"; Type: COMMENT; Schema: -; Owner: 
--

COMMENT ON EXTENSION "uuid-ossp" IS 'generate universally unique identifiers (UUIDs)';


--
-- Name: status_pesquisa_enum; Type: TYPE; Schema: public; Owner: postgres
--

CREATE TYPE public.status_pesquisa_enum AS ENUM (
    'rascunho',
    'aprovada',
    'processando',
    'concluida'
);


ALTER TYPE public.status_pesquisa_enum OWNER TO postgres;

--
-- Name: status_tse_enum; Type: TYPE; Schema: public; Owner: postgres
--

CREATE TYPE public.status_tse_enum AS ENUM (
    'enviada',
    'aguardando',
    'registrada',
    'cancelada'
);


ALTER TYPE public.status_tse_enum OWNER TO postgres;

--
-- Name: fn_autenticar_pesquisador(character varying, character varying, character varying, character varying, character varying, text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fn_autenticar_pesquisador(p_cpf character varying, p_senha character varying, p_slug_organizacao character varying DEFAULT NULL::character varying, p_dispositivo_uuid character varying DEFAULT NULL::character varying, p_ip character varying DEFAULT NULL::character varying, p_user_agent text DEFAULT NULL::text) RETURNS TABLE(autenticado boolean, requer_selecao_organizacao boolean, organizacoes_disponiveis jsonb, mensagem_erro character varying, id_profissional integer, id_organizacao integer, nome_pesquisador character varying, tipo_profissional character varying, nome_organizacao character varying, exige_troca_senha boolean)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
#variable_conflict use_column
DECLARE
    v_cpf_limpo VARCHAR;
    v_qtd_orgs INT;
    v_orgs_json JSONB;
    v_prof RECORD;
BEGIN
    v_cpf_limpo := regexp_replace(TRIM(p_cpf), '[^0-9]', '', 'g');

    SELECT 
        COUNT(*),
        JSONB_AGG(JSONB_BUILD_OBJECT('slug', o.slug_subdominio, 'nome', o.nome_fantasia))
    INTO v_qtd_orgs, v_orgs_json
    FROM campo_profissionais p
    INNER JOIN sys_organizacoes o ON p.id_organizacao = o.id_organizacao
    WHERE regexp_replace(p.cpf_cnpj, '[^0-9]', '', 'g') = v_cpf_limpo
      AND p.ativo = TRUE
      AND o.ativo = TRUE
      AND p.tipo_profissional IN ('pesquisador_campo', 'supervisor_campo');

    IF v_qtd_orgs = 0 THEN
        INSERT INTO sys_logs_autenticacao (identificador_informado, sucesso, motivo_falha, ip_origem, user_agent)
        VALUES (v_cpf_limpo, FALSE, 'CPF_NAO_ENCONTRADO', p_ip, p_user_agent);

        RETURN QUERY SELECT FALSE, FALSE, NULL::JSONB, 'CPF ou senha inválidos.'::VARCHAR,
            NULL::INT, NULL::INT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, FALSE;
        RETURN;
    END IF;

    IF v_qtd_orgs > 1 AND (p_slug_organizacao IS NULL OR TRIM(p_slug_organizacao) = '') THEN
        RETURN QUERY SELECT FALSE, TRUE, v_orgs_json, 'Selecione o instituto de pesquisa para continuar.'::VARCHAR,
            NULL::INT, NULL::INT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, FALSE;
        RETURN;
    END IF;

    SELECT 
        p.id_profissional, p.id_organizacao, p.nome, p.senha_hash, p.tipo_profissional,
        p.ativo AS prof_ativo, p.tentativas_falhas, p.bloqueado_ate, p.dispositivo_uuid,
        p.exige_troca_senha,
        o.nome_fantasia AS org_nome, o.status_assinatura, o.ativo AS org_ativo
    INTO v_prof
    FROM campo_profissionais p
    INNER JOIN sys_organizacoes o ON p.id_organizacao = o.id_organizacao
    WHERE regexp_replace(p.cpf_cnpj, '[^0-9]', '', 'g') = v_cpf_limpo
      AND (p_slug_organizacao IS NULL OR LOWER(o.slug_subdominio) = LOWER(TRIM(p_slug_organizacao)))
    LIMIT 1;

    IF v_prof.senha_hash IS NULL THEN
        RETURN QUERY SELECT FALSE, FALSE, NULL::JSONB, 'Acesso de campo não habilitado. Solicite sua senha inicial ao supervisor.'::VARCHAR,
            NULL::INT, NULL::INT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, FALSE;
        RETURN;
    END IF;

    IF v_prof.bloqueado_ate IS NOT NULL AND v_prof.bloqueado_ate > CURRENT_TIMESTAMP THEN
        INSERT INTO sys_logs_autenticacao (id_organizacao, id_profissional, identificador_informado, sucesso, motivo_falha, ip_origem, user_agent)
        VALUES (v_prof.id_organizacao, v_prof.id_profissional, v_cpf_limpo, FALSE, 'CONTA_BLOQUEADA_TEMP', p_ip, p_user_agent);

        RETURN QUERY SELECT FALSE, FALSE, NULL::JSONB, 'Acesso bloqueado por 15 minutos devido a tentativas incorretas.'::VARCHAR,
            NULL::INT, NULL::INT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, FALSE;
        RETURN;
    END IF;

    IF v_prof.org_ativo = FALSE OR v_prof.status_assinatura IN ('inadimplente', 'cancelada') THEN
        RETURN QUERY SELECT FALSE, FALSE, NULL::JSONB, 'Organização temporariamente suspensa.'::VARCHAR,
            NULL::INT, NULL::INT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, FALSE;
        RETURN;
    END IF;

    IF crypt(p_senha, v_prof.senha_hash) <> v_prof.senha_hash THEN
        UPDATE campo_profissionais p
        SET 
            tentativas_falhas = p.tentativas_falhas + 1,
            bloqueado_ate = CASE 
                WHEN p.tentativas_falhas + 1 >= 5 THEN CURRENT_TIMESTAMP + INTERVAL '15 minutes'
                ELSE NULL 
            END
        WHERE p.id_profissional = v_prof.id_profissional;

        INSERT INTO sys_logs_autenticacao (id_organizacao, id_profissional, identificador_informado, sucesso, motivo_falha, ip_origem, user_agent)
        VALUES (v_prof.id_organizacao, v_prof.id_profissional, v_cpf_limpo, FALSE, 'SENHA_INCORRETA', p_ip, p_user_agent);

        RETURN QUERY SELECT FALSE, FALSE, NULL::JSONB, 'CPF ou senha inválidos.'::VARCHAR,
            NULL::INT, NULL::INT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, FALSE;
        RETURN;
    END IF;

    UPDATE campo_profissionais p
    SET 
        tentativas_falhas = 0,
        bloqueado_ate = NULL,
        ultimo_login = CURRENT_TIMESTAMP,
        dispositivo_uuid = COALESCE(p.dispositivo_uuid, p_dispositivo_uuid)
    WHERE p.id_profissional = v_prof.id_profissional;

    INSERT INTO sys_logs_autenticacao (id_organizacao, id_profissional, identificador_informado, sucesso, ip_origem, user_agent)
    VALUES (v_prof.id_organizacao, v_prof.id_profissional, v_cpf_limpo, TRUE, p_ip, p_user_agent);

    RETURN QUERY SELECT 
        TRUE,
        FALSE,
        NULL::JSONB,
        NULL::VARCHAR,
        v_prof.id_profissional,
        v_prof.id_organizacao,
        v_prof.nome,
        v_prof.tipo_profissional,
        v_prof.org_nome,
        v_prof.exige_troca_senha;
END;
$$;


ALTER FUNCTION public.fn_autenticar_pesquisador(p_cpf character varying, p_senha character varying, p_slug_organizacao character varying, p_dispositivo_uuid character varying, p_ip character varying, p_user_agent text) OWNER TO postgres;

--
-- Name: fn_autenticar_usuario(character varying, character varying, character varying, text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fn_autenticar_usuario(p_email character varying, p_senha character varying, p_ip character varying DEFAULT NULL::character varying, p_user_agent text DEFAULT NULL::text) RETURNS TABLE(autenticado boolean, mensagem_erro character varying, id_usuario integer, id_organizacao integer, nome_usuario character varying, email_usuario character varying, cargo character varying, nome_organizacao character varying, plano_assinatura character varying, exige_troca_senha boolean)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'extensions'
    AS $$
#variable_conflict use_column
DECLARE
    v_user RECORD;
BEGIN
    SELECT 
        u.id_usuario, u.id_organizacao, u.nome, u.email, u.senha_hash, 
        u.cargo, u.ativo AS user_ativo, u.revogado AS user_revogado,
        u.tentativas_falhas, u.bloqueado_ate, u.exige_troca_senha,
        o.nome_fantasia AS org_nome, o.plano_assinatura, o.status_assinatura, o.ativo AS org_ativo
    INTO v_user
    FROM public.sys_usuarios u
    INNER JOIN public.sys_organizacoes o ON u.id_organizacao = o.id_organizacao
    WHERE LOWER(TRIM(u.email)) = LOWER(TRIM(p_email));

    IF NOT FOUND THEN
        INSERT INTO public.sys_logs_autenticacao (email_informado, sucesso, motivo_falha, ip_origem, user_agent)
        VALUES (p_email, FALSE, 'USUARIO_INEXISTENTE', p_ip, p_user_agent);
        RETURN QUERY SELECT FALSE, 'Credenciais inválidas.'::VARCHAR, NULL::INT, NULL::INT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, FALSE;
        RETURN;
    END IF;

    IF v_user.bloqueado_ate IS NOT NULL AND v_user.bloqueado_ate > CURRENT_TIMESTAMP THEN
        INSERT INTO public.sys_logs_autenticacao (id_organizacao, id_usuario, email_informado, sucesso, motivo_falha, ip_origem, user_agent)
        VALUES (v_user.id_organizacao, v_user.id_usuario, p_email, FALSE, 'CONTA_BLOQUEADA_TEMP', p_ip, p_user_agent);
        RETURN QUERY SELECT FALSE, 'Conta temporariamente bloqueada por excesso de tentativas. Tente novamente em 15 minutos.'::VARCHAR, NULL::INT, NULL::INT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, FALSE;
        RETURN;
    END IF;

    IF v_user.user_ativo = FALSE OR v_user.user_revogado = TRUE THEN
        INSERT INTO public.sys_logs_autenticacao (id_organizacao, id_usuario, email_informado, sucesso, motivo_falha, ip_origem, user_agent)
        VALUES (v_user.id_organizacao, v_user.id_usuario, p_email, FALSE, 'USUARIO_INATIVO_OU_REVOGADO', p_ip, p_user_agent);
        RETURN QUERY SELECT FALSE, 'Seu acesso está desativado ou revogado. Contate o administrador da sua organização.'::VARCHAR, NULL::INT, NULL::INT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, FALSE;
        RETURN;
    END IF;

    IF v_user.org_ativo = FALSE OR v_user.status_assinatura IN ('inadimplente', 'cancelada') THEN
        INSERT INTO public.sys_logs_autenticacao (id_organizacao, id_usuario, email_informado, sucesso, motivo_falha, ip_origem, user_agent)
        VALUES (v_user.id_organizacao, v_user.id_usuario, p_email, FALSE, 'ORGANIZACAO_SUSPENSA_' || UPPER(v_user.status_assinatura), p_ip, p_user_agent);
        RETURN QUERY SELECT FALSE, 'O acesso desta organização está suspenso por pendência cadastral ou financeira.'::VARCHAR, NULL::INT, NULL::INT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, FALSE;
        RETURN;
    END IF;

    IF crypt(p_senha, v_user.senha_hash) <> v_user.senha_hash THEN
        UPDATE public.sys_usuarios u
        SET 
            tentativas_falhas = u.tentativas_falhas + 1,
            bloqueado_ate = CASE 
                WHEN u.tentativas_falhas + 1 >= 5 THEN CURRENT_TIMESTAMP + INTERVAL '15 minutes'
                ELSE NULL 
            END
        WHERE u.id_usuario = v_user.id_usuario;

        INSERT INTO public.sys_logs_autenticacao (id_organizacao, id_usuario, email_informado, sucesso, motivo_falha, ip_origem, user_agent)
        VALUES (v_user.id_organizacao, v_user.id_usuario, p_email, FALSE, 'SENHA_INCORRETA', p_ip, p_user_agent);
        RETURN QUERY SELECT FALSE, 'Credenciais inválidas.'::VARCHAR, NULL::INT, NULL::INT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, FALSE;
        RETURN;
    END IF;

    UPDATE public.sys_usuarios u
    SET 
        tentativas_falhas = 0,
        bloqueado_ate = NULL,
        ultimo_login = CURRENT_TIMESTAMP
    WHERE u.id_usuario = v_user.id_usuario;

    INSERT INTO public.sys_logs_autenticacao (id_organizacao, id_usuario, email_informado, sucesso, ip_origem, user_agent)
    VALUES (v_user.id_organizacao, v_user.id_usuario, p_email, TRUE, p_ip, p_user_agent);

    RETURN QUERY SELECT 
        TRUE, NULL::VARCHAR, v_user.id_usuario, v_user.id_organizacao,
        v_user.nome, v_user.email, v_user.cargo, v_user.org_nome,
        v_user.plano_assinatura, v_user.exige_troca_senha;
END;
$$;


ALTER FUNCTION public.fn_autenticar_usuario(p_email character varying, p_senha character varying, p_ip character varying, p_user_agent text) OWNER TO postgres;

--
-- Name: fn_auto_set_tenant(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fn_auto_set_tenant() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_tenant_id INT;
BEGIN
    v_tenant_id := NULLIF(current_setting('app.current_tenant_id', true), '')::INT;
    
    IF NEW.id_organizacao IS NULL THEN
        IF v_tenant_id IS NULL THEN
            RAISE EXCEPTION 'Violação de Segurança Multi-Tenant: Nenhuma organização ativa definida na sessão (app.current_tenant_id).';
        END IF;
        NEW.id_organizacao := v_tenant_id;
    END IF;

    RETURN NEW;
END;
$$;


ALTER FUNCTION public.fn_auto_set_tenant() OWNER TO postgres;

--
-- Name: fn_current_actor_id(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fn_current_actor_id() RETURNS integer
    LANGUAGE plpgsql STABLE
    AS $$
BEGIN
    RETURN NULLIF(current_setting('app.current_actor_id', true), '')::INT;
END;
$$;


ALTER FUNCTION public.fn_current_actor_id() OWNER TO postgres;

--
-- Name: fn_current_role(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fn_current_role() RETURNS character varying
    LANGUAGE plpgsql STABLE
    AS $$
BEGIN
    RETURN COALESCE(
        NULLIF(current_setting('app.user_role', true), ''),
        NULLIF(current_setting('app.current_role', true), ''),
        'anonimo'
    );
END;
$$;


ALTER FUNCTION public.fn_current_role() OWNER TO postgres;

--
-- Name: fn_current_tenant(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fn_current_tenant() RETURNS integer
    LANGUAGE plpgsql STABLE
    AS $$
BEGIN
    RETURN NULLIF(current_setting('app.current_tenant_id', true), '')::INT;
END;
$$;


ALTER FUNCTION public.fn_current_tenant() OWNER TO postgres;

--
-- Name: fn_definir_contexto_sessao(integer, character varying, integer, character varying); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fn_definir_contexto_sessao(p_tenant_id integer, p_role character varying, p_actor_id integer, p_actor_type character varying DEFAULT 'usuario'::character varying) RETURNS void
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF p_role NOT IN ('pesquisador', 'auditor', 'estatistico', 'administrador', 'anonimo') THEN
        RAISE EXCEPTION 'Papel RBAC inválido: %', p_role;
    END IF;

    PERFORM set_config('app.current_tenant_id', p_tenant_id::TEXT, true);
    PERFORM set_config('app.user_role', p_role, true);
    PERFORM set_config('app.current_actor_id', p_actor_id::TEXT, true);
    PERFORM set_config('app.current_actor_type', p_actor_type, true);
END;
$$;


ALTER FUNCTION public.fn_definir_contexto_sessao(p_tenant_id integer, p_role character varying, p_actor_id integer, p_actor_type character varying) OWNER TO postgres;

--
-- Name: fn_registrar_captura_oficial_tse_ibge(integer, integer, smallint, integer, integer, integer, integer, character varying, character varying, integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fn_registrar_captura_oficial_tse_ibge(p_codigo_ibge integer, p_ano_referencia integer, p_mes_referencia smallint, p_quantidade_eleitores integer, p_eleitores_biometria integer, p_populacao_ibge integer, p_ano_censo_ibge integer, p_fonte_endpoint character varying, p_hash_origem character varying, p_codigo_tse integer DEFAULT NULL::integer) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    v_id_municipio INTEGER;
    v_id_registro INTEGER;
BEGIN
    SELECT id_municipio INTO v_id_municipio
    FROM public.geo_municipios
    WHERE codigo_ibge = p_codigo_ibge;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Município com código IBGE % não encontrado na base territorial.', p_codigo_ibge;
    END IF;

    -- Atualiza o código TSE do município se informado
    IF p_codigo_tse IS NOT NULL THEN
        UPDATE public.geo_municipios
        SET codigo_tse = p_codigo_tse
        WHERE id_municipio = v_id_municipio AND codigo_tse IS NULL;
    END IF;

    -- Upsert idempotente no corte oficial (id_organizacao IS NULL, id_bairro IS NULL)
    INSERT INTO public.geo_eleitorado_tse (
        id_municipio, id_bairro, ano_referencia, mes_referencia,
        quantidade_eleitores, eleitores_biometria,
        populacao_ibge, ano_censo_ibge,
        tipo_captura, fonte_endpoint, hash_origem, id_organizacao
    ) VALUES (
        v_id_municipio, NULL, p_ano_referencia, p_mes_referencia,
        p_quantidade_eleitores, COALESCE(p_eleitores_biometria, 0),
        p_populacao_ibge, p_ano_censo_ibge,
        'automatica', p_fonte_endpoint, p_hash_origem, NULL
    )
    ON CONFLICT ON CONSTRAINT uq_eleitorado_corte DO UPDATE SET
        quantidade_eleitores = EXCLUDED.quantidade_eleitores,
        eleitores_biometria = EXCLUDED.eleitores_biometria,
        populacao_ibge = COALESCE(EXCLUDED.populacao_ibge, public.eleitorado_tse.populacao_ibge),
        ano_censo_ibge = COALESCE(EXCLUDED.ano_censo_ibge, public.eleitorado_tse.ano_censo_ibge),
        fonte_endpoint = EXCLUDED.fonte_endpoint,
        hash_origem = EXCLUDED.hash_origem,
        data_captura = CURRENT_TIMESTAMP
    RETURNING id_eleitorado_tse INTO v_id_registro;

    RETURN v_id_registro;
END;
$$;


ALTER FUNCTION public.fn_registrar_captura_oficial_tse_ibge(p_codigo_ibge integer, p_ano_referencia integer, p_mes_referencia smallint, p_quantidade_eleitores integer, p_eleitores_biometria integer, p_populacao_ibge integer, p_ano_censo_ibge integer, p_fonte_endpoint character varying, p_hash_origem character varying, p_codigo_tse integer) OWNER TO postgres;

--
-- Name: fn_rotacionar_refresh_token(character varying, character varying, timestamp with time zone, character varying, text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fn_rotacionar_refresh_token(p_token_hash character varying, p_novo_token_hash character varying, p_nova_expiracao timestamp with time zone, p_ip character varying DEFAULT NULL::character varying, p_user_agent text DEFAULT NULL::text) RETURNS TABLE(valido boolean, tipo_ator character varying, id_ator integer, id_organizacao integer, nome_ator character varying, email_ou_cpf character varying, cargo_ou_perfil character varying, nome_organizacao character varying, plano_assinatura character varying, exige_troca_senha boolean)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
#variable_conflict use_column
DECLARE
    v_sessao RECORD;
BEGIN
    SELECT * INTO v_sessao
    FROM public.sys_sessoes_refresh_tokens
    WHERE token_hash = p_token_hash;

    IF NOT FOUND OR v_sessao.revogado = TRUE OR v_sessao.expira_em < CURRENT_TIMESTAMP THEN
        RETURN QUERY SELECT FALSE, NULL::VARCHAR, NULL::INT, NULL::INT, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR, FALSE;
        RETURN;
    END IF;

    UPDATE public.sys_sessoes_refresh_tokens
    SET revogado = TRUE
    WHERE id_sessao = v_sessao.id_sessao;

    INSERT INTO public.sys_sessoes_refresh_tokens (
        id_organizacao, id_usuario, id_profissional, token_hash, ip_origem, user_agent, expira_em
    ) VALUES (
        v_sessao.id_organizacao, v_sessao.id_usuario, v_sessao.id_profissional, p_novo_token_hash, p_ip, p_user_agent, p_nova_expiracao
    );

    IF v_sessao.id_usuario IS NOT NULL THEN
        RETURN QUERY
        SELECT 
            (u.ativo AND NOT u.revogado AND o.ativo AND o.status_assinatura NOT IN ('inadimplente', 'cancelada')),
            'usuario'::VARCHAR,
            u.id_usuario, u.id_organizacao, u.nome, u.email, u.cargo,
            o.nome_fantasia, o.plano_assinatura, u.exige_troca_senha
        FROM public.sys_usuarios u
        JOIN public.sys_organizacoes o ON u.id_organizacao = o.id_organizacao
        WHERE u.id_usuario = v_sessao.id_usuario;
        RETURN;
    END IF;

    IF v_sessao.id_profissional IS NOT NULL THEN
        RETURN QUERY
        SELECT 
            (p.ativo AND o.ativo AND o.status_assinatura NOT IN ('inadimplente', 'cancelada')),
            'pesquisador'::VARCHAR,
            p.id_profissional, p.id_organizacao, p.nome, p.cpf_cnpj,
            CASE WHEN p.tipo_profissional = 'pesquisador_campo' THEN 'pesquisador' ELSE p.tipo_profissional END::VARCHAR,
            o.nome_fantasia, o.plano_assinatura, p.exige_troca_senha
        FROM public.campo_profissionais p
        JOIN public.sys_organizacoes o ON p.id_organizacao = o.id_organizacao
        WHERE p.id_profissional = v_sessao.id_profissional;
        RETURN;
    END IF;
END;
$$;


ALTER FUNCTION public.fn_rotacionar_refresh_token(p_token_hash character varying, p_novo_token_hash character varying, p_nova_expiracao timestamp with time zone, p_ip character varying, p_user_agent text) OWNER TO postgres;

--
-- Name: fn_tem_permissao(character varying); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fn_tem_permissao(p_codigo_permissao character varying) RETURNS boolean
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    v_papel VARCHAR;
BEGIN
    v_papel := public.fn_current_role();
    IF v_papel IS NULL OR v_papel = 'anonimo' THEN
        RETURN FALSE;
    END IF;

    RETURN EXISTS (
        SELECT 1
        FROM public.sys_papel_permissoes
        WHERE codigo_papel = v_papel
          AND codigo_permissao = p_codigo_permissao
    );
END;
$$;


ALTER FUNCTION public.fn_tem_permissao(p_codigo_permissao character varying) OWNER TO postgres;

--
-- Name: pr_gerar_view_matriz_eleitoral(bigint); Type: PROCEDURE; Schema: public; Owner: postgres
--

CREATE PROCEDURE public.pr_gerar_view_matriz_eleitoral(IN p_pesquisa_id bigint DEFAULT NULL::bigint)
    LANGUAGE plpgsql
    AS $_$
DECLARE
    v_pesq_id BIGINT;
    v_colunas_sql TEXT;
    v_sql_final TEXT;
BEGIN
    -- Se não passar ID, pega a última pesquisa cadastrada
    IF p_pesquisa_id IS NULL THEN
        SELECT MAX(id) INTO v_pesq_id FROM pesquisas;
    ELSE
        v_pesq_id := p_pesquisa_id;
    END IF;

    -- Constrói dinamicamente as colunas com os nomes reais encontrados no banco
    SELECT STRING_AGG(
        FORMAT(
            'ROUND(COUNT(DISTINCT vc.participacao_id) FILTER (WHERE vc.opcao_rej_id = %s)::NUMERIC / t.total_base * 100, 1) AS %I',
            op.id,
            'Rejeição: ' || op.rotulo
        ),
        E',\n    '
        ORDER BY op.ordem
    )
    INTO v_colunas_sql
    FROM opcoes_pergunta op
    JOIN perguntas p ON p.id = op.pergunta_id
    WHERE p.pesquisa_id = v_pesq_id AND p.ordem = 2;

    -- Monta o comando DDL completo
    v_sql_final := FORMAT($QUERY$
        CREATE OR REPLACE VIEW vw_matriz_cruzada_dinamica AS
        WITH votos_cruzados AS (
            SELECT 
                part.id AS participacao_id,
                op_voto.rotulo AS candidato_voto,
                ro_rej.opcao_pergunta_id AS opcao_rej_id
            FROM participacoes part
            JOIN respostas r_voto ON r_voto.participacao_id = part.id
            JOIN perguntas p_voto ON p_voto.id = r_voto.pergunta_id AND p_voto.ordem = 1
            JOIN respostas_opcoes ro_voto ON ro_voto.resposta_id = r_voto.id
            JOIN opcoes_pergunta op_voto ON op_voto.id = ro_voto.opcao_pergunta_id
            JOIN respostas r_rej ON r_rej.participacao_id = part.id
            JOIN perguntas p_rej ON p_rej.id = r_rej.pergunta_id AND p_rej.ordem = 2
            JOIN respostas_opcoes ro_rej ON ro_rej.resposta_id = r_rej.id
            WHERE part.pesquisa_id = %s
        ),
        totais_por_candidato AS (
            SELECT candidato_voto, COUNT(DISTINCT participacao_id) AS total_base
            FROM votos_cruzados
            GROUP BY candidato_voto
        )
        SELECT 
            t.candidato_voto AS "Intenção de Voto",
            t.total_base AS "Base Eleitores",
            %s
        FROM totais_por_candidato t
        JOIN votos_cruzados vc ON vc.candidato_voto = t.candidato_voto
        GROUP BY t.candidato_voto, t.total_base
        ORDER BY t.total_base DESC;
    $QUERY$, v_pesq_id, v_colunas_sql);

    -- Executa o DDL
    EXECUTE v_sql_final;
END;
$_$;


ALTER PROCEDURE public.pr_gerar_view_matriz_eleitoral(IN p_pesquisa_id bigint) OWNER TO postgres;

--
-- Name: sp_administrador_revogar_ou_alterar_usuario(integer, character varying, boolean); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.sp_administrador_revogar_ou_alterar_usuario(p_id_usuario_alvo integer, p_novo_cargo character varying DEFAULT NULL::character varying, p_revogar_totalmente boolean DEFAULT false) RETURNS void
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF NOT public.fn_tem_permissao('usuarios.revogar') THEN
        RAISE EXCEPTION 'Acesso Negado (RBAC): Permissão usuarios.revogar requerida.';
    END IF;

    UPDATE public.sys_usuarios
    SET 
        cargo = COALESCE(p_novo_cargo, cargo),
        ativo = CASE WHEN p_revogar_totalmente THEN FALSE ELSE ativo END,
        revogado = CASE WHEN p_revogar_totalmente THEN TRUE ELSE revogado END,
        revogado_em = CASE WHEN p_revogar_totalmente THEN CURRENT_TIMESTAMP ELSE revogado_em END
    WHERE id_usuario = p_id_usuario_alvo;

    UPDATE public.sys_sessoes_refresh_tokens
    SET revogado = TRUE
    WHERE id_usuario = p_id_usuario_alvo
      AND revogado = FALSE;
END;
$$;


ALTER FUNCTION public.sp_administrador_revogar_ou_alterar_usuario(p_id_usuario_alvo integer, p_novo_cargo character varying, p_revogar_totalmente boolean) OWNER TO postgres;

--
-- Name: sp_desbloquear_pesquisa_master(integer, integer, character varying, text); Type: PROCEDURE; Schema: public; Owner: postgres
--

CREATE PROCEDURE public.sp_desbloquear_pesquisa_master(IN p_id_pesquisa integer, IN p_id_usuario_master integer, IN p_chave_liberacao character varying, IN p_motivo text)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_cargo VARCHAR(50);
    v_chave_hash VARCHAR(255);
    v_ativo BOOLEAN;
    v_is_bloqueada BOOLEAN;
    v_status_antigo VARCHAR(20);
    v_hash_antigo VARCHAR(64);
BEGIN
    -- 1. Validação do motivo
    IF p_motivo IS NULL OR LENGTH(TRIM(p_motivo)) < 15 THEN
        RAISE EXCEPTION 'O motivo do desbloqueio é obrigatório e deve ter no mínimo 15 caracteres para fins de auditoria.';
    END IF;

    -- 2. Busca e validação do usuário master
    SELECT cargo, chave_mestre_hash, ativo
    INTO v_cargo, v_chave_hash, v_ativo
    FROM Usuarios
    WHERE id_usuario = p_id_usuario_master;

    IF NOT FOUND OR v_ativo = FALSE THEN
        RAISE EXCEPTION 'Usuário ID % não encontrado ou inativo.', p_id_usuario_master;
    END IF;

    IF v_cargo <> 'master' THEN
        RAISE EXCEPTION 'Acesso negado: Somente usuários com o cargo "master" possuem privilégios de desbloqueio.';
    END IF;

    IF v_chave_hash IS NULL THEN
        RAISE EXCEPTION 'Usuário master não possui chave de liberação configurada.';
    END IF;

    -- 3. Verificação criptográfica da chave fornecida (usando crypt do pgcrypto)
    IF crypt(p_chave_liberacao, v_chave_hash) <> v_chave_hash THEN
        RAISE EXCEPTION 'Chave de liberação incorreta. Operação abortada e tentativa não autorizada.';
    END IF;

    -- 4. Verificação do estado da pesquisa
    SELECT is_bloqueada, status::TEXT, hash_integridade
    INTO v_is_bloqueada, v_status_antigo, v_hash_antigo
    FROM Pesquisas
    WHERE id_pesquisa = p_id_pesquisa;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Pesquisa ID % não encontrada.', p_id_pesquisa;
    END IF;

    IF v_is_bloqueada = FALSE THEN
        RAISE EXCEPTION 'A pesquisa ID % não está lacrada. O desbloqueio não é necessário.', p_id_pesquisa;
    END IF;

    -- 5. Gravação da trilha de auditoria
    INSERT INTO Historico_Desbloqueio_Pesquisas (
        id_pesquisa,
        id_usuario_master,
        motivo_desbloqueio,
        hash_integridade_anterior,
        status_anterior
    ) VALUES (
        p_id_pesquisa,
        p_id_usuario_master,
        p_motivo,
        COALESCE(v_hash_antigo, 'SEM_HASH'),
        v_status_antigo
    );

    -- 6. Habilita a flag de sessão para autorizar a trigger
    PERFORM set_config('app.autorizar_desbloqueio_master', 'TRUE', true);

    -- 7. Executa o desbloqueio da pesquisa
    UPDATE Pesquisas
    SET 
        is_bloqueada = FALSE,
        status = 'processando',
        fechada_em = NULL,
        fechada_por = NULL,
        hash_integridade = NULL,
        motivo_fechamento = CONCAT(COALESCE(motivo_fechamento, ''), ' | Reaberta em ', CURRENT_TIMESTAMP::TEXT)
    WHERE id_pesquisa = p_id_pesquisa;

    -- 8. Restaura a flag de sessão para desautorizar novos updates
    PERFORM set_config('app.autorizar_desbloqueio_master', 'FALSE', true);
END;
$$;


ALTER PROCEDURE public.sp_desbloquear_pesquisa_master(IN p_id_pesquisa integer, IN p_id_usuario_master integer, IN p_chave_liberacao character varying, IN p_motivo text) OWNER TO postgres;

--
-- Name: sp_gerar_amostra_estratificada(integer, character varying, numeric, numeric, boolean); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.sp_gerar_amostra_estratificada(p_id_municipio integer, p_descricao character varying, p_margem_erro numeric, p_nivel_confianca numeric DEFAULT 95.00, p_usar_eleitorado boolean DEFAULT true) RETURNS integer
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_populacao INT;
    v_z DECIMAL(5, 3);
    v_e DECIMAL(6, 5);
    v_p DECIMAL(3, 2) := 0.50;
    v_n0 DECIMAL(12, 4);
    v_n_final INT;
    v_id_amostra INT;
    r_estrato RECORD;
BEGIN
    -- 1. Resgatar população de referência do município
    SELECT CASE WHEN p_usar_eleitorado AND eleitorado_total IS NOT NULL 
                THEN eleitorado_total 
                ELSE populacao_total END
    INTO v_populacao
    FROM geo_municipios 
    WHERE id_municipio = p_id_municipio;

    IF v_populacao IS NULL OR v_populacao <= 0 THEN
        RAISE EXCEPTION 'Município % não possui população/eleitorado cadastrado.', p_id_municipio;
    END IF;

    -- 2. Atribuir o Z-Score conforme o nível de confiança
    CASE p_nivel_confianca
        WHEN 90.00 THEN v_z := 1.645;
        WHEN 95.00 THEN v_z := 1.960;
        WHEN 99.00 THEN v_z := 2.576;
        ELSE RAISE EXCEPTION 'Nível de confiança não suportado: %. Utilize 90, 95 ou 99.', p_nivel_confianca;
    END CASE;

    -- 3. Converter margem de erro percentual em decimal
    v_e := p_margem_erro / 100.0;

    -- 4. Cálculo de Cochran com correção finita
    v_n0 := (POWER(v_z, 2) * v_p * (1.0 - v_p)) / POWER(v_e, 2);
    v_n_final := CEIL((v_populacao * v_n0) / ((v_populacao - 1) + v_n0));

    -- 5. Gravar cabeçalho da Amostra
    INSERT INTO pesq_amostras (
        id_municipio, descricao, nivel_confianca, margem_erro,
        proporcao_esperada, populacao_universo, z_score, tamanho_amostral
    ) VALUES (
        p_id_municipio, p_descricao, p_nivel_confianca, p_margem_erro,
        v_p, v_populacao, v_z, v_n_final
    )
    RETURNING id_amostra INTO v_id_amostra;

    -- 6. Gerar os estratos de cotas proporcionais a partir da Demografia_IBGE
    FOR r_estrato IN 
        SELECT 
            dimensao, 
            categoria, 
            percentual_universo,
            ROUND(v_n_final * percentual_universo) AS meta_cota
        FROM geo_demografia_ibge
        WHERE id_municipio = p_id_municipio
        ORDER BY dimensao, categoria
    LOOP
        INSERT INTO pesq_amostras_cotas (
            id_amostra, dimensao, categoria, percentual_meta, quantidade_meta
        ) VALUES (
            v_id_amostra, 
            r_estrato.dimensao, 
            r_estrato.categoria, 
            r_estrato.percentual_universo * 100.0,
            r_estrato.meta_cota
        );
    END LOOP;

    RETURN v_id_amostra;
END;
$$;


ALTER FUNCTION public.sp_gerar_amostra_estratificada(p_id_municipio integer, p_descricao character varying, p_margem_erro numeric, p_nivel_confianca numeric, p_usar_eleitorado boolean) OWNER TO postgres;

--
-- Name: sp_transferir_meta_pesquisador(integer, integer, integer, integer, integer, text); Type: PROCEDURE; Schema: public; Owner: postgres
--

CREATE PROCEDURE public.sp_transferir_meta_pesquisador(IN p_id_pesquisa integer, IN p_id_atribuicao_origem integer, IN p_id_pesquisador_destino integer, IN p_quantidade integer, IN p_id_autorizador integer, IN p_motivo text)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_id_pesquisador_origem INT;
    v_id_bairro INT;
    v_lote_setor VARCHAR(50);
    v_data_fim DATE;
    v_meta_atual INT;
    v_coletadas_atual INT;
    v_saldo_disponivel INT;
    v_id_atribuicao_destino INT;
BEGIN
    -- 1. Obter dados da atribuição de origem
    SELECT 
        id_profissional, id_bairro, lote_setor, data_limite, meta_entrevistas
    INTO 
        v_id_pesquisador_origem, v_id_bairro, v_lote_setor, v_data_fim, v_meta_atual
    FROM Atribuicao_Pesquisadores
    WHERE id_atribuicao = p_id_atribuicao_origem;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Atribuição de origem ID % não encontrada.', p_id_atribuicao_origem;
    END IF;

    -- 2. Calcular entrevistas já coletadas e validadas pela origem
    SELECT COUNT(qp.id_questionario_pessoa)
    INTO v_coletadas_atual
    FROM Questionarios_Pessoas qp
    INNER JOIN Pessoas p ON qp.id_pessoa = p.id_pessoa
    WHERE qp.id_pesquisa = p_id_pesquisa
      AND qp.id_pesquisador = v_id_pesquisador_origem
      AND p.id_bairro = v_id_bairro
      AND qp.status_auditoria = 'aprovada';

    v_saldo_disponivel := v_meta_atual - v_coletadas_atual;

    -- 3. Validar se há saldo pendente suficiente para transferir
    IF v_saldo_disponivel < p_quantidade THEN
        RAISE EXCEPTION 'Saldo insuficiente para transferência. Saldo livre: %, Quantidade solicitada: %', 
            v_saldo_disponivel, p_quantidade;
    END IF;

    -- 4. Debitar a meta do pesquisador de origem
    UPDATE Atribuicao_Pesquisadores
    SET meta_entrevistas = meta_entrevistas - p_quantidade
    WHERE id_atribuicao = p_id_atribuicao_origem;

    -- 5. Localizar ou criar a atribuição para o pesquisador de destino no mesmo bairro e lote
    SELECT id_atribuicao 
    INTO v_id_atribuicao_destino
    FROM Atribuicao_Pesquisadores
    WHERE id_pesquisa = p_id_pesquisa
      AND id_profissional = p_id_pesquisador_destino
      AND id_bairro = v_id_bairro
      AND lote_setor = v_lote_setor;

    IF FOUND THEN
        UPDATE Atribuicao_Pesquisadores
        SET meta_entrevistas = meta_entrevistas + p_quantidade
        WHERE id_atribuicao = v_id_atribuicao_destino;
    ELSE
        INSERT INTO Atribuicao_Pesquisadores (
            id_pesquisa, id_profissional, id_bairro, lote_setor, meta_entrevistas, data_inicio, data_limite
        ) VALUES (
            p_id_pesquisa, p_id_pesquisador_destino, v_id_bairro, v_lote_setor, p_quantidade, CURRENT_DATE, v_data_fim
        )
        RETURNING id_atribuicao INTO v_id_atribuicao_destino;
    END IF;

    -- 6. Gravar o log histórico de transferência
    INSERT INTO Transferencias_Atribuicao (
        id_pesquisa, id_atribuicao_origem, id_atribuicao_destino,
        id_pesquisador_origem, id_pesquisador_destino,
        id_autorizador, quantidade_transferida, motivo
    ) VALUES (
        p_id_pesquisa, p_id_atribuicao_origem, v_id_atribuicao_destino,
        v_id_pesquisador_origem, p_id_pesquisador_destino,
        p_id_autorizador, p_quantidade, p_motivo
    );
END;
$$;


ALTER PROCEDURE public.sp_transferir_meta_pesquisador(IN p_id_pesquisa integer, IN p_id_atribuicao_origem integer, IN p_id_pesquisador_destino integer, IN p_quantidade integer, IN p_id_autorizador integer, IN p_motivo text) OWNER TO postgres;

--
-- Name: trg_auditoria_reatribuicao_entrevista(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.trg_auditoria_reatribuicao_entrevista() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF (OLD.id_pesquisador IS DISTINCT FROM NEW.id_pesquisador) THEN
        INSERT INTO campo_historico_reatribuicao_questionarios (
            id_questionario_pessoa,
            id_pesquisador_anterior,
            id_pesquisador_novo,
            id_usuario_autorizador,
            motivo
        ) VALUES (
            NEW.id_questionario_pessoa,
            OLD.id_pesquisador,
            NEW.id_pesquisador,
            1, -- ID do usuário/auditor logado no contexto da sessão
            'Reatribuição operacional registrada via trigger'
        );
    END IF;
    RETURN NEW;
END;
$$;


ALTER FUNCTION public.trg_auditoria_reatribuicao_entrevista() OWNER TO postgres;

--
-- Name: trg_proibir_adulteracao_respostas_pesquisa_fechada(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.trg_proibir_adulteracao_respostas_pesquisa_fechada() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_is_bloqueada BOOLEAN;
    v_id_pesquisa INT;
BEGIN
    -- Identifica a pesquisa vinculada à resposta
    SELECT qp.id_pesquisa, p.is_bloqueada 
    INTO v_id_pesquisa, v_is_bloqueada
    FROM campo_questionarios_pessoas qp
    INNER JOIN pesq_pesquisas p ON qp.id_pesquisa = p.id_pesquisa
    WHERE qp.id_questionario_pessoa = COALESCE(NEW.id_questionario_pessoa, OLD.id_questionario_pessoa);

    IF v_is_bloqueada = TRUE THEN
        RAISE EXCEPTION 'Ação negada: Tentativa de inserção/alteração de resposta na pesquisa lacrada ID %.', v_id_pesquisa;
    END IF;

    RETURN COALESCE(NEW, OLD);
END;
$$;


ALTER FUNCTION public.trg_proibir_adulteracao_respostas_pesquisa_fechada() OWNER TO postgres;

--
-- Name: trg_proibir_alteracao_pesquisa_fechada(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.trg_proibir_alteracao_pesquisa_fechada() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_autorizado VARCHAR(10);
BEGIN
    -- Lê variável transitória de sessão (retorna NULL se não definida)
    v_autorizado := current_setting('app.autorizar_desbloqueio_master', true);

    -- Bloqueio estrito de DELETE
    IF TG_OP = 'DELETE' THEN
        IF OLD.is_bloqueada = TRUE THEN
            RAISE EXCEPTION 'Ação negada: A pesquisa ID % está lacrada e não pode ser excluída.', OLD.id_pesquisa;
        END IF;
        RETURN OLD;
    END IF;

    -- Controle de UPDATE
    IF TG_OP = 'UPDATE' THEN
        -- Caso especial: Transição de Desbloqueio autorizada pelo procedimento master
        IF OLD.is_bloqueada = TRUE AND NEW.is_bloqueada = FALSE THEN
            IF v_autorizado = 'TRUE' THEN
                RETURN NEW; -- Permite o desbloqueio
            ELSE
                RAISE EXCEPTION 'Ação negada: Desbloqueio não autorizado. Utilize o procedimento oficial com a Chave Master.';
            END IF;
        END IF;

        -- Se a pesquisa já está bloqueada e não é um desbloqueio autorizado, rejeita
        IF OLD.is_bloqueada = TRUE THEN
            RAISE EXCEPTION 'Ação negada: A pesquisa ID % está lacrada desde %. Nenhuma coluna pode ser modificada.', 
                OLD.id_pesquisa, OLD.fechada_em;
        END IF;

        -- Bloqueio ordinário: quando a pesquisa está sendo lacrada
        IF NEW.is_bloqueada = TRUE AND OLD.is_bloqueada = FALSE THEN
            NEW.fechada_em := COALESCE(NEW.fechada_em, CURRENT_TIMESTAMP);
            NEW.status := 'concluida';
        END IF;

        RETURN NEW;
    END IF;

    RETURN NULL;
END;
$$;


ALTER FUNCTION public.trg_proibir_alteracao_pesquisa_fechada() OWNER TO postgres;

--
-- Name: trg_set_atualizado_em(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.trg_set_atualizado_em() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    NEW.atualizado_em := CURRENT_TIMESTAMP;
    RETURN NEW;
END;
$$;


ALTER FUNCTION public.trg_set_atualizado_em() OWNER TO postgres;

--
-- Name: trg_sincronizar_dados_eleitorado_base(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.trg_sincronizar_dados_eleitorado_base() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    -- 1. Se o dado for a nível de bairro, atualiza a tabela Bairros_IBGE
    IF NEW.id_bairro IS NOT NULL THEN
        UPDATE geo_bairros_ibge
        SET 
            eleitorado_total = NEW.quantidade_eleitores,
            populacao_total = COALESCE(NEW.populacao_ibge, populacao_total)
        WHERE id_bairro = NEW.id_bairro;
        
    -- 2. Se o dado for consolidado municipal (id_bairro IS NULL)
    ELSE
        UPDATE geo_municipios
        SET 
            eleitorado_total = NEW.quantidade_eleitores,
            populacao_total = COALESCE(NEW.populacao_ibge, populacao_total)
        WHERE id_municipio = NEW.id_municipio;
    END IF;

    RETURN NEW;
END;
$$;


ALTER FUNCTION public.trg_sincronizar_dados_eleitorado_base() OWNER TO postgres;

--
-- Name: trg_validar_cardinalidade_respostas(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.trg_validar_cardinalidade_respostas() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_tipo_questao VARCHAR(30);
    v_max_selecoes INT;
    v_qtd_existente INT;
    v_tem_especial BOOLEAN;
    v_tem_nominal BOOLEAN;
BEGIN
    SELECT p.tipo_questao, qp.max_selecoes
    INTO v_tipo_questao, v_max_selecoes
    FROM form_questionario_perguntas qp
    INNER JOIN form_perguntas p ON qp.id_pergunta = p.id_pergunta
    WHERE qp.id_questionario_pergunta = NEW.id_questionario_pergunta;

    -- Define teto = 1 automaticamente se a pergunta for de escolha única
    IF v_tipo_questao = 'unica_escolha' THEN
        v_max_selecoes := 1;
    END IF;

    -- Conta respostas já gravadas para esta pergunta nesta entrevista
    SELECT 
        COUNT(*),
        BOOL_OR(codigo_especial IS NOT NULL),
        BOOL_OR(codigo_especial IS NULL)
    INTO v_qtd_existente, v_tem_especial, v_tem_nominal
    FROM campo_respostas
    WHERE id_questionario_pessoa = NEW.id_questionario_pessoa
      AND id_questionario_pergunta = NEW.id_questionario_pergunta
      AND id_resposta IS DISTINCT FROM NEW.id_resposta;

    -- Regra 1: Valida teto máximo de seleções
    IF v_max_selecoes IS NOT NULL AND (v_qtd_existente + 1) > v_max_selecoes THEN
        RAISE EXCEPTION 'Limite de seleções excedido: esta pergunta permite no máximo % opção(ões).', v_max_selecoes;
    END IF;

    -- Regra 2: Impede misturar voto em candidato com Branco/Nulo/Não Sabe na mesma pergunta
    IF (NEW.codigo_especial IS NOT NULL AND COALESCE(v_tem_nominal, FALSE)) OR
       (NEW.codigo_especial IS NULL AND COALESCE(v_tem_especial, FALSE)) THEN
        RAISE EXCEPTION 'Inconsistência na resposta: não é permitido combinar escolha de candidato com opções especiais (Branco/Nulo/Não Sabe).';
    END IF;

    RETURN NEW;
END;
$$;


ALTER FUNCTION public.trg_validar_cardinalidade_respostas() OWNER TO postgres;

--
-- Name: trg_validar_despacho_tse(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.trg_validar_despacho_tse() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF (
        NEW.tse_status IS DISTINCT FROM OLD.tse_status
        OR NEW.numero_registro_tse IS DISTINCT FROM OLD.numero_registro_tse
        OR NEW.is_bloqueada IS DISTINCT FROM OLD.is_bloqueada
    ) THEN
        IF NOT fn_tem_permissao('tse.despachar') THEN
            RAISE EXCEPTION 'Acesso Negado (RBAC): Apenas usuários com perfil Administrador podem aprovar, lacrar ou despachar pesquisas para o TSE.';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;


ALTER FUNCTION public.trg_validar_despacho_tse() OWNER TO postgres;

--
-- Name: trg_validar_eleitorado_amostra(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.trg_validar_eleitorado_amostra() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_id_bairro INT;
    v_id_municipio INT;
BEGIN
    IF NEW.id_eleitorado_tse IS NOT NULL THEN
        SELECT id_bairro, id_municipio 
        INTO v_id_bairro, v_id_municipio
        FROM geo_eleitorado_tse
        WHERE id_eleitorado_tse = NEW.id_eleitorado_tse;

        IF v_id_bairro IS NOT NULL THEN
            RAISE EXCEPTION 'A referência da amostra deve ser o registro consolidado do município (id_bairro NULL), e não um bairro individual.';
        END IF;

        IF v_id_municipio <> NEW.id_municipio THEN
            RAISE EXCEPTION 'Inconsistência territorial: O registro de eleitorado (Município %) não pertence ao mesmo município da Amostra (Município %).',
                v_id_municipio, NEW.id_municipio;
        END IF;
    END IF;

    RETURN NEW;
END;
$$;


ALTER FUNCTION public.trg_validar_eleitorado_amostra() OWNER TO postgres;

SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: pesq_amostras_cotas; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.pesq_amostras_cotas (
    id_cota integer CONSTRAINT amostras_cotas_id_cota_not_null NOT NULL,
    id_amostra_dimensao integer CONSTRAINT amostras_cotas_id_amostra_dimensao_not_null NOT NULL,
    id_bairro integer CONSTRAINT amostras_cotas_id_bairro_not_null NOT NULL,
    categoria character varying(60) CONSTRAINT amostras_cotas_categoria_not_null NOT NULL,
    percentual_meta numeric(5,2) CONSTRAINT amostras_cotas_percentual_meta_not_null NOT NULL,
    quantidade_meta integer CONSTRAINT amostras_cotas_quantidade_meta_not_null NOT NULL,
    quantidade_coletada integer DEFAULT 0 CONSTRAINT amostras_cotas_quantidade_coletada_not_null NOT NULL,
    id_organizacao integer CONSTRAINT amostras_cotas_id_organizacao_not_null NOT NULL,
    CONSTRAINT amostras_cotas_percentual_meta_check CHECK (((percentual_meta >= (0)::numeric) AND (percentual_meta <= (100)::numeric))),
    CONSTRAINT amostras_cotas_quantidade_coletada_check CHECK ((quantidade_coletada >= 0)),
    CONSTRAINT amostras_cotas_quantidade_meta_check CHECK ((quantidade_meta >= 0))
);

ALTER TABLE ONLY public.pesq_amostras_cotas FORCE ROW LEVEL SECURITY;


ALTER TABLE public.pesq_amostras_cotas OWNER TO postgres;

--
-- Name: amostras_cotas_id_cota_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.amostras_cotas_id_cota_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.amostras_cotas_id_cota_seq OWNER TO postgres;

--
-- Name: amostras_cotas_id_cota_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.amostras_cotas_id_cota_seq OWNED BY public.pesq_amostras_cotas.id_cota;


--
-- Name: pesq_amostras_dimensao; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.pesq_amostras_dimensao (
    id_amostra_dimensao integer CONSTRAINT amostras_dimensao_id_amostra_dimensao_not_null NOT NULL,
    id_amostra integer CONSTRAINT amostras_dimensao_id_amostra_not_null NOT NULL,
    nome_dimensao character varying(50) CONSTRAINT amostras_dimensao_nome_dimensao_not_null NOT NULL,
    fonte_dados character varying(60) DEFAULT 'Estatísticas TSE 2026'::character varying CONSTRAINT amostras_dimensao_fonte_dados_not_null NOT NULL,
    obrigatoria boolean DEFAULT true CONSTRAINT amostras_dimensao_obrigatoria_not_null NOT NULL,
    ordem_exibicao integer DEFAULT 1 CONSTRAINT amostras_dimensao_ordem_exibicao_not_null NOT NULL,
    id_organizacao integer CONSTRAINT amostras_dimensao_id_organizacao_not_null NOT NULL
);

ALTER TABLE ONLY public.pesq_amostras_dimensao FORCE ROW LEVEL SECURITY;


ALTER TABLE public.pesq_amostras_dimensao OWNER TO postgres;

--
-- Name: amostras_dimensao_id_amostra_dimensao_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.amostras_dimensao_id_amostra_dimensao_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.amostras_dimensao_id_amostra_dimensao_seq OWNER TO postgres;

--
-- Name: amostras_dimensao_id_amostra_dimensao_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.amostras_dimensao_id_amostra_dimensao_seq OWNED BY public.pesq_amostras_dimensao.id_amostra_dimensao;


--
-- Name: pesq_amostras; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.pesq_amostras (
    id_amostra integer CONSTRAINT amostras_id_amostra_not_null NOT NULL,
    id_municipio integer CONSTRAINT amostras_id_municipio_not_null NOT NULL,
    descricao character varying(150) CONSTRAINT amostras_descricao_not_null NOT NULL,
    nivel_confianca numeric(5,2) DEFAULT 95.00 CONSTRAINT amostras_nivel_confianca_not_null NOT NULL,
    margem_erro numeric(4,2) CONSTRAINT amostras_margem_erro_not_null NOT NULL,
    proporcao_esperada numeric(3,2) DEFAULT 0.50 CONSTRAINT amostras_proporcao_esperada_not_null NOT NULL,
    populacao_universo integer CONSTRAINT amostras_populacao_universo_not_null NOT NULL,
    z_score numeric(5,3) CONSTRAINT amostras_z_score_not_null NOT NULL,
    tamanho_amostral integer DEFAULT 0 CONSTRAINT amostras_tamanho_amostral_not_null NOT NULL,
    metodo_alocacao character varying(30) DEFAULT 'proporcional'::character varying CONSTRAINT amostras_metodo_alocacao_not_null NOT NULL,
    calculado_em timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    id_eleitorado_tse integer,
    id_organizacao integer CONSTRAINT amostras_id_organizacao_not_null NOT NULL,
    CONSTRAINT amostras_margem_erro_check CHECK (((margem_erro > (0)::numeric) AND (margem_erro <= 10.00))),
    CONSTRAINT amostras_nivel_confianca_check CHECK ((nivel_confianca = ANY (ARRAY[90.00, 95.00, 99.00]))),
    CONSTRAINT amostras_populacao_universo_check CHECK ((populacao_universo > 0))
);

ALTER TABLE ONLY public.pesq_amostras FORCE ROW LEVEL SECURITY;


ALTER TABLE public.pesq_amostras OWNER TO postgres;

--
-- Name: amostras_id_amostra_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.amostras_id_amostra_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.amostras_id_amostra_seq OWNER TO postgres;

--
-- Name: amostras_id_amostra_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.amostras_id_amostra_seq OWNED BY public.pesq_amostras.id_amostra;


--
-- Name: campo_atribuicao_pesquisadores; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.campo_atribuicao_pesquisadores (
    id_atribuicao integer CONSTRAINT atribuicao_pesquisadores_id_atribuicao_not_null NOT NULL,
    id_pesquisa integer CONSTRAINT atribuicao_pesquisadores_id_pesquisa_not_null NOT NULL,
    id_profissional integer CONSTRAINT atribuicao_pesquisadores_id_profissional_not_null NOT NULL,
    id_bairro integer CONSTRAINT atribuicao_pesquisadores_id_bairro_not_null NOT NULL,
    lote_setor character varying(50) DEFAULT 'Geral'::character varying CONSTRAINT atribuicao_pesquisadores_lote_setor_not_null NOT NULL,
    meta_entrevistas integer CONSTRAINT atribuicao_pesquisadores_meta_entrevistas_not_null NOT NULL,
    data_inicio date CONSTRAINT atribuicao_pesquisadores_data_inicio_not_null NOT NULL,
    data_limite date CONSTRAINT atribuicao_pesquisadores_data_limite_not_null NOT NULL,
    status_atribuicao character varying(20) DEFAULT 'ativa'::character varying CONSTRAINT atribuicao_pesquisadores_status_atribuicao_not_null NOT NULL,
    id_organizacao integer CONSTRAINT atribuicao_pesquisadores_id_organizacao_not_null NOT NULL,
    CONSTRAINT atribuicao_pesquisadores_meta_entrevistas_check CHECK ((meta_entrevistas >= 0)),
    CONSTRAINT atribuicao_pesquisadores_status_atribuicao_check CHECK (((status_atribuicao)::text = ANY (ARRAY[('ativa'::character varying)::text, ('concluida'::character varying)::text, ('cancelada'::character varying)::text])))
);

ALTER TABLE ONLY public.campo_atribuicao_pesquisadores FORCE ROW LEVEL SECURITY;


ALTER TABLE public.campo_atribuicao_pesquisadores OWNER TO postgres;

--
-- Name: atribuicao_pesquisadores_id_atribuicao_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.atribuicao_pesquisadores_id_atribuicao_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.atribuicao_pesquisadores_id_atribuicao_seq OWNER TO postgres;

--
-- Name: atribuicao_pesquisadores_id_atribuicao_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.atribuicao_pesquisadores_id_atribuicao_seq OWNED BY public.campo_atribuicao_pesquisadores.id_atribuicao;


--
-- Name: geo_bairros_ibge; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.geo_bairros_ibge (
    id_bairro integer CONSTRAINT bairros_ibge_id_bairro_not_null NOT NULL,
    id_municipio integer CONSTRAINT bairros_ibge_id_municipio_not_null NOT NULL,
    id_regiao_zona integer CONSTRAINT bairros_ibge_id_regiao_zona_not_null NOT NULL,
    codigo_bairro_ibge character varying(20),
    nome_bairro character varying(100) CONSTRAINT bairros_ibge_nome_bairro_not_null NOT NULL,
    populacao_total integer DEFAULT 0 CONSTRAINT bairros_ibge_populacao_total_not_null NOT NULL,
    eleitorado_total integer,
    renda_media_domiciliar numeric(10,2),
    ativo boolean DEFAULT true CONSTRAINT bairros_ibge_ativo_not_null NOT NULL,
    CONSTRAINT bairros_ibge_eleitorado_total_check CHECK ((eleitorado_total >= 0)),
    CONSTRAINT bairros_ibge_populacao_total_check CHECK ((populacao_total >= 0))
);


ALTER TABLE public.geo_bairros_ibge OWNER TO postgres;

--
-- Name: bairros_ibge_id_bairro_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.bairros_ibge_id_bairro_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.bairros_ibge_id_bairro_seq OWNER TO postgres;

--
-- Name: bairros_ibge_id_bairro_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.bairros_ibge_id_bairro_seq OWNED BY public.geo_bairros_ibge.id_bairro;


--
-- Name: campo_historico_reatribuicao_questionarios; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.campo_historico_reatribuicao_questionarios (
    id_historico_reatribuicao bigint CONSTRAINT historico_reatribuicao_quest_id_historico_reatribuicao_not_null NOT NULL,
    id_questionario_pessoa bigint CONSTRAINT historico_reatribuicao_question_id_questionario_pessoa_not_null NOT NULL,
    id_pesquisador_anterior integer CONSTRAINT historico_reatribuicao_questio_id_pesquisador_anterior_not_null NOT NULL,
    id_pesquisador_novo integer CONSTRAINT historico_reatribuicao_questionari_id_pesquisador_novo_not_null NOT NULL,
    id_usuario_autorizador integer CONSTRAINT historico_reatribuicao_question_id_usuario_autorizador_not_null NOT NULL,
    motivo text CONSTRAINT historico_reatribuicao_questionarios_motivo_not_null NOT NULL,
    data_reatribuicao timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    id_organizacao integer CONSTRAINT historico_reatribuicao_questionarios_id_organizacao_not_null NOT NULL,
    CONSTRAINT chk_reatrib_pesquisadores_distintos CHECK ((id_pesquisador_anterior <> id_pesquisador_novo))
);

ALTER TABLE ONLY public.campo_historico_reatribuicao_questionarios FORCE ROW LEVEL SECURITY;


ALTER TABLE public.campo_historico_reatribuicao_questionarios OWNER TO postgres;

--
-- Name: campo_pessoas; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.campo_pessoas (
    id_pessoa integer CONSTRAINT pessoas_id_pessoa_not_null NOT NULL,
    nome character varying(100),
    sexo character(1) CONSTRAINT pessoas_sexo_not_null NOT NULL,
    faixa_etaria character varying(20) CONSTRAINT pessoas_faixa_etaria_not_null NOT NULL,
    escolaridade character varying(30) CONSTRAINT pessoas_escolaridade_not_null NOT NULL,
    faixa_renda character varying(30) CONSTRAINT pessoas_faixa_renda_not_null NOT NULL,
    religiao character varying(30),
    bairro_distrito character varying(100) CONSTRAINT pessoas_bairro_distrito_not_null NOT NULL,
    regiao_geografica character varying(50) CONSTRAINT pessoas_regiao_geografica_not_null NOT NULL,
    id_bairro integer,
    id_organizacao integer CONSTRAINT pessoas_id_organizacao_not_null NOT NULL,
    CONSTRAINT pessoas_sexo_check CHECK ((sexo = ANY (ARRAY['M'::bpchar, 'F'::bpchar])))
);

ALTER TABLE ONLY public.campo_pessoas FORCE ROW LEVEL SECURITY;


ALTER TABLE public.campo_pessoas OWNER TO postgres;

--
-- Name: campo_profissionais; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.campo_profissionais (
    id_profissional integer CONSTRAINT profissionais_id_profissional_not_null NOT NULL,
    nome character varying(100) CONSTRAINT profissionais_nome_not_null NOT NULL,
    registro_profissional character varying(30),
    cpf_cnpj character varying(20) CONSTRAINT profissionais_cpf_cnpj_not_null NOT NULL,
    especialidade character varying(50) CONSTRAINT profissionais_especialidade_not_null NOT NULL,
    tipo_profissional character varying(30) DEFAULT 'pesquisador_campo'::character varying CONSTRAINT profissionais_tipo_profissional_not_null NOT NULL,
    telefone character varying(20),
    ativo boolean DEFAULT true CONSTRAINT profissionais_ativo_not_null NOT NULL,
    id_organizacao integer CONSTRAINT profissionais_id_organizacao_not_null NOT NULL,
    CONSTRAINT profissionais_tipo_profissional_check CHECK (((tipo_profissional)::text = ANY (ARRAY[('estatistico_responsavel'::character varying)::text, ('supervisor_campo'::character varying)::text, ('pesquisador_campo'::character varying)::text, ('analista_dados'::character varying)::text])))
);

ALTER TABLE ONLY public.campo_profissionais FORCE ROW LEVEL SECURITY;


ALTER TABLE public.campo_profissionais OWNER TO postgres;

--
-- Name: campo_questionarios_pessoas; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.campo_questionarios_pessoas (
    id_questionario_pessoa bigint CONSTRAINT questionarios_pessoas_id_questionario_pessoa_not_null NOT NULL,
    id_questionario integer CONSTRAINT questionarios_pessoas_id_questionario_not_null NOT NULL,
    id_pesquisa integer CONSTRAINT questionarios_pessoas_id_pesquisa_not_null NOT NULL,
    id_pessoa integer CONSTRAINT questionarios_pessoas_id_pessoa_not_null NOT NULL,
    data_resposta timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    latitude_coleta numeric(10,8),
    longitude_coleta numeric(11,8),
    peso_amostral numeric(8,6) DEFAULT 1.000000 CONSTRAINT questionarios_pessoas_peso_amostral_not_null NOT NULL,
    duracao_segundos integer,
    status_auditoria character varying(20) DEFAULT 'aprovada'::character varying CONSTRAINT questionarios_pessoas_status_auditoria_not_null NOT NULL,
    id_pesquisador integer,
    id_organizacao integer CONSTRAINT questionarios_pessoas_id_organizacao_not_null NOT NULL,
    CONSTRAINT questionarios_pessoas_status_auditoria_check CHECK (((status_auditoria)::text = ANY (ARRAY[('aprovada'::character varying)::text, ('suspeita'::character varying)::text, ('descartada'::character varying)::text])))
);

ALTER TABLE ONLY public.campo_questionarios_pessoas FORCE ROW LEVEL SECURITY;


ALTER TABLE public.campo_questionarios_pessoas OWNER TO postgres;

--
-- Name: campo_respostas; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.campo_respostas (
    id_resposta bigint CONSTRAINT respostas_id_resposta_not_null NOT NULL,
    id_questionario_pessoa bigint CONSTRAINT respostas_id_questionario_pessoa_not_null NOT NULL,
    id_questionario_pergunta integer CONSTRAINT respostas_id_questionario_pergunta_not_null NOT NULL,
    id_opcao integer,
    id_candidato_produto integer,
    id_item_bateria integer,
    id_cenario integer,
    tipo_registro character varying(25) CONSTRAINT respostas_tipo_registro_not_null NOT NULL,
    codigo_especial character varying(20),
    valor_texto text,
    tempo_resposta_ms integer,
    id_organizacao integer CONSTRAINT respostas_id_organizacao_not_null NOT NULL,
    CONSTRAINT respostas_codigo_especial_check CHECK (((codigo_especial)::text = ANY (ARRAY[('branco'::character varying)::text, ('nulo'::character varying)::text, ('nao_sabe'::character varying)::text, ('nao_respondeu'::character varying)::text]))),
    CONSTRAINT respostas_tipo_registro_check CHECK (((tipo_registro)::text = ANY (ARRAY[('voto_direto'::character varying)::text, ('rejeicao'::character varying)::text, ('likert'::character varying)::text, ('aprovacao'::character varying)::text, ('texto'::character varying)::text])))
);

ALTER TABLE ONLY public.campo_respostas FORCE ROW LEVEL SECURITY;


ALTER TABLE public.campo_respostas OWNER TO postgres;

--
-- Name: campo_transferencias_atribuicao; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.campo_transferencias_atribuicao (
    id_transferencia integer CONSTRAINT transferencias_atribuicao_id_transferencia_not_null NOT NULL,
    id_pesquisa integer CONSTRAINT transferencias_atribuicao_id_pesquisa_not_null NOT NULL,
    id_atribuicao_origem integer CONSTRAINT transferencias_atribuicao_id_atribuicao_origem_not_null NOT NULL,
    id_atribuicao_destino integer,
    id_pesquisador_origem integer CONSTRAINT transferencias_atribuicao_id_pesquisador_origem_not_null NOT NULL,
    id_pesquisador_destino integer CONSTRAINT transferencias_atribuicao_id_pesquisador_destino_not_null NOT NULL,
    id_autorizador integer CONSTRAINT transferencias_atribuicao_id_autorizador_not_null NOT NULL,
    quantidade_transferida integer CONSTRAINT transferencias_atribuicao_quantidade_transferida_not_null NOT NULL,
    motivo text CONSTRAINT transferencias_atribuicao_motivo_not_null NOT NULL,
    data_transferencia timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    id_organizacao integer CONSTRAINT transferencias_atribuicao_id_organizacao_not_null NOT NULL,
    CONSTRAINT chk_pesquisadores_distintos CHECK ((id_pesquisador_origem <> id_pesquisador_destino)),
    CONSTRAINT transferencias_atribuicao_quantidade_transferida_check CHECK ((quantidade_transferida > 0))
);

ALTER TABLE ONLY public.campo_transferencias_atribuicao FORCE ROW LEVEL SECURITY;


ALTER TABLE public.campo_transferencias_atribuicao OWNER TO postgres;

--
-- Name: pesq_candidatos_produtos; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.pesq_candidatos_produtos (
    id_candidato_produto integer CONSTRAINT candidatos_produtos_id_candidato_produto_not_null NOT NULL,
    nome_urna_comercial character varying(100) CONSTRAINT candidatos_produtos_nome_urna_comercial_not_null NOT NULL,
    nome_completo_razao character varying(200) CONSTRAINT candidatos_produtos_nome_completo_razao_not_null NOT NULL,
    tipo character varying(20) CONSTRAINT candidatos_produtos_tipo_not_null NOT NULL,
    numero_partido integer,
    sigla_partido_marca character varying(30),
    cargo_categoria character varying(50) CONSTRAINT candidatos_produtos_cargo_categoria_not_null NOT NULL,
    ativo boolean DEFAULT true CONSTRAINT candidatos_produtos_ativo_not_null NOT NULL,
    foto_url text,
    cor_hex character varying(7),
    id_organizacao integer CONSTRAINT candidatos_produtos_id_organizacao_not_null NOT NULL,
    CONSTRAINT candidatos_produtos_tipo_check CHECK (((tipo)::text = ANY (ARRAY[('candidato'::character varying)::text, ('produto'::character varying)::text])))
);

ALTER TABLE ONLY public.pesq_candidatos_produtos FORCE ROW LEVEL SECURITY;


ALTER TABLE public.pesq_candidatos_produtos OWNER TO postgres;

--
-- Name: candidatos_produtos_id_candidato_produto_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.candidatos_produtos_id_candidato_produto_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.candidatos_produtos_id_candidato_produto_seq OWNER TO postgres;

--
-- Name: candidatos_produtos_id_candidato_produto_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.candidatos_produtos_id_candidato_produto_seq OWNED BY public.pesq_candidatos_produtos.id_candidato_produto;


--
-- Name: pesq_cenario_candidatos; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.pesq_cenario_candidatos (
    id_cenario_candidato integer CONSTRAINT cenario_candidatos_id_cenario_candidato_not_null NOT NULL,
    id_cenario integer CONSTRAINT cenario_candidatos_id_cenario_not_null NOT NULL,
    id_candidato_produto integer CONSTRAINT cenario_candidatos_id_candidato_produto_not_null NOT NULL,
    ordem_apresentacao integer CONSTRAINT cenario_candidatos_ordem_apresentacao_not_null NOT NULL,
    id_organizacao integer CONSTRAINT cenario_candidatos_id_organizacao_not_null NOT NULL
);

ALTER TABLE ONLY public.pesq_cenario_candidatos FORCE ROW LEVEL SECURITY;


ALTER TABLE public.pesq_cenario_candidatos OWNER TO postgres;

--
-- Name: cenario_candidatos_id_cenario_candidato_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.cenario_candidatos_id_cenario_candidato_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.cenario_candidatos_id_cenario_candidato_seq OWNER TO postgres;

--
-- Name: cenario_candidatos_id_cenario_candidato_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.cenario_candidatos_id_cenario_candidato_seq OWNED BY public.pesq_cenario_candidatos.id_cenario_candidato;


--
-- Name: pesq_cenarios_pesquisa; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.pesq_cenarios_pesquisa (
    id_cenario integer CONSTRAINT cenarios_pesquisa_id_cenario_not_null NOT NULL,
    id_pesquisa integer CONSTRAINT cenarios_pesquisa_id_pesquisa_not_null NOT NULL,
    identificador character varying(80) CONSTRAINT cenarios_pesquisa_identificador_not_null NOT NULL,
    tipo_cenario character varying(30) CONSTRAINT cenarios_pesquisa_tipo_cenario_not_null NOT NULL,
    id_organizacao integer CONSTRAINT cenarios_pesquisa_id_organizacao_not_null NOT NULL,
    ativo boolean DEFAULT true CONSTRAINT cenarios_pesquisa_ativo_not_null NOT NULL,
    CONSTRAINT cenarios_pesquisa_tipo_cenario_check CHECK (((tipo_cenario)::text = ANY (ARRAY[('espontaneo'::character varying)::text, ('estimulado'::character varying)::text, ('confronto_direto'::character varying)::text, ('rejeicao'::character varying)::text])))
);

ALTER TABLE ONLY public.pesq_cenarios_pesquisa FORCE ROW LEVEL SECURITY;


ALTER TABLE public.pesq_cenarios_pesquisa OWNER TO postgres;

--
-- Name: cenarios_pesquisa_id_cenario_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.cenarios_pesquisa_id_cenario_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.cenarios_pesquisa_id_cenario_seq OWNER TO postgres;

--
-- Name: cenarios_pesquisa_id_cenario_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.cenarios_pesquisa_id_cenario_seq OWNED BY public.pesq_cenarios_pesquisa.id_cenario;


--
-- Name: geo_demografia_ibge; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.geo_demografia_ibge (
    id_demografia integer CONSTRAINT demografia_ibge_id_demografia_not_null NOT NULL,
    id_municipio integer CONSTRAINT demografia_ibge_id_municipio_not_null NOT NULL,
    id_bairro integer,
    dimensao character varying(30) CONSTRAINT demografia_ibge_dimensao_not_null NOT NULL,
    categoria character varying(50) CONSTRAINT demografia_ibge_categoria_not_null NOT NULL,
    populacao_absoluta integer CONSTRAINT demografia_ibge_populacao_absoluta_not_null NOT NULL,
    percentual_universo numeric(6,4) CONSTRAINT demografia_ibge_percentual_universo_not_null NOT NULL,
    fonte character varying(50) DEFAULT 'Censo IBGE 2022'::character varying CONSTRAINT demografia_ibge_fonte_not_null NOT NULL,
    id_organizacao integer,
    CONSTRAINT demografia_ibge_populacao_absoluta_check CHECK ((populacao_absoluta >= 0))
);

ALTER TABLE ONLY public.geo_demografia_ibge FORCE ROW LEVEL SECURITY;


ALTER TABLE public.geo_demografia_ibge OWNER TO postgres;

--
-- Name: demografia_ibge_id_demografia_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.demografia_ibge_id_demografia_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.demografia_ibge_id_demografia_seq OWNER TO postgres;

--
-- Name: demografia_ibge_id_demografia_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.demografia_ibge_id_demografia_seq OWNED BY public.geo_demografia_ibge.id_demografia;


--
-- Name: geo_eleitorado_tse; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.geo_eleitorado_tse (
    id_eleitorado_tse integer CONSTRAINT eleitorado_tse_id_eleitorado_tse_not_null NOT NULL,
    id_municipio integer CONSTRAINT eleitorado_tse_id_municipio_not_null NOT NULL,
    id_bairro integer,
    ano_referencia integer CONSTRAINT eleitorado_tse_ano_referencia_not_null NOT NULL,
    mes_referencia smallint CONSTRAINT eleitorado_tse_mes_referencia_not_null NOT NULL,
    zona_eleitoral character varying(10),
    secao_eleitoral character varying(10),
    quantidade_eleitores integer CONSTRAINT eleitorado_tse_quantidade_eleitores_not_null NOT NULL,
    eleitores_biometria integer DEFAULT 0 CONSTRAINT eleitorado_tse_eleitores_biometria_not_null NOT NULL,
    populacao_ibge integer,
    ano_censo_ibge integer,
    tipo_captura character varying(20) CONSTRAINT eleitorado_tse_tipo_captura_not_null NOT NULL,
    fonte_endpoint character varying(255),
    id_usuario_captura integer,
    data_captura timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    hash_origem character varying(64),
    id_organizacao integer,
    CONSTRAINT chk_auditoria_captura CHECK (((((tipo_captura)::text = 'manual'::text) AND (id_usuario_captura IS NOT NULL)) OR (((tipo_captura)::text = 'automatica'::text) AND (fonte_endpoint IS NOT NULL)))),
    CONSTRAINT eleitorado_tse_eleitores_biometria_check CHECK ((eleitores_biometria >= 0)),
    CONSTRAINT eleitorado_tse_mes_referencia_check CHECK (((mes_referencia >= 1) AND (mes_referencia <= 12))),
    CONSTRAINT eleitorado_tse_populacao_ibge_check CHECK ((populacao_ibge >= 0)),
    CONSTRAINT eleitorado_tse_quantidade_eleitores_check CHECK ((quantidade_eleitores >= 0)),
    CONSTRAINT eleitorado_tse_tipo_captura_check CHECK (((tipo_captura)::text = ANY (ARRAY[('automatica'::character varying)::text, ('manual'::character varying)::text])))
);

ALTER TABLE ONLY public.geo_eleitorado_tse FORCE ROW LEVEL SECURITY;


ALTER TABLE public.geo_eleitorado_tse OWNER TO postgres;

--
-- Name: eleitorado_tse_id_eleitorado_tse_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.eleitorado_tse_id_eleitorado_tse_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.eleitorado_tse_id_eleitorado_tse_seq OWNER TO postgres;

--
-- Name: eleitorado_tse_id_eleitorado_tse_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.eleitorado_tse_id_eleitorado_tse_seq OWNED BY public.geo_eleitorado_tse.id_eleitorado_tse;


--
-- Name: geo_estados; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.geo_estados (
    id_estado integer CONSTRAINT estados_id_estado_not_null NOT NULL,
    codigo_ibge smallint CONSTRAINT estados_codigo_ibge_not_null NOT NULL,
    sigla character(2) CONSTRAINT estados_sigla_not_null NOT NULL,
    nome character varying(50) CONSTRAINT estados_nome_not_null NOT NULL,
    regiao character varying(20) CONSTRAINT estados_regiao_not_null NOT NULL,
    populacao_total integer DEFAULT 0 CONSTRAINT estados_populacao_total_not_null NOT NULL,
    eleitorado_total integer DEFAULT 0 CONSTRAINT estados_eleitorado_total_not_null NOT NULL,
    CONSTRAINT estados_eleitorado_total_check CHECK ((eleitorado_total >= 0)),
    CONSTRAINT estados_populacao_total_check CHECK ((populacao_total >= 0)),
    CONSTRAINT estados_regiao_check CHECK (((regiao)::text = ANY (ARRAY[('Norte'::character varying)::text, ('Nordeste'::character varying)::text, ('Centro-Oeste'::character varying)::text, ('Sudeste'::character varying)::text, ('Sul'::character varying)::text])))
);


ALTER TABLE public.geo_estados OWNER TO postgres;

--
-- Name: estados_id_estado_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.estados_id_estado_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.estados_id_estado_seq OWNER TO postgres;

--
-- Name: estados_id_estado_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.estados_id_estado_seq OWNED BY public.geo_estados.id_estado;


--
-- Name: form_opcoes_resposta; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.form_opcoes_resposta (
    id_opcao integer CONSTRAINT opcoes_resposta_id_opcao_not_null NOT NULL,
    id_grupo_opcao integer CONSTRAINT opcoes_resposta_id_grupo_opcao_not_null NOT NULL,
    rotulo character varying(100) CONSTRAINT opcoes_resposta_rotulo_not_null NOT NULL,
    codigo_valor integer,
    ordem_exibicao integer CONSTRAINT opcoes_resposta_ordem_exibicao_not_null NOT NULL,
    eh_neutro_invalido boolean DEFAULT false CONSTRAINT opcoes_resposta_eh_neutro_invalido_not_null NOT NULL,
    cor_hex character varying(7),
    ativo boolean DEFAULT true CONSTRAINT opcoes_resposta_ativo_not_null NOT NULL,
    id_organizacao integer CONSTRAINT opcoes_resposta_id_organizacao_not_null NOT NULL
);

ALTER TABLE ONLY public.form_opcoes_resposta FORCE ROW LEVEL SECURITY;


ALTER TABLE public.form_opcoes_resposta OWNER TO postgres;

--
-- Name: form_perguntas; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.form_perguntas (
    id_pergunta integer CONSTRAINT perguntas_id_pergunta_not_null NOT NULL,
    identificador_tecnico character varying(50) CONSTRAINT perguntas_identificador_tecnico_not_null NOT NULL,
    enunciado text CONSTRAINT perguntas_enunciado_not_null NOT NULL,
    tipo_questao character varying(30) CONSTRAINT perguntas_tipo_questao_not_null NOT NULL,
    id_grupo_opcao integer,
    id_organizacao integer CONSTRAINT perguntas_id_organizacao_not_null NOT NULL,
    CONSTRAINT perguntas_tipo_questao_check CHECK (((tipo_questao)::text = ANY (ARRAY[('unica_escolha'::character varying)::text, ('multipla_escolha'::character varying)::text, ('matriz_bateria'::character varying)::text, ('ranking'::character varying)::text, ('texto_livre'::character varying)::text])))
);

ALTER TABLE ONLY public.form_perguntas FORCE ROW LEVEL SECURITY;


ALTER TABLE public.form_perguntas OWNER TO postgres;

--
-- Name: form_perguntas_grupos_opcoes; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.form_perguntas_grupos_opcoes (
    id_grupo_opcao integer CONSTRAINT grupos_opcoes_id_grupo_opcao_not_null NOT NULL,
    nome_grupo character varying(100) CONSTRAINT grupos_opcoes_nome_grupo_not_null NOT NULL,
    tipo_escala character varying(50) CONSTRAINT grupos_opcoes_tipo_escala_not_null NOT NULL,
    descricao text,
    criado_em timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    id_organizacao integer CONSTRAINT grupos_opcoes_id_organizacao_not_null NOT NULL
);

ALTER TABLE ONLY public.form_perguntas_grupos_opcoes FORCE ROW LEVEL SECURITY;


ALTER TABLE public.form_perguntas_grupos_opcoes OWNER TO postgres;

--
-- Name: form_perguntas_itens_bateria; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.form_perguntas_itens_bateria (
    id_item_bateria integer CONSTRAINT itens_bateria_id_item_bateria_not_null NOT NULL,
    id_pergunta integer CONSTRAINT itens_bateria_id_pergunta_not_null NOT NULL,
    descricao_item character varying(150) CONSTRAINT itens_bateria_descricao_item_not_null NOT NULL,
    ordem integer CONSTRAINT itens_bateria_ordem_not_null NOT NULL,
    id_organizacao integer CONSTRAINT itens_bateria_id_organizacao_not_null NOT NULL
);

ALTER TABLE ONLY public.form_perguntas_itens_bateria FORCE ROW LEVEL SECURITY;


ALTER TABLE public.form_perguntas_itens_bateria OWNER TO postgres;

--
-- Name: form_questionario_perguntas; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.form_questionario_perguntas (
    id_questionario_pergunta integer CONSTRAINT questionario_perguntas_id_questionario_pergunta_not_null NOT NULL,
    id_questionario integer CONSTRAINT questionario_perguntas_id_questionario_not_null NOT NULL,
    id_pergunta integer CONSTRAINT questionario_perguntas_id_pergunta_not_null NOT NULL,
    id_cenario integer,
    secao_bloco character varying(50) CONSTRAINT questionario_perguntas_secao_bloco_not_null NOT NULL,
    ordem integer CONSTRAINT questionario_perguntas_ordem_not_null NOT NULL,
    obrigatoria boolean DEFAULT true CONSTRAINT questionario_perguntas_obrigatoria_not_null NOT NULL,
    regra_salto_json jsonb,
    rotulo_customizado text,
    formato_exibicao character varying(30) DEFAULT 'lista_vertical'::character varying CONSTRAINT questionario_perguntas_formato_exibicao_not_null NOT NULL,
    randomizar_opcoes boolean DEFAULT false CONSTRAINT questionario_perguntas_randomizar_opcoes_not_null NOT NULL,
    min_selecoes integer DEFAULT 1 CONSTRAINT questionario_perguntas_min_selecoes_not_null NOT NULL,
    max_selecoes integer,
    opcoes_especiais_json jsonb DEFAULT '["branco", "nulo", "nao_sabe"]'::jsonb CONSTRAINT questionario_perguntas_opcoes_especiais_json_not_null NOT NULL,
    id_organizacao integer CONSTRAINT questionario_perguntas_id_organizacao_not_null NOT NULL,
    id_usuario integer,
    CONSTRAINT chk_formato_exibicao_valido CHECK (((formato_exibicao)::text = ANY (ARRAY[('button_radio_group'::character varying)::text, ('disco_digital'::character varying)::text, ('lista_vertical'::character varying)::text, ('grade_fotos'::character varying)::text, ('texto_livre_busca'::character varying)::text]))),
    CONSTRAINT questionario_perguntas_max_selecoes_check CHECK (((max_selecoes IS NULL) OR (max_selecoes >= 1))),
    CONSTRAINT questionario_perguntas_min_selecoes_check CHECK ((min_selecoes >= 1))
);

ALTER TABLE ONLY public.form_questionario_perguntas FORCE ROW LEVEL SECURITY;


ALTER TABLE public.form_questionario_perguntas OWNER TO postgres;

--
-- Name: form_questionarios; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.form_questionarios (
    id_questionario integer CONSTRAINT questionarios_id_questionario_not_null NOT NULL,
    id_pesquisa integer CONSTRAINT questionarios_id_pesquisa_not_null NOT NULL,
    titulo character varying(150) CONSTRAINT questionarios_titulo_not_null NOT NULL,
    codigo_versao character varying(20) DEFAULT 'v1.0'::character varying CONSTRAINT questionarios_codigo_versao_not_null NOT NULL,
    ativo boolean DEFAULT true CONSTRAINT questionarios_ativo_not_null NOT NULL,
    id_organizacao integer CONSTRAINT questionarios_id_organizacao_not_null NOT NULL
);

ALTER TABLE ONLY public.form_questionarios FORCE ROW LEVEL SECURITY;


ALTER TABLE public.form_questionarios OWNER TO postgres;

--
-- Name: geo_municipios; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.geo_municipios (
    id_municipio integer CONSTRAINT municipios_id_municipio_not_null NOT NULL,
    nome character varying(100) CONSTRAINT municipios_nome_not_null NOT NULL,
    codigo_ibge integer CONSTRAINT municipios_codigo_ibge_not_null NOT NULL,
    populacao_total integer DEFAULT 0 CONSTRAINT municipios_populacao_total_not_null NOT NULL,
    eleitorado_total integer,
    id_estado integer CONSTRAINT municipios_id_estado_not_null NOT NULL,
    codigo_tse character varying(16)
);


ALTER TABLE public.geo_municipios OWNER TO postgres;

--
-- Name: geo_regiao_zonas; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.geo_regiao_zonas (
    id_regiao_zona integer CONSTRAINT regiao_zonas_id_regiao_zona_not_null NOT NULL,
    id_municipio integer CONSTRAINT regiao_zonas_id_municipio_not_null NOT NULL,
    nome_regiao character varying(60) CONSTRAINT regiao_zonas_nome_regiao_not_null NOT NULL,
    sigla character varying(10),
    descricao text,
    ativo boolean DEFAULT true CONSTRAINT regiao_zonas_ativo_not_null NOT NULL,
    id_organizacao integer CONSTRAINT regiao_zonas_id_organizacao_not_null NOT NULL
);

ALTER TABLE ONLY public.geo_regiao_zonas FORCE ROW LEVEL SECURITY;


ALTER TABLE public.geo_regiao_zonas OWNER TO postgres;

--
-- Name: grupos_opcoes_id_grupo_opcao_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.grupos_opcoes_id_grupo_opcao_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.grupos_opcoes_id_grupo_opcao_seq OWNER TO postgres;

--
-- Name: grupos_opcoes_id_grupo_opcao_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.grupos_opcoes_id_grupo_opcao_seq OWNED BY public.form_perguntas_grupos_opcoes.id_grupo_opcao;


--
-- Name: sys_historico_desbloqueio_pesquisas; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.sys_historico_desbloqueio_pesquisas (
    id_historico_desbloqueio integer CONSTRAINT historico_desbloqueio_pesquis_id_historico_desbloqueio_not_null NOT NULL,
    id_pesquisa integer CONSTRAINT historico_desbloqueio_pesquisas_id_pesquisa_not_null NOT NULL,
    id_usuario_master integer CONSTRAINT historico_desbloqueio_pesquisas_id_usuario_master_not_null NOT NULL,
    data_desbloqueio timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    motivo_desbloqueio text CONSTRAINT historico_desbloqueio_pesquisas_motivo_desbloqueio_not_null NOT NULL,
    hash_integridade_anterior character varying(64) CONSTRAINT historico_desbloqueio_pesqui_hash_integridade_anterior_not_null NOT NULL,
    status_anterior character varying(20) CONSTRAINT historico_desbloqueio_pesquisas_status_anterior_not_null NOT NULL,
    id_organizacao integer CONSTRAINT historico_desbloqueio_pesquisas_id_organizacao_not_null NOT NULL
);

ALTER TABLE ONLY public.sys_historico_desbloqueio_pesquisas FORCE ROW LEVEL SECURITY;


ALTER TABLE public.sys_historico_desbloqueio_pesquisas OWNER TO postgres;

--
-- Name: historico_desbloqueio_pesquisas_id_historico_desbloqueio_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.historico_desbloqueio_pesquisas_id_historico_desbloqueio_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.historico_desbloqueio_pesquisas_id_historico_desbloqueio_seq OWNER TO postgres;

--
-- Name: historico_desbloqueio_pesquisas_id_historico_desbloqueio_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.historico_desbloqueio_pesquisas_id_historico_desbloqueio_seq OWNED BY public.sys_historico_desbloqueio_pesquisas.id_historico_desbloqueio;


--
-- Name: historico_reatribuicao_questionar_id_historico_reatribuicao_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.historico_reatribuicao_questionar_id_historico_reatribuicao_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.historico_reatribuicao_questionar_id_historico_reatribuicao_seq OWNER TO postgres;

--
-- Name: historico_reatribuicao_questionar_id_historico_reatribuicao_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.historico_reatribuicao_questionar_id_historico_reatribuicao_seq OWNED BY public.campo_historico_reatribuicao_questionarios.id_historico_reatribuicao;


--
-- Name: itens_bateria_id_item_bateria_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.itens_bateria_id_item_bateria_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.itens_bateria_id_item_bateria_seq OWNER TO postgres;

--
-- Name: itens_bateria_id_item_bateria_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.itens_bateria_id_item_bateria_seq OWNED BY public.form_perguntas_itens_bateria.id_item_bateria;


--
-- Name: sys_logs_autenticacao; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.sys_logs_autenticacao (
    id_log bigint CONSTRAINT logs_autenticacao_id_log_not_null NOT NULL,
    id_organizacao integer,
    id_usuario integer,
    email_informado character varying(100),
    sucesso boolean CONSTRAINT logs_autenticacao_sucesso_not_null NOT NULL,
    motivo_falha character varying(100),
    ip_origem character varying(45),
    user_agent text,
    data_evento timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    id_profissional integer,
    identificador_informado character varying(100)
);

ALTER TABLE ONLY public.sys_logs_autenticacao FORCE ROW LEVEL SECURITY;


ALTER TABLE public.sys_logs_autenticacao OWNER TO postgres;

--
-- Name: logs_autenticacao_id_log_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.logs_autenticacao_id_log_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.logs_autenticacao_id_log_seq OWNER TO postgres;

--
-- Name: logs_autenticacao_id_log_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.logs_autenticacao_id_log_seq OWNED BY public.sys_logs_autenticacao.id_log;


--
-- Name: municipios_id_municipio_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.municipios_id_municipio_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.municipios_id_municipio_seq OWNER TO postgres;

--
-- Name: municipios_id_municipio_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.municipios_id_municipio_seq OWNED BY public.geo_municipios.id_municipio;


--
-- Name: mv_cubo_analitico_pesquisas; Type: MATERIALIZED VIEW; Schema: public; Owner: postgres
--

CREATE MATERIALIZED VIEW public.mv_cubo_analitico_pesquisas AS
 SELECT qp.id_organizacao,
    qp.id_pesquisa,
    qp.id_questionario_pessoa,
    qp.status_auditoria,
    qp.peso_amostral,
    p.sexo,
    p.faixa_etaria,
    p.escolaridade,
    p.faixa_renda,
    p.religiao,
    b.id_bairro,
    b.nome_bairro,
    rz.nome_regiao,
    qp_perg.id_questionario_pergunta,
    perg.id_pergunta,
    perg.identificador_tecnico,
    r.id_cenario,
    r.tipo_registro,
    r.codigo_especial,
    r.id_opcao,
    op.rotulo AS rotulo_opcao,
    op.codigo_valor AS valor_numerico,
    r.id_candidato_produto,
    cand.nome_urna_comercial,
    cand.sigla_partido_marca
   FROM ((((((((public.campo_respostas r
     JOIN public.campo_questionarios_pessoas qp ON ((r.id_questionario_pessoa = qp.id_questionario_pessoa)))
     JOIN public.campo_pessoas p ON ((qp.id_pessoa = p.id_pessoa)))
     LEFT JOIN public.geo_bairros_ibge b ON ((p.id_bairro = b.id_bairro)))
     LEFT JOIN public.geo_regiao_zonas rz ON ((b.id_regiao_zona = rz.id_regiao_zona)))
     JOIN public.form_questionario_perguntas qp_perg ON ((r.id_questionario_pergunta = qp_perg.id_questionario_pergunta)))
     JOIN public.form_perguntas perg ON ((qp_perg.id_pergunta = perg.id_pergunta)))
     LEFT JOIN public.form_opcoes_resposta op ON ((r.id_opcao = op.id_opcao)))
     LEFT JOIN public.pesq_candidatos_produtos cand ON ((r.id_candidato_produto = cand.id_candidato_produto)))
  WHERE ((qp.status_auditoria)::text = 'aprovada'::text)
  WITH NO DATA;


ALTER MATERIALIZED VIEW public.mv_cubo_analitico_pesquisas OWNER TO postgres;

--
-- Name: sys_niveis_acesso; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.sys_niveis_acesso (
    id_nivel_acesso integer CONSTRAINT niveis_acesso_id_nivel_acesso_not_null NOT NULL,
    codigo character varying(40) CONSTRAINT niveis_acesso_codigo_not_null NOT NULL,
    nome character varying(120) CONSTRAINT niveis_acesso_nome_not_null NOT NULL,
    nivel_hierarquia smallint CONSTRAINT niveis_acesso_nivel_hierarquia_not_null NOT NULL,
    descricao text,
    ativo boolean DEFAULT true CONSTRAINT niveis_acesso_ativo_not_null NOT NULL
);


ALTER TABLE public.sys_niveis_acesso OWNER TO postgres;

--
-- Name: niveis_acesso_id_nivel_acesso_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.niveis_acesso_id_nivel_acesso_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.niveis_acesso_id_nivel_acesso_seq OWNER TO postgres;

--
-- Name: niveis_acesso_id_nivel_acesso_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.niveis_acesso_id_nivel_acesso_seq OWNED BY public.sys_niveis_acesso.id_nivel_acesso;


--
-- Name: opcoes_resposta_id_opcao_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.opcoes_resposta_id_opcao_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.opcoes_resposta_id_opcao_seq OWNER TO postgres;

--
-- Name: opcoes_resposta_id_opcao_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.opcoes_resposta_id_opcao_seq OWNED BY public.form_opcoes_resposta.id_opcao;


--
-- Name: sys_organizacoes; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.sys_organizacoes (
    id_organizacao integer CONSTRAINT organizacoes_id_organizacao_not_null NOT NULL,
    razao_social character varying(200) CONSTRAINT organizacoes_razao_social_not_null NOT NULL,
    nome_fantasia character varying(150) CONSTRAINT organizacoes_nome_fantasia_not_null NOT NULL,
    cnpj character varying(20) CONSTRAINT organizacoes_cnpj_not_null NOT NULL,
    slug_subdominio character varying(60) CONSTRAINT organizacoes_slug_subdominio_not_null NOT NULL,
    plano_assinatura character varying(30) DEFAULT 'starter'::character varying CONSTRAINT organizacoes_plano_assinatura_not_null NOT NULL,
    status_assinatura character varying(20) DEFAULT 'ativa'::character varying CONSTRAINT organizacoes_status_assinatura_not_null NOT NULL,
    limite_pesquisas_ativas integer DEFAULT 3 CONSTRAINT organizacoes_limite_pesquisas_ativas_not_null NOT NULL,
    limite_entrevistas_mes integer DEFAULT 5000 CONSTRAINT organizacoes_limite_entrevistas_mes_not_null NOT NULL,
    ativo boolean DEFAULT true CONSTRAINT organizacoes_ativo_not_null NOT NULL,
    criado_em timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    logomarca text,
    CONSTRAINT organizacoes_plano_assinatura_check CHECK (((plano_assinatura)::text = ANY (ARRAY[('starter'::character varying)::text, ('pro'::character varying)::text, ('enterprise'::character varying)::text]))),
    CONSTRAINT organizacoes_status_assinatura_check CHECK (((status_assinatura)::text = ANY (ARRAY[('trial'::character varying)::text, ('ativa'::character varying)::text, ('inadimplente'::character varying)::text, ('cancelada'::character varying)::text])))
);

ALTER TABLE ONLY public.sys_organizacoes FORCE ROW LEVEL SECURITY;


ALTER TABLE public.sys_organizacoes OWNER TO postgres;

--
-- Name: organizacoes_id_organizacao_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.organizacoes_id_organizacao_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.organizacoes_id_organizacao_seq OWNER TO postgres;

--
-- Name: organizacoes_id_organizacao_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.organizacoes_id_organizacao_seq OWNED BY public.sys_organizacoes.id_organizacao;


--
-- Name: perguntas_id_pergunta_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.perguntas_id_pergunta_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.perguntas_id_pergunta_seq OWNER TO postgres;

--
-- Name: perguntas_id_pergunta_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.perguntas_id_pergunta_seq OWNED BY public.form_perguntas.id_pergunta;


--
-- Name: pesq_pesquisas; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.pesq_pesquisas (
    id_pesquisa integer CONSTRAINT pesquisas_id_pesquisa_not_null NOT NULL,
    nome character varying(150) CONSTRAINT pesquisas_nome_not_null NOT NULL,
    data_inicio date CONSTRAINT pesquisas_data_inicio_not_null NOT NULL,
    data_fim date CONSTRAINT pesquisas_data_fim_not_null NOT NULL,
    status public.status_pesquisa_enum DEFAULT 'rascunho'::public.status_pesquisa_enum CONSTRAINT pesquisas_status_not_null NOT NULL,
    tse_status public.status_tse_enum,
    numero_registro_tse character varying(50),
    data_registro_tse date,
    data_divulgacao date,
    id_municipio integer CONSTRAINT pesquisas_id_municipio_not_null NOT NULL,
    id_amostra integer CONSTRAINT pesquisas_id_amostra_not_null NOT NULL,
    id_profissional integer CONSTRAINT pesquisas_id_profissional_not_null NOT NULL,
    id_usuario integer CONSTRAINT pesquisas_id_usuario_not_null NOT NULL,
    criado_em timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    atualizado_em timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    is_bloqueada boolean DEFAULT false CONSTRAINT pesquisas_is_bloqueada_not_null NOT NULL,
    fechada_em timestamp with time zone,
    fechada_por integer,
    hash_integridade character varying(64),
    motivo_fechamento text,
    id_organizacao integer CONSTRAINT pesquisas_id_organizacao_not_null NOT NULL,
    id_usuario_criador integer,
    CONSTRAINT chk_data_divulgacao_tse CHECK (((data_divulgacao IS NULL) OR (data_registro_tse IS NULL) OR (data_divulgacao >= data_registro_tse))),
    CONSTRAINT chk_datas_coleta CHECK ((data_fim >= data_inicio)),
    CONSTRAINT chk_pesquisa_congelada CHECK (((is_bloqueada = false) OR ((is_bloqueada = true) AND (fechada_em IS NOT NULL) AND (fechada_por IS NOT NULL) AND (status = 'concluida'::public.status_pesquisa_enum))))
);

ALTER TABLE ONLY public.pesq_pesquisas FORCE ROW LEVEL SECURITY;


ALTER TABLE public.pesq_pesquisas OWNER TO postgres;

--
-- Name: pesq_relatorios_tabulacao; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.pesq_relatorios_tabulacao (
    id_relatorio integer CONSTRAINT relatorios_tabulacao_id_relatorio_not_null NOT NULL,
    id_pesquisa integer CONSTRAINT relatorios_tabulacao_id_pesquisa_not_null NOT NULL,
    id_usuario integer CONSTRAINT relatorios_tabulacao_id_usuario_not_null NOT NULL,
    titulo_relatorio character varying(120) CONSTRAINT relatorios_tabulacao_titulo_relatorio_not_null NOT NULL,
    configuracao_crosstab jsonb CONSTRAINT relatorios_tabulacao_configuracao_crosstab_not_null NOT NULL,
    criado_em timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    atualizado_em timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    id_organizacao integer CONSTRAINT relatorios_tabulacao_id_organizacao_not_null NOT NULL
);

ALTER TABLE ONLY public.pesq_relatorios_tabulacao FORCE ROW LEVEL SECURITY;


ALTER TABLE public.pesq_relatorios_tabulacao OWNER TO postgres;

--
-- Name: pesquisas_id_pesquisa_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.pesquisas_id_pesquisa_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.pesquisas_id_pesquisa_seq OWNER TO postgres;

--
-- Name: pesquisas_id_pesquisa_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.pesquisas_id_pesquisa_seq OWNED BY public.pesq_pesquisas.id_pesquisa;


--
-- Name: pessoas_id_pessoa_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.pessoas_id_pessoa_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.pessoas_id_pessoa_seq OWNER TO postgres;

--
-- Name: pessoas_id_pessoa_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.pessoas_id_pessoa_seq OWNED BY public.campo_pessoas.id_pessoa;


--
-- Name: profissionais_id_profissional_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.profissionais_id_profissional_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.profissionais_id_profissional_seq OWNER TO postgres;

--
-- Name: profissionais_id_profissional_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.profissionais_id_profissional_seq OWNED BY public.campo_profissionais.id_profissional;


--
-- Name: questionario_perguntas_id_questionario_pergunta_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.questionario_perguntas_id_questionario_pergunta_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.questionario_perguntas_id_questionario_pergunta_seq OWNER TO postgres;

--
-- Name: questionario_perguntas_id_questionario_pergunta_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.questionario_perguntas_id_questionario_pergunta_seq OWNED BY public.form_questionario_perguntas.id_questionario_pergunta;


--
-- Name: questionarios_id_questionario_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.questionarios_id_questionario_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.questionarios_id_questionario_seq OWNER TO postgres;

--
-- Name: questionarios_id_questionario_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.questionarios_id_questionario_seq OWNED BY public.form_questionarios.id_questionario;


--
-- Name: questionarios_pessoas_id_questionario_pessoa_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.questionarios_pessoas_id_questionario_pessoa_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.questionarios_pessoas_id_questionario_pessoa_seq OWNER TO postgres;

--
-- Name: questionarios_pessoas_id_questionario_pessoa_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.questionarios_pessoas_id_questionario_pessoa_seq OWNED BY public.campo_questionarios_pessoas.id_questionario_pessoa;


--
-- Name: regiao_zonas_id_regiao_zona_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.regiao_zonas_id_regiao_zona_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.regiao_zonas_id_regiao_zona_seq OWNER TO postgres;

--
-- Name: regiao_zonas_id_regiao_zona_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.regiao_zonas_id_regiao_zona_seq OWNED BY public.geo_regiao_zonas.id_regiao_zona;


--
-- Name: relatorios_tabulacao_id_relatorio_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.relatorios_tabulacao_id_relatorio_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.relatorios_tabulacao_id_relatorio_seq OWNER TO postgres;

--
-- Name: relatorios_tabulacao_id_relatorio_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.relatorios_tabulacao_id_relatorio_seq OWNED BY public.pesq_relatorios_tabulacao.id_relatorio;


--
-- Name: respostas_id_resposta_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.respostas_id_resposta_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.respostas_id_resposta_seq OWNER TO postgres;

--
-- Name: respostas_id_resposta_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.respostas_id_resposta_seq OWNED BY public.campo_respostas.id_resposta;


--
-- Name: saas_billing_profiles; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.saas_billing_profiles (
    id_billing_profile integer NOT NULL,
    tenant_id integer NOT NULL,
    person_type character varying(2) DEFAULT 'PJ'::character varying NOT NULL,
    document_number character varying(20) NOT NULL,
    legal_name character varying(200) NOT NULL,
    municipal_registration character varying(40),
    email_nfse character varying(160) NOT NULL,
    phone character varying(30),
    cep character varying(12) NOT NULL,
    street character varying(180) NOT NULL,
    number character varying(20) NOT NULL,
    complement character varying(80),
    neighborhood character varying(100) NOT NULL,
    city character varying(100) NOT NULL,
    ibge_city_code character varying(10),
    state character varying(2) NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE public.saas_billing_profiles OWNER TO postgres;

--
-- Name: saas_billing_profiles_id_billing_profile_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.saas_billing_profiles_id_billing_profile_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.saas_billing_profiles_id_billing_profile_seq OWNER TO postgres;

--
-- Name: saas_billing_profiles_id_billing_profile_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.saas_billing_profiles_id_billing_profile_seq OWNED BY public.saas_billing_profiles.id_billing_profile;


--
-- Name: saas_invoices; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.saas_invoices (
    id_invoice integer NOT NULL,
    tenant_id integer NOT NULL,
    id_subscription integer,
    invoice_number character varying(60) NOT NULL,
    plan_code character varying(40) NOT NULL,
    amount_brl numeric(12,2) NOT NULL,
    billing_type character varying(20) DEFAULT 'PIX'::character varying NOT NULL,
    status character varying(30) DEFAULT 'pendente'::character varying NOT NULL,
    due_date date NOT NULL,
    paid_at timestamp with time zone,
    payment_url text,
    external_payment_id character varying(120),
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    payment_type_code character varying(40) DEFAULT 'RECORRENTE_MENSAL'::character varying NOT NULL,
    nfse_status character varying(30) DEFAULT 'pronta_emissao'::character varying NOT NULL,
    nfse_number character varying(40),
    nfse_pdf_url text
);


ALTER TABLE public.saas_invoices OWNER TO postgres;

--
-- Name: saas_invoices_id_invoice_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.saas_invoices_id_invoice_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.saas_invoices_id_invoice_seq OWNER TO postgres;

--
-- Name: saas_invoices_id_invoice_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.saas_invoices_id_invoice_seq OWNED BY public.saas_invoices.id_invoice;


--
-- Name: saas_payment_methods; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.saas_payment_methods (
    id_payment_method integer NOT NULL,
    code character varying(40) NOT NULL,
    name character varying(120) NOT NULL,
    description text,
    requires_nfse_profile boolean DEFAULT true NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    sort_order smallint DEFAULT 0 NOT NULL
);


ALTER TABLE public.saas_payment_methods OWNER TO postgres;

--
-- Name: saas_payment_methods_id_payment_method_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.saas_payment_methods_id_payment_method_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.saas_payment_methods_id_payment_method_seq OWNER TO postgres;

--
-- Name: saas_payment_methods_id_payment_method_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.saas_payment_methods_id_payment_method_seq OWNED BY public.saas_payment_methods.id_payment_method;


--
-- Name: saas_payment_types; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.saas_payment_types (
    id_payment_type integer NOT NULL,
    code character varying(40) NOT NULL,
    name character varying(120) NOT NULL,
    description text,
    installments_allowed boolean DEFAULT false NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    sort_order smallint DEFAULT 0 NOT NULL
);


ALTER TABLE public.saas_payment_types OWNER TO postgres;

--
-- Name: saas_payment_types_id_payment_type_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.saas_payment_types_id_payment_type_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.saas_payment_types_id_payment_type_seq OWNER TO postgres;

--
-- Name: saas_payment_types_id_payment_type_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.saas_payment_types_id_payment_type_seq OWNED BY public.saas_payment_types.id_payment_type;


--
-- Name: saas_plans; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.saas_plans (
    id_plan integer NOT NULL,
    code character varying(40) NOT NULL,
    name character varying(120) NOT NULL,
    description text,
    price_brl numeric(12,2) NOT NULL,
    billing_cycle character varying(20) DEFAULT 'MONTHLY'::character varying NOT NULL,
    max_active_surveys integer DEFAULT 3 NOT NULL,
    max_interviews_month integer DEFAULT 2500 NOT NULL,
    features jsonb DEFAULT '[]'::jsonb NOT NULL,
    is_popular boolean DEFAULT false NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    sort_order smallint DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE public.saas_plans OWNER TO postgres;

--
-- Name: saas_plans_id_plan_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.saas_plans_id_plan_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.saas_plans_id_plan_seq OWNER TO postgres;

--
-- Name: saas_plans_id_plan_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.saas_plans_id_plan_seq OWNED BY public.saas_plans.id_plan;


--
-- Name: saas_subscriptions; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.saas_subscriptions (
    id_subscription integer NOT NULL,
    tenant_id integer NOT NULL,
    plan_code character varying(40) NOT NULL,
    status character varying(30) DEFAULT 'ativa'::character varying NOT NULL,
    billing_type character varying(20) DEFAULT 'PIX'::character varying NOT NULL,
    gateway character varying(30) DEFAULT 'asaas'::character varying NOT NULL,
    external_customer_id character varying(120),
    external_subscription_id character varying(120),
    current_period_start timestamp with time zone DEFAULT now() NOT NULL,
    current_period_end timestamp with time zone DEFAULT (now() + '30 days'::interval) NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE public.saas_subscriptions OWNER TO postgres;

--
-- Name: saas_subscriptions_id_subscription_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.saas_subscriptions_id_subscription_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.saas_subscriptions_id_subscription_seq OWNER TO postgres;

--
-- Name: saas_subscriptions_id_subscription_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.saas_subscriptions_id_subscription_seq OWNED BY public.saas_subscriptions.id_subscription;


--
-- Name: sys_papeis_rbac; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.sys_papeis_rbac (
    codigo_papel character varying(30) CONSTRAINT papeis_rbac_codigo_papel_not_null NOT NULL,
    nome_exibicao character varying(60) CONSTRAINT papeis_rbac_nome_exibicao_not_null NOT NULL,
    canal_acesso character varying(20) CONSTRAINT papeis_rbac_canal_acesso_not_null NOT NULL,
    nivel_hierarquia smallint CONSTRAINT papeis_rbac_nivel_hierarquia_not_null NOT NULL,
    descricao text CONSTRAINT papeis_rbac_descricao_not_null NOT NULL,
    CONSTRAINT papeis_rbac_canal_acesso_check CHECK (((canal_acesso)::text = ANY (ARRAY[('app_capi'::character varying)::text, ('painel_web'::character varying)::text, ('ambos'::character varying)::text])))
);


ALTER TABLE public.sys_papeis_rbac OWNER TO postgres;

--
-- Name: sys_papel_permissoes; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.sys_papel_permissoes (
    codigo_papel character varying(30) CONSTRAINT papel_permissoes_codigo_papel_not_null NOT NULL,
    codigo_permissao character varying(60) CONSTRAINT papel_permissoes_codigo_permissao_not_null NOT NULL
);


ALTER TABLE public.sys_papel_permissoes OWNER TO postgres;

--
-- Name: sys_permissoes_rbac; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.sys_permissoes_rbac (
    codigo_permissao character varying(60) CONSTRAINT permissoes_rbac_codigo_permissao_not_null NOT NULL,
    modulo character varying(40) CONSTRAINT permissoes_rbac_modulo_not_null NOT NULL,
    descricao character varying(200) CONSTRAINT permissoes_rbac_descricao_not_null NOT NULL
);


ALTER TABLE public.sys_permissoes_rbac OWNER TO postgres;

--
-- Name: sys_sessoes_refresh_tokens; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.sys_sessoes_refresh_tokens (
    id_sessao uuid DEFAULT gen_random_uuid() CONSTRAINT sessoes_refresh_tokens_id_sessao_not_null NOT NULL,
    id_organizacao integer CONSTRAINT sessoes_refresh_tokens_id_organizacao_not_null NOT NULL,
    id_usuario integer CONSTRAINT sessoes_refresh_tokens_id_usuario_not_null NOT NULL,
    token_hash character varying(64) CONSTRAINT sessoes_refresh_tokens_token_hash_not_null NOT NULL,
    ip_origem character varying(45),
    user_agent text,
    expira_em timestamp with time zone CONSTRAINT sessoes_refresh_tokens_expira_em_not_null NOT NULL,
    revogado boolean DEFAULT false CONSTRAINT sessoes_refresh_tokens_revogado_not_null NOT NULL,
    criado_em timestamp with time zone DEFAULT CURRENT_TIMESTAMP
);


ALTER TABLE public.sys_sessoes_refresh_tokens OWNER TO postgres;

--
-- Name: sys_usuarios; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.sys_usuarios (
    id_usuario integer CONSTRAINT usuarios_id_usuario_not_null NOT NULL,
    nome character varying(100) CONSTRAINT usuarios_nome_not_null NOT NULL,
    email character varying(100) CONSTRAINT usuarios_email_not_null NOT NULL,
    senha_hash character varying(255) CONSTRAINT usuarios_senha_hash_not_null NOT NULL,
    cargo character varying(50) CONSTRAINT usuarios_cargo_not_null NOT NULL,
    chave_mestre_hash character varying(255),
    ativo boolean DEFAULT true CONSTRAINT usuarios_ativo_not_null NOT NULL,
    id_organizacao integer CONSTRAINT usuarios_id_organizacao_not_null NOT NULL,
    tentativas_falhas smallint DEFAULT 0 CONSTRAINT usuarios_tentativas_falhas_not_null NOT NULL,
    bloqueado_ate timestamp with time zone,
    ultimo_login timestamp with time zone,
    exige_troca_senha boolean DEFAULT false CONSTRAINT usuarios_exige_troca_senha_not_null NOT NULL,
    revogado boolean DEFAULT false CONSTRAINT usuarios_revogado_not_null NOT NULL,
    id_nivel_acesso integer,
    foto_url text
);

ALTER TABLE ONLY public.sys_usuarios FORCE ROW LEVEL SECURITY;


ALTER TABLE public.sys_usuarios OWNER TO postgres;

--
-- Name: transferencias_atribuicao_id_transferencia_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.transferencias_atribuicao_id_transferencia_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.transferencias_atribuicao_id_transferencia_seq OWNER TO postgres;

--
-- Name: transferencias_atribuicao_id_transferencia_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.transferencias_atribuicao_id_transferencia_seq OWNED BY public.campo_transferencias_atribuicao.id_transferencia;


--
-- Name: usuarios_id_usuario_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.usuarios_id_usuario_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.usuarios_id_usuario_seq OWNER TO postgres;

--
-- Name: usuarios_id_usuario_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.usuarios_id_usuario_seq OWNED BY public.sys_usuarios.id_usuario;


--
-- Name: campo_atribuicao_pesquisadores id_atribuicao; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_atribuicao_pesquisadores ALTER COLUMN id_atribuicao SET DEFAULT nextval('public.atribuicao_pesquisadores_id_atribuicao_seq'::regclass);


--
-- Name: campo_historico_reatribuicao_questionarios id_historico_reatribuicao; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_historico_reatribuicao_questionarios ALTER COLUMN id_historico_reatribuicao SET DEFAULT nextval('public.historico_reatribuicao_questionar_id_historico_reatribuicao_seq'::regclass);


--
-- Name: campo_pessoas id_pessoa; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_pessoas ALTER COLUMN id_pessoa SET DEFAULT nextval('public.pessoas_id_pessoa_seq'::regclass);


--
-- Name: campo_profissionais id_profissional; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_profissionais ALTER COLUMN id_profissional SET DEFAULT nextval('public.profissionais_id_profissional_seq'::regclass);


--
-- Name: campo_questionarios_pessoas id_questionario_pessoa; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_questionarios_pessoas ALTER COLUMN id_questionario_pessoa SET DEFAULT nextval('public.questionarios_pessoas_id_questionario_pessoa_seq'::regclass);


--
-- Name: campo_respostas id_resposta; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_respostas ALTER COLUMN id_resposta SET DEFAULT nextval('public.respostas_id_resposta_seq'::regclass);


--
-- Name: campo_transferencias_atribuicao id_transferencia; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_transferencias_atribuicao ALTER COLUMN id_transferencia SET DEFAULT nextval('public.transferencias_atribuicao_id_transferencia_seq'::regclass);


--
-- Name: form_opcoes_resposta id_opcao; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_opcoes_resposta ALTER COLUMN id_opcao SET DEFAULT nextval('public.opcoes_resposta_id_opcao_seq'::regclass);


--
-- Name: form_perguntas id_pergunta; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_perguntas ALTER COLUMN id_pergunta SET DEFAULT nextval('public.perguntas_id_pergunta_seq'::regclass);


--
-- Name: form_perguntas_grupos_opcoes id_grupo_opcao; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_perguntas_grupos_opcoes ALTER COLUMN id_grupo_opcao SET DEFAULT nextval('public.grupos_opcoes_id_grupo_opcao_seq'::regclass);


--
-- Name: form_perguntas_itens_bateria id_item_bateria; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_perguntas_itens_bateria ALTER COLUMN id_item_bateria SET DEFAULT nextval('public.itens_bateria_id_item_bateria_seq'::regclass);


--
-- Name: form_questionario_perguntas id_questionario_pergunta; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_questionario_perguntas ALTER COLUMN id_questionario_pergunta SET DEFAULT nextval('public.questionario_perguntas_id_questionario_pergunta_seq'::regclass);


--
-- Name: form_questionarios id_questionario; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_questionarios ALTER COLUMN id_questionario SET DEFAULT nextval('public.questionarios_id_questionario_seq'::regclass);


--
-- Name: geo_bairros_ibge id_bairro; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_bairros_ibge ALTER COLUMN id_bairro SET DEFAULT nextval('public.bairros_ibge_id_bairro_seq'::regclass);


--
-- Name: geo_demografia_ibge id_demografia; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_demografia_ibge ALTER COLUMN id_demografia SET DEFAULT nextval('public.demografia_ibge_id_demografia_seq'::regclass);


--
-- Name: geo_eleitorado_tse id_eleitorado_tse; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_eleitorado_tse ALTER COLUMN id_eleitorado_tse SET DEFAULT nextval('public.eleitorado_tse_id_eleitorado_tse_seq'::regclass);


--
-- Name: geo_estados id_estado; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_estados ALTER COLUMN id_estado SET DEFAULT nextval('public.estados_id_estado_seq'::regclass);


--
-- Name: geo_municipios id_municipio; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_municipios ALTER COLUMN id_municipio SET DEFAULT nextval('public.municipios_id_municipio_seq'::regclass);


--
-- Name: geo_regiao_zonas id_regiao_zona; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_regiao_zonas ALTER COLUMN id_regiao_zona SET DEFAULT nextval('public.regiao_zonas_id_regiao_zona_seq'::regclass);


--
-- Name: pesq_amostras id_amostra; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_amostras ALTER COLUMN id_amostra SET DEFAULT nextval('public.amostras_id_amostra_seq'::regclass);


--
-- Name: pesq_amostras_cotas id_cota; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_amostras_cotas ALTER COLUMN id_cota SET DEFAULT nextval('public.amostras_cotas_id_cota_seq'::regclass);


--
-- Name: pesq_amostras_dimensao id_amostra_dimensao; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_amostras_dimensao ALTER COLUMN id_amostra_dimensao SET DEFAULT nextval('public.amostras_dimensao_id_amostra_dimensao_seq'::regclass);


--
-- Name: pesq_candidatos_produtos id_candidato_produto; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_candidatos_produtos ALTER COLUMN id_candidato_produto SET DEFAULT nextval('public.candidatos_produtos_id_candidato_produto_seq'::regclass);


--
-- Name: pesq_cenario_candidatos id_cenario_candidato; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_cenario_candidatos ALTER COLUMN id_cenario_candidato SET DEFAULT nextval('public.cenario_candidatos_id_cenario_candidato_seq'::regclass);


--
-- Name: pesq_cenarios_pesquisa id_cenario; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_cenarios_pesquisa ALTER COLUMN id_cenario SET DEFAULT nextval('public.cenarios_pesquisa_id_cenario_seq'::regclass);


--
-- Name: pesq_pesquisas id_pesquisa; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_pesquisas ALTER COLUMN id_pesquisa SET DEFAULT nextval('public.pesquisas_id_pesquisa_seq'::regclass);


--
-- Name: pesq_relatorios_tabulacao id_relatorio; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_relatorios_tabulacao ALTER COLUMN id_relatorio SET DEFAULT nextval('public.relatorios_tabulacao_id_relatorio_seq'::regclass);


--
-- Name: saas_billing_profiles id_billing_profile; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.saas_billing_profiles ALTER COLUMN id_billing_profile SET DEFAULT nextval('public.saas_billing_profiles_id_billing_profile_seq'::regclass);


--
-- Name: saas_invoices id_invoice; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.saas_invoices ALTER COLUMN id_invoice SET DEFAULT nextval('public.saas_invoices_id_invoice_seq'::regclass);


--
-- Name: saas_payment_methods id_payment_method; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.saas_payment_methods ALTER COLUMN id_payment_method SET DEFAULT nextval('public.saas_payment_methods_id_payment_method_seq'::regclass);


--
-- Name: saas_payment_types id_payment_type; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.saas_payment_types ALTER COLUMN id_payment_type SET DEFAULT nextval('public.saas_payment_types_id_payment_type_seq'::regclass);


--
-- Name: saas_plans id_plan; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.saas_plans ALTER COLUMN id_plan SET DEFAULT nextval('public.saas_plans_id_plan_seq'::regclass);


--
-- Name: saas_subscriptions id_subscription; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.saas_subscriptions ALTER COLUMN id_subscription SET DEFAULT nextval('public.saas_subscriptions_id_subscription_seq'::regclass);


--
-- Name: sys_historico_desbloqueio_pesquisas id_historico_desbloqueio; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_historico_desbloqueio_pesquisas ALTER COLUMN id_historico_desbloqueio SET DEFAULT nextval('public.historico_desbloqueio_pesquisas_id_historico_desbloqueio_seq'::regclass);


--
-- Name: sys_logs_autenticacao id_log; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_logs_autenticacao ALTER COLUMN id_log SET DEFAULT nextval('public.logs_autenticacao_id_log_seq'::regclass);


--
-- Name: sys_niveis_acesso id_nivel_acesso; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_niveis_acesso ALTER COLUMN id_nivel_acesso SET DEFAULT nextval('public.niveis_acesso_id_nivel_acesso_seq'::regclass);


--
-- Name: sys_organizacoes id_organizacao; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_organizacoes ALTER COLUMN id_organizacao SET DEFAULT nextval('public.organizacoes_id_organizacao_seq'::regclass);


--
-- Name: sys_usuarios id_usuario; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_usuarios ALTER COLUMN id_usuario SET DEFAULT nextval('public.usuarios_id_usuario_seq'::regclass);


--
-- Data for Name: campo_atribuicao_pesquisadores; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.campo_atribuicao_pesquisadores VALUES (3, 1, 7, 1, 'Lote Expansão (Cidade Nova)', 42, '2026-10-15', '2026-10-19', 'ativa', 1);
INSERT INTO public.campo_atribuicao_pesquisadores VALUES (4, 1, 7, 4, 'Geral (Nova Carajás)', 119, '2026-10-15', '2026-10-19', 'ativa', 1);
INSERT INTO public.campo_atribuicao_pesquisadores VALUES (5, 1, 7, 3, 'Setor A (União)', 39, '2026-10-15', '2026-10-19', 'ativa', 1);
INSERT INTO public.campo_atribuicao_pesquisadores VALUES (6, 1, 8, 5, 'Geral (Zona Rural)', 96, '2026-10-15', '2026-10-19', 'ativa', 1);
INSERT INTO public.campo_atribuicao_pesquisadores VALUES (7, 1, 8, 3, 'Setor B (União)', 96, '2026-10-15', '2026-10-19', 'ativa', 1);
INSERT INTO public.campo_atribuicao_pesquisadores VALUES (8, 1, 7, 1, 'Lote Central (Cidade Nova)', 30, '2026-11-11', '2026-10-19', 'ativa', 1);
INSERT INTO public.campo_atribuicao_pesquisadores VALUES (2, 1, 6, 2, 'Geral (Rio Verde)', 0, '2026-10-15', '2026-10-19', 'ativa', 1);
INSERT INTO public.campo_atribuicao_pesquisadores VALUES (1, 1, 5, 1, 'Lote Central (Cidade Nova)', 378, '2026-10-15', '2026-10-19', 'ativa', 1);


--
-- Data for Name: campo_historico_reatribuicao_questionarios; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.campo_historico_reatribuicao_questionarios VALUES (2, 1008, 5, 6, 3, 'Teste', '2026-11-23 15:01:38.002994-03', 1);
INSERT INTO public.campo_historico_reatribuicao_questionarios VALUES (3, 1008, 6, 5, 3, 'Mais um teste', '2026-11-23 15:18:24.707922-03', 1);


--
-- Data for Name: campo_pessoas; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.campo_pessoas VALUES (1, 'Entrevistado Anonimizado 001', 'F', '25-34', 'Superior', '2 a 5 SM', 'Catolica', 'Cidade Nova', 'Zona Sul', NULL, 1);
INSERT INTO public.campo_pessoas VALUES (2, 'Entrevistado Anonimizado 002', 'M', '45-59', 'Medio', '1 a 2 SM', 'Evangelica', 'Rio Verde', 'Zona Norte', NULL, 1);
INSERT INTO public.campo_pessoas VALUES (3, 'Entrevistado Anonimizado 003', 'F', '16-24', 'Medio', 'Ate 1 SM', 'Sem Religiao', 'União', 'Zona Leste', NULL, 1);
INSERT INTO public.campo_pessoas VALUES (101, 'Eleitor Anonimizado #101', 'M', '16 a 24 anos', 'Médio Completo', 'Até 2 SM', 'Evangélica', 'Cidade Nova', 'Zona Sul', 1, 1);
INSERT INTO public.campo_pessoas VALUES (102, 'Eleitor Anonimizado #102', 'F', '35 a 44 anos', 'Superior Completo', 'Mais de 5', 'Católica', 'Cidade Nova', 'Zona Sul', 1, 1);
INSERT INTO public.campo_pessoas VALUES (103, 'Eleitor Anonimizado #103', 'M', '60 anos ou mais', 'Fundamental Inc/Comp', 'Até 2 SM', 'Católica', 'Cidade Nova', 'Zona Sul', 1, 1);
INSERT INTO public.campo_pessoas VALUES (104, 'Eleitor Anonimizado #104', 'F', '25 a 34 anos', 'Médio Completo', '2 a 5 SM', 'Sem religião', 'Cidade Nova', 'Zona Sul', 1, 1);
INSERT INTO public.campo_pessoas VALUES (105, 'Eleitor Anonimizado #105', 'F', '16 a 24 anos', 'Médio Completo', 'Até 2 SM', 'Evangélica', 'Vila / Outro', 'Zona Rural', 5, 1);
INSERT INTO public.campo_pessoas VALUES (106, 'Eleitor Anonimizado #106', 'M', '45 a 59 anos', 'Fundamental Inc/Comp', '2 a 5 SM', 'Católica', 'Vila / Outro', 'Zona Rural', 5, 1);
INSERT INTO public.campo_pessoas VALUES (107, 'Eleitor Anonimizado #107', 'F', '60 anos ou mais', 'Fundamental Inc/Comp', 'Até 2 SM', 'Católica', 'Vila / Outro', 'Zona Rural', 5, 1);
INSERT INTO public.campo_pessoas VALUES (108, 'Eleitor Anonimizado #108', 'M', '25 a 34 anos', 'Superior Completo', 'Mais de 5', 'Outras', 'Vila / Outro', 'Zona Rural', 5, 1);


--
-- Data for Name: campo_profissionais; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.campo_profissionais VALUES (1, 'Dr. Roberto Vasconcelos de Alencar', 'CONRE-1 8934', '12.345.678/0001-90', 'Estatística Amostral Eleitoral', 'estatistico_responsavel', NULL, true, 1);
INSERT INTO public.campo_profissionais VALUES (2, 'Mariana Costa Siqueira', 'CONRE-1 9412', '98.765.432/0001-11', 'Modelagem Preditiva e Raking', 'estatistico_responsavel', NULL, true, 1);
INSERT INTO public.campo_profissionais VALUES (3, 'Juliana Mendes Nogueira', NULL, '456.789.012-34', 'Supervisão e Controle de Rotas', 'supervisor_campo', '(94) 98122-3344', true, 1);
INSERT INTO public.campo_profissionais VALUES (4, 'Fernando Henrique Batista', NULL, '567.890.123-45', 'Auditoria e Checagem Telefônica', 'supervisor_campo', '(94) 98122-5566', true, 1);
INSERT INTO public.campo_profissionais VALUES (5, 'Lucas Gabriel Santos', NULL, '678.901.234-56', 'Entrevistador Domiciliar', 'pesquisador_campo', '(94) 98433-1122', true, 1);
INSERT INTO public.campo_profissionais VALUES (6, 'Beatriz Souza Pinheiro', NULL, '789.012.345-67', 'Entrevistadora de Ponto de Fluxo', 'pesquisador_campo', '(94) 98433-3344', true, 1);
INSERT INTO public.campo_profissionais VALUES (7, 'Thiago Maciel de Oliveira', NULL, '890.123.456-78', 'Entrevistador CAPI / Mobile', 'pesquisador_campo', '(94) 98433-5566', true, 1);
INSERT INTO public.campo_profissionais VALUES (8, 'Camila Rodrigues Viana', NULL, '901.234.567-89', 'Entrevistadora Rural e Periferia', 'pesquisador_campo', '(94) 98433-7788', true, 1);


--
-- Data for Name: campo_questionarios_pessoas; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.campo_questionarios_pessoas VALUES (1, 1, 1, 1, '2026-10-15 09:34:12-03', -6.06812400, -49.90124500, 0.985400, 420, 'aprovada', 5, 1);
INSERT INTO public.campo_questionarios_pessoas VALUES (2, 1, 1, 2, '2026-10-15 10:15:48-03', -6.07125400, -49.89753200, 1.041200, 395, 'aprovada', 6, 1);
INSERT INTO public.campo_questionarios_pessoas VALUES (3, 1, 1, 3, '2026-10-15 11:02:20-03', -6.06451200, -49.91238400, 1.012500, 450, 'aprovada', 7, 1);
INSERT INTO public.campo_questionarios_pessoas VALUES (1001, 1, 1, 101, '2026-11-12 10:28:10-03', -6.06815000, -49.90110000, 1.020000, 410, 'aprovada', 5, 1);
INSERT INTO public.campo_questionarios_pessoas VALUES (1002, 1, 1, 102, '2026-11-12 11:05:40-03', -6.06790000, -49.90195000, 0.940000, 360, 'aprovada', 5, 1);
INSERT INTO public.campo_questionarios_pessoas VALUES (1003, 1, 1, 103, '2026-11-12 11:42:15-03', -6.06880000, -49.90230000, 1.050000, 520, 'aprovada', 5, 1);
INSERT INTO public.campo_questionarios_pessoas VALUES (1004, 1, 1, 104, '2026-11-12 13:15:00-03', -6.06910000, -49.90080000, 0.980000, 395, 'aprovada', 8, 1);
INSERT INTO public.campo_questionarios_pessoas VALUES (1005, 1, 1, 105, '2026-11-12 14:20:22-03', -5.99210000, -49.81540000, 1.010000, 430, 'aprovada', 8, 1);
INSERT INTO public.campo_questionarios_pessoas VALUES (1006, 1, 1, 106, '2026-11-12 15:02:45-03', -5.99180000, -49.81610000, 0.990000, 480, 'aprovada', 8, 1);
INSERT INTO public.campo_questionarios_pessoas VALUES (1007, 1, 1, 107, '2026-11-12 15:45:10-03', -5.99260000, -49.81490000, 1.030000, 510, 'aprovada', 8, 1);
INSERT INTO public.campo_questionarios_pessoas VALUES (1008, 1, 1, 108, '2026-11-12 16:30:00-03', -5.99300000, -49.81580000, 0.960000, 340, 'aprovada', 5, 1);


--
-- Data for Name: campo_respostas; Type: TABLE DATA; Schema: public; Owner: postgres
--



--
-- Data for Name: campo_transferencias_atribuicao; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.campo_transferencias_atribuicao VALUES (1, 1, 1, 8, 5, 7, 1, 30, 'Reforço de equipe: pesquisador de origem com problemas mecânicos no deslocamento.', '2026-11-11 10:04:16.242912-03', 1);


--
-- Data for Name: form_opcoes_resposta; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.form_opcoes_resposta VALUES (1, 1, 'Ótimo', 5, 1, false, '#15803D', true, 1);
INSERT INTO public.form_opcoes_resposta VALUES (2, 1, 'Bom', 4, 2, false, '#22C55E', true, 1);
INSERT INTO public.form_opcoes_resposta VALUES (3, 1, 'Regular', 3, 3, false, '#EAB308', true, 1);
INSERT INTO public.form_opcoes_resposta VALUES (4, 1, 'Ruim', 2, 4, false, '#F97316', true, 1);
INSERT INTO public.form_opcoes_resposta VALUES (5, 1, 'Péssimo', 1, 5, false, '#DC2626', true, 1);
INSERT INTO public.form_opcoes_resposta VALUES (6, 1, 'Não Sabe / Não Opina', NULL, 6, true, '#94A3B8', true, 1);
INSERT INTO public.form_opcoes_resposta VALUES (7, 2, 'Aprova', 1, 1, false, '#16A34A', true, 1);
INSERT INTO public.form_opcoes_resposta VALUES (8, 2, 'Desaprova', 0, 2, false, '#DC2626', true, 1);
INSERT INTO public.form_opcoes_resposta VALUES (9, 2, 'Não Sabe / Não Respondeu', NULL, 3, true, '#94A3B8', true, 1);


--
-- Data for Name: form_perguntas; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.form_perguntas VALUES (1, 'AVAL_GOV_MUNICIPAL', 'Como você avalia a administração do atual prefeito até o momento?', 'unica_escolha', 1, 1);
INSERT INTO public.form_perguntas VALUES (2, 'VOTO_ESTIMULADA_GERAL', 'Se a eleição para prefeito fosse hoje e os candidatos fossem estes, em quem você votaria?', 'unica_escolha', NULL, 1);
INSERT INTO public.form_perguntas VALUES (3, 'REJEICAO_ESTIMULADA', 'Dentre estes candidatos, em qual você NÃO VOTARIA de jeito nenhum?', 'multipla_escolha', NULL, 1);
INSERT INTO public.form_perguntas VALUES (4, 'BATERIA_SERVICOS_PUB', 'Avalie a qualidade de cada um dos seguintes serviços do município:', 'matriz_bateria', 1, 1);
INSERT INTO public.form_perguntas VALUES (5, 'VOTO_ESP_PREF_2026_R2', 'Se as eleições para Prefeito fossem hoje, em quem você votaria? (Não ler opções)', 'texto_livre', NULL, 1);
INSERT INTO public.form_perguntas VALUES (6, 'VOTO_EST_DISCO_2026_R2', 'Olhando este disco na tela, se as eleições para Prefeito fossem hoje, em qual destes candidatos você votaria?', 'unica_escolha', NULL, 1);
INSERT INTO public.form_perguntas VALUES (7, 'REJEICAO_MULT_PREF_2026_R2', 'Dentre estes candidatos a Prefeito, em quais você NÃO votaria de jeito nenhum? (Pode marcar um ou vários)', 'multipla_escolha', NULL, 1);


--
-- Data for Name: form_perguntas_grupos_opcoes; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.form_perguntas_grupos_opcoes VALUES (2, 'Aprovação de Governo (Binária)', 'binaria', 'Aprovação líquida simples', '2026-11-10 12:54:13.475485-03', 1);
INSERT INTO public.form_perguntas_grupos_opcoes VALUES (1, 'Avaliação de Governo (5 Pontos)', 'likert', 'Padrão tradicional para aprovação e avaliação governamental', '2026-11-10 12:54:13.475485-03', 1);


--
-- Data for Name: form_perguntas_itens_bateria; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.form_perguntas_itens_bateria VALUES (1, 4, 'Saúde Pública e Postos de Atendimento', 1, 1);
INSERT INTO public.form_perguntas_itens_bateria VALUES (2, 4, 'Educação Municipal e Escolas', 2, 1);
INSERT INTO public.form_perguntas_itens_bateria VALUES (3, 4, 'Limpeza Urbana e Coleta de Lixo', 3, 1);


--
-- Data for Name: form_questionario_perguntas; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.form_questionario_perguntas VALUES (19, 1, 1, NULL, 'Bloco Geral', 1, true, NULL, NULL, 'lista_vertical', false, 1, NULL, '["branco", "nulo", "nao_sabe"]', 1, 3);
INSERT INTO public.form_questionario_perguntas VALUES (20, 1, 3, NULL, 'Bloco Geral', 2, true, NULL, NULL, 'lista_vertical', false, 1, NULL, '["branco", "nulo", "nao_sabe"]', 1, 3);
INSERT INTO public.form_questionario_perguntas VALUES (21, 1, 2, NULL, 'Bloco Geral', 3, true, NULL, NULL, 'lista_vertical', false, 1, NULL, '["branco", "nulo", "nao_sabe"]', 1, 3);
INSERT INTO public.form_questionario_perguntas VALUES (22, 1, 6, NULL, 'Bloco Geral', 4, true, NULL, NULL, 'lista_vertical', false, 1, NULL, '["branco", "nulo", "nao_sabe"]', 1, 3);
INSERT INTO public.form_questionario_perguntas VALUES (23, 1, 4, NULL, 'Bloco Geral', 5, true, NULL, NULL, 'lista_vertical', false, 1, NULL, '["branco", "nulo", "nao_sabe"]', 1, 3);
INSERT INTO public.form_questionario_perguntas VALUES (24, 1, 5, NULL, 'Bloco Geral', 6, true, NULL, NULL, 'lista_vertical', false, 1, NULL, '["branco", "nulo", "nao_sabe"]', 1, 3);
INSERT INTO public.form_questionario_perguntas VALUES (25, 1, 7, NULL, 'Bloco Geral', 7, true, NULL, NULL, 'lista_vertical', false, 1, NULL, '["branco", "nulo", "nao_sabe"]', 1, 3);


--
-- Data for Name: form_questionarios; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.form_questionarios VALUES (1, 1, 'Formulário Principal CAPI - Campo Outubro 2026', 'v1.0-oficial', true, 1);


--
-- Data for Name: geo_bairros_ibge; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.geo_bairros_ibge VALUES (2, 1, 2, '1505536002', 'Rio Verde', 33200, 24800, 2890.00, true);
INSERT INTO public.geo_bairros_ibge VALUES (3, 1, 3, '1505536003', 'União', 21400, 16100, 2150.00, true);
INSERT INTO public.geo_bairros_ibge VALUES (4, 1, 4, '1505536004', 'Nova Carajás', 18900, 14200, 4820.00, true);
INSERT INTO public.geo_bairros_ibge VALUES (5, 1, 5, '1505536005', 'Zona Rural', 15200, 11400, 1750.00, true);
INSERT INTO public.geo_bairros_ibge VALUES (6, 1, 1, 'BAIRRO-RACIJ', 'Cidade Jardim', 38000, 38000, 3200.00, true);
INSERT INTO public.geo_bairros_ibge VALUES (1, 1, 6, '1505536001', 'Cidade Nova', 28900, 28900, 3200.00, true);
INSERT INTO public.geo_bairros_ibge VALUES (22, 2, 13, NULL, 'Centro', 45000, 34000, NULL, true);
INSERT INTO public.geo_bairros_ibge VALUES (23, 2, 13, NULL, 'Zona Norte', 38000, 28500, NULL, true);
INSERT INTO public.geo_bairros_ibge VALUES (24, 2, 13, NULL, 'Zona Sul', 32000, 24000, NULL, true);
INSERT INTO public.geo_bairros_ibge VALUES (25, 2, 13, NULL, 'Zona Leste', 26000, 19500, NULL, true);
INSERT INTO public.geo_bairros_ibge VALUES (26, 2, 13, NULL, 'Zona Oeste', 20000, 15000, NULL, true);


--
-- Data for Name: geo_demografia_ibge; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.geo_demografia_ibge VALUES (1, 1, NULL, 'sexo', 'Feminino', 103178, 0.5200, 'TSE 2026 / Censo 2022', NULL);
INSERT INTO public.geo_demografia_ibge VALUES (2, 1, NULL, 'sexo', 'Masculino', 95242, 0.4800, 'TSE 2026 / Censo 2022', NULL);
INSERT INTO public.geo_demografia_ibge VALUES (3, 1, NULL, 'faixa_etaria', '16 a 24 anos', 35715, 0.1800, 'TSE 2026', NULL);
INSERT INTO public.geo_demografia_ibge VALUES (4, 1, NULL, 'faixa_etaria', '25 a 34 anos', 51589, 0.2600, 'TSE 2026', NULL);
INSERT INTO public.geo_demografia_ibge VALUES (5, 1, NULL, 'faixa_etaria', '35 a 44 anos', 45636, 0.2300, 'TSE 2026', NULL);
INSERT INTO public.geo_demografia_ibge VALUES (6, 1, NULL, 'faixa_etaria', '45 a 59 anos', 43652, 0.2200, 'TSE 2026', NULL);
INSERT INTO public.geo_demografia_ibge VALUES (7, 1, NULL, 'faixa_etaria', '60 anos ou mais', 21828, 0.1100, 'TSE 2026', NULL);
INSERT INTO public.geo_demografia_ibge VALUES (8, 1, 1, 'sexo', 'Feminino', 20790, 0.5400, 'Perfil Bairro Censo 2022', NULL);
INSERT INTO public.geo_demografia_ibge VALUES (9, 1, 1, 'sexo', 'Masculino', 17710, 0.4600, 'Perfil Bairro Censo 2022', NULL);
INSERT INTO public.geo_demografia_ibge VALUES (10, 1, 1, 'escolaridade', 'Superior', 11550, 0.3000, 'Perfil Bairro Censo 2022', NULL);


--
-- Data for Name: geo_eleitorado_tse; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.geo_eleitorado_tse VALUES (19, 3, NULL, 2026, 11, NULL, NULL, 15625, 14698, 22918, 2026, 'automatica', 'TSE:https://cdn.tse.jus.br/estatistica/sead/odsele/perfil_eleitorado/perfil_eleitorado_ATUAL.zip | IBGE:https://servicodados.ibge.gov.br/api/v3/agregados/6579/periodos/-1/variaveis/9324?localidades=N6[5200050]', 3, '2026-11-21 01:22:41.025402-03', 'e140d41ef9aadb899ec5b99fc28bc1f9fa485e6f0a532f73b8774456686b4739', 1);
INSERT INTO public.geo_eleitorado_tse VALUES (13, 1, NULL, 2026, 11, NULL, NULL, 200696, 191514, 312427, 2026, 'automatica', 'TSE:https://cdn.tse.jus.br/estatistica/sead/odsele/perfil_eleitorado/perfil_eleitorado_ATUAL.zip | IBGE:https://servicodados.ibge.gov.br/api/v3/agregados/6579/periodos/-1/variaveis/9324?localidades=N6[1505536]', 3, '2026-11-20 17:27:20.463052-03', '04bab4f6d9e2fb9b4e3ed967edaa5832bc95a7ba0d55c853b063c90f2f64855e', 1);
INSERT INTO public.geo_eleitorado_tse VALUES (22, 4811, NULL, 2026, 11, NULL, NULL, 754908, 726093, 1090229, 2026, 'automatica', 'TSE:https://cdn.tse.jus.br/estatistica/sead/odsele/perfil_eleitorado/perfil_eleitorado_ATUAL.zip | IBGE:https://servicodados.ibge.gov.br/api/v3/agregados/6579/periodos/-1/variaveis/9324?localidades=N6[2111300]', 3, '2026-11-21 01:58:58.918025-03', '66060169bcd36605781b90a374d5e9eab95d34ef59973d5d2e5bec595c64b35d', 1);
INSERT INTO public.geo_eleitorado_tse VALUES (12, 2, NULL, 2026, 11, NULL, NULL, 179024, 170302, 293344, 2026, 'automatica', 'TSE:https://cdn.tse.jus.br/estatistica/sead/odsele/perfil_eleitorado/perfil_eleitorado_ATUAL.zip | IBGE:https://servicodados.ibge.gov.br/api/v3/agregados/6579/periodos/-1/variaveis/9324?localidades=N6[1504208]', 3, '2026-11-21 00:18:04.340727-03', '1232df5de717a3ee64d39838c1a1faba6da0939422390253deaba08dabebc3cc', 1);
INSERT INTO public.geo_eleitorado_tse VALUES (23, 1930, NULL, 2026, 11, NULL, NULL, 1014314, 967687, 1511709, 2026, 'automatica', 'https://dadosabertos.tse.jus.br | https://servicodados.ibge.gov.br', 3, '2026-11-21 02:07:11.858809-03', '882cbb8d442c6120cb78da1acedf13625ead2a8bf4c4fc86d25c1a4085e1a419', 1);
INSERT INTO public.geo_eleitorado_tse VALUES (24, 582, NULL, 2026, 11, NULL, NULL, 1045522, 1003447, 1396157, 2026, 'automatica', 'https://dadosabertos.tse.jus.br | https://servicodados.ibge.gov.br', 3, '2026-11-21 02:08:34.988846-03', '133d1e3a5ebb756729b6b16ba6f42c105d4e591fa5f8c2555a54d2189e52054f', 1);


--
-- Data for Name: geo_estados; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.geo_estados VALUES (5, 15, 'PA', 'Pará', 'Norte', 8756324, 0);
INSERT INTO public.geo_estados VALUES (18, 32, 'ES', 'Espírito Santo', 'Sudeste', 4150692, 0);
INSERT INTO public.geo_estados VALUES (2, 12, 'AC', 'Acre', 'Norte', 887794, 0);
INSERT INTO public.geo_estados VALUES (16, 29, 'BA', 'Bahia', 'Nordeste', 14889472, 0);
INSERT INTO public.geo_estados VALUES (15, 28, 'SE', 'Sergipe', 'Nordeste', 2307255, 0);
INSERT INTO public.geo_estados VALUES (6, 16, 'AP', 'Amapá', 'Norte', 809953, 0);
INSERT INTO public.geo_estados VALUES (26, 52, 'GO', 'Goiás', 'Centro-Oeste', 7495033, 0);
INSERT INTO public.geo_estados VALUES (12, 25, 'PB', 'Paraíba', 'Nordeste', 4182828, 0);
INSERT INTO public.geo_estados VALUES (55, 11, 'RO', 'Rondônia', 'Norte', 1757338, 0);
INSERT INTO public.geo_estados VALUES (27, 53, 'DF', 'Distrito Federal', 'Centro-Oeste', 3009996, 0);
INSERT INTO public.geo_estados VALUES (23, 43, 'RS', 'Rio Grande do Sul', 'Sul', 11233317, 0);
INSERT INTO public.geo_estados VALUES (24, 50, 'MS', 'Mato Grosso do Sul', 'Centro-Oeste', 2946317, 0);
INSERT INTO public.geo_estados VALUES (11, 24, 'RN', 'Rio Grande do Norte', 'Nordeste', 3463737, 0);
INSERT INTO public.geo_estados VALUES (8, 21, 'MA', 'Maranhão', 'Nordeste', 7024557, 0);
INSERT INTO public.geo_estados VALUES (19, 33, 'RJ', 'Rio de Janeiro', 'Sudeste', 17225410, 0);
INSERT INTO public.geo_estados VALUES (25, 51, 'MT', 'Mato Grosso', 'Centro-Oeste', 3950330, 0);
INSERT INTO public.geo_estados VALUES (4, 14, 'RR', 'Roraima', 'Norte', 761012, 0);
INSERT INTO public.geo_estados VALUES (21, 41, 'PR', 'Paraná', 'Sul', 11952456, 0);
INSERT INTO public.geo_estados VALUES (14, 27, 'AL', 'Alagoas', 'Nordeste', 3221128, 0);
INSERT INTO public.geo_estados VALUES (3, 13, 'AM', 'Amazonas', 'Norte', 4360926, 0);
INSERT INTO public.geo_estados VALUES (17, 31, 'MG', 'Minas Gerais', 'Sudeste', 21460311, 0);
INSERT INTO public.geo_estados VALUES (22, 42, 'SC', 'Santa Catarina', 'Sul', 8312759, 0);
INSERT INTO public.geo_estados VALUES (20, 35, 'SP', 'São Paulo', 'Sudeste', 46179008, 0);
INSERT INTO public.geo_estados VALUES (13, 26, 'PE', 'Pernambuco', 'Nordeste', 9583176, 0);
INSERT INTO public.geo_estados VALUES (10, 23, 'CE', 'Ceará', 'Nordeste', 9302211, 0);
INSERT INTO public.geo_estados VALUES (9, 22, 'PI', 'Piauí', 'Nordeste', 3392617, 0);
INSERT INTO public.geo_estados VALUES (7, 17, 'TO', 'Tocantins', 'Norte', 1595994, 0);


--
-- Data for Name: geo_municipios; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.geo_municipios VALUES (133, 'Alta Floresta D''Oeste', 1100015, 22724, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (383, 'Ariquemes', 1100023, 109731, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (829, 'Cabixi', 1100031, 5640, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (866, 'Cacoal', 1100049, 98884, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (1228, 'Cerejeiras', 1100056, 16957, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (1321, 'Colorado do Oeste', 1100064, 16432, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (1432, 'Corumbiara', 1100072, 7938, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (1437, 'Costa Marques', 1100080, 13499, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (1705, 'Espigão D''Oeste', 1100098, 32960, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (1988, 'Guajará-Mirim', 1100106, 43633, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (2552, 'Jaru', 1100114, 55774, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (2583, 'Ji-Paraná', 1100122, 140800, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (2845, 'Machadinho D''Oeste', 1100130, 34229, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (3304, 'Nova Brasilândia D''Oeste', 1100148, 16251, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (3487, 'Ouro Preto do Oeste', 1100155, 38686, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (3791, 'Pimenta Bueno', 1100189, 39377, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (3, 'Abadia de Goiás', 5200050, 22918, 15625, 26, '93360');
INSERT INTO public.geo_municipios VALUES (4811, 'São Luís', 2111300, 1090229, 754908, 8, '9210');
INSERT INTO public.geo_municipios VALUES (1930, 'Goiânia', 5208707, 1511709, 1014314, 26, NULL);
INSERT INTO public.geo_municipios VALUES (582, 'Belém', 1501402, 1396157, 1045522, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3730, 'Peixe-Boi', 1505601, 8720, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4194, 'Rio Branco', 1200401, 390058, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (3978, 'Porto Velho', 1100205, 520379, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (4030, 'Presidente Médici', 1100254, 20372, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (4201, 'Rio Crespo', 1100262, 3781, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (4266, 'Rolim de Moura', 1100288, 63336, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (4427, 'Santa Luzia D''Oeste', 1100296, 7798, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (5519, 'Vilhena', 1100304, 110708, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (4844, 'São Miguel do Guaporé', 1100320, 22343, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (3345, 'Nova Mamoré', 1100338, 28894, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (185, 'Alvorada D''Oeste', 1100346, 13611, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (147, 'Alto Alegre dos Parecis', 1100379, 12213, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (160, 'Alto Paraíso', 1100403, 17471, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (814, 'Buritis', 1100452, 30573, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (3408, 'Novo Horizonte do Oeste', 1100502, 7894, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (839, 'Cacaulândia', 1100601, 4242, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (986, 'Campo Novo de Rondônia', 1100700, 8972, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (1019, 'Candeias do Jamari', 1100809, 24454, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (1176, 'Castanheiras', 1100908, 3445, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (1272, 'Chupinguaia', 1100924, 10250, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (1499, 'Cujubim', 1100940, 15872, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (1950, 'Governador Jorge Teixeira', 1101005, 8264, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (2398, 'Itapuã do Oeste', 1101104, 9247, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (3075, 'Ministro Andreazza', 1101203, 6389, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (3094, 'Mirante da Serra', 1101302, 9579, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (3157, 'Monte Negro', 1101401, 12100, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (3386, 'Nova União', 1101435, 6506, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (3613, 'Parecis', 1101450, 4356, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (3793, 'Pimenteiras do Oeste', 1101468, 2308, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (4040, 'Primavera de Rondônia', 1101476, 3259, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (4628, 'São Felipe D''Oeste', 1101484, 5571, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (4653, 'São Francisco do Guaporé', 1101492, 17601, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (4989, 'Seringueiras', 1101500, 12973, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (5195, 'Teixeirópolis', 1101559, 4507, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (5228, 'Theobroma', 1101609, 8383, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (5409, 'Urupá', 1101708, 11254, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (5417, 'Vale do Anari', 1101757, 8178, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (5418, 'Vale do Paraíso', 1101807, 6740, 0, 55, NULL);
INSERT INTO public.geo_municipios VALUES (29, 'Acrelândia', 1200013, 14762, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (412, 'Assis Brasil', 1200054, 8716, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (756, 'Brasiléia', 1200104, 28198, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (799, 'Bujari', 1200138, 14076, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (1086, 'Capixaba', 1200179, 11035, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (1489, 'Cruzeiro do Sul', 1200203, 99404, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (1682, 'Epitaciolândia', 1200252, 19997, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (1760, 'Feijó', 1200302, 37874, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (2611, 'Jordão', 1200328, 9972, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (2889, 'Mâncio Lima', 1200336, 20616, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (2903, 'Manoel Urbano', 1200344, 13057, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (2948, 'Marechal Thaumaturgo', 1200351, 18154, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (3874, 'Plácido de Castro', 1200385, 17088, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (3981, 'Porto Walter', 1200393, 11386, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (4262, 'Rodrigues Alves', 1200427, 15580, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (4474, 'Santa Rosa do Purus', 1200435, 7285, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (4971, 'Senador Guiomard', 1200450, 22447, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (4963, 'Sena Madureira', 1200500, 44170, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (5179, 'Tarauacá', 1200609, 47090, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (5562, 'Xapuri', 1200708, 19244, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (3947, 'Porto Acre', 1200807, 17585, 0, 2, NULL);
INSERT INTO public.geo_municipios VALUES (172, 'Alvarães', 1300029, 16938, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (197, 'Amaturá', 1300060, 11633, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (218, 'Anamã', 1300086, 9981, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (254, 'Anori', 1300102, 18135, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (288, 'Apuí', 1300144, 21971, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (421, 'Atalaia do Norte', 1300201, 15920, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (438, 'Autazes', 1300300, 46641, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (505, 'Barcelos', 1300409, 17805, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (545, 'Barreirinha', 1300508, 34025, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (604, 'Benjamin Constant', 1300607, 41261, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (619, 'Beruri', 1300631, 22842, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (653, 'Boa Vista do Ramos', 1300680, 27052, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (657, 'Boca do Acre', 1300706, 39176, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (730, 'Borba', 1300805, 34836, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (819, 'Caapiranga', 1300839, 14980, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (1050, 'Canutama', 1300904, 18327, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (1103, 'Carauari', 1301001, 31383, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (1114, 'Careiro', 1301100, 32289, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (1115, 'Careiro da Várzea', 1301159, 20081, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (1290, 'Coari', 1301209, 73403, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (1298, 'Codajás', 1301308, 24627, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (1647, 'Eirunepé', 1301407, 36027, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (1681, 'Envira', 1301506, 18062, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (1820, 'Fonte Boa', 1301605, 28491, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (1987, 'Guajará', 1301654, 14356, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (2074, 'Humaitá', 1301704, 64390, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (2242, 'Ipixuna', 1301803, 25792, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (2268, 'Iranduba', 1301852, 70248, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (2303, 'Itacoatiara', 1301902, 115218, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (2339, 'Itamarati', 1301951, 12150, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (2383, 'Itapiranga', 1302009, 11090, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (2533, 'Japurá', 1302108, 9527, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (2657, 'Juruá', 1302207, 11106, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (2667, 'Jutaí', 1302306, 28712, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (2671, 'Lábrea', 1302405, 50040, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (2884, 'Manacapuru', 1302504, 113042, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (2886, 'Manaquiri', 1302553, 15902, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (2888, 'Manaus', 1302603, 2327101, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (2900, 'Manicoré', 1302702, 58557, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (2913, 'Maraã', 1302801, 15716, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (3030, 'Maués', 1302900, 67021, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (3263, 'Nhamundá', 1303007, 21394, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (3359, 'Nova Olinda do Norte', 1303106, 27965, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (3395, 'Novo Airão', 1303205, 16648, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (3397, 'Novo Aripuanã', 1303304, 25506, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (3616, 'Parintins', 1303403, 101754, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (3662, 'Pauini', 1303502, 20330, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (4020, 'Presidente Figueiredo', 1303536, 33580, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (4240, 'Rio Preto da Eva', 1303569, 25342, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (4411, 'Santa Isabel do Rio Negro', 1303601, 13724, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (4556, 'Santo Antônio do Içá', 1303700, 30987, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (4661, 'São Gabriel da Cachoeira', 1303809, 58359, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (4856, 'São Paulo de Olivença', 1303908, 35619, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (4905, 'São Sebastião do Uatumã', 1303957, 12415, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (5053, 'Silves', 1304005, 12827, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (5112, 'Tabatinga', 1304062, 74384, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (5152, 'Tapauá', 1304104, 20849, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (5190, 'Tefé', 1304203, 81046, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (5261, 'Tonantins', 1304237, 20417, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (5347, 'Uarini', 1304260, 15815, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (5402, 'Urucará', 1304302, 19738, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (5406, 'Urucurituba', 1304401, 26373, 0, 3, NULL);
INSERT INTO public.geo_municipios VALUES (186, 'Amajari', 1400027, 16647, 0, 4, NULL);
INSERT INTO public.geo_municipios VALUES (144, 'Alto Alegre', 1400050, 24135, 0, 4, NULL);
INSERT INTO public.geo_municipios VALUES (646, 'Boa Vista', 1400100, 500965, 0, 4, NULL);
INSERT INTO public.geo_municipios VALUES (710, 'Bonfim', 1400159, 15922, 0, 4, NULL);
INSERT INTO public.geo_municipios VALUES (1042, 'Cantá', 1400175, 21659, 0, 4, NULL);
INSERT INTO public.geo_municipios VALUES (1090, 'Caracaraí', 1400209, 23061, 0, 4, NULL);
INSERT INTO public.geo_municipios VALUES (1149, 'Caroebe', 1400233, 12303, 0, 4, NULL);
INSERT INTO public.geo_municipios VALUES (2259, 'Iracema', 1400282, 11098, 0, 4, NULL);
INSERT INTO public.geo_municipios VALUES (3204, 'Mucajaí', 1400308, 20398, 0, 4, NULL);
INSERT INTO public.geo_municipios VALUES (3278, 'Normandia', 1400407, 16908, 0, 4, NULL);
INSERT INTO public.geo_municipios VALUES (3500, 'Pacaraima', 1400456, 24132, 0, 4, NULL);
INSERT INTO public.geo_municipios VALUES (4277, 'Rorainópolis', 1400472, 38840, 0, 4, NULL);
INSERT INTO public.geo_municipios VALUES (4687, 'São João da Baliza', 1400506, 10215, 0, 4, NULL);
INSERT INTO public.geo_municipios VALUES (4817, 'São Luiz do Anauá', 1400605, 7920, 0, 4, NULL);
INSERT INTO public.geo_municipios VALUES (5365, 'Uiramutã', 1400704, 16809, 0, 4, NULL);
INSERT INTO public.geo_municipios VALUES (7, 'Abaetetuba', 1500107, 173638, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (13, 'Abel Figueiredo', 1500131, 6250, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (21, 'Acará', 1500206, 63503, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (42, 'Afuá', 1500305, 40692, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (47, 'Água Azul do Norte', 1500347, 17246, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (109, 'Alenquer', 1500404, 76889, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (123, 'Almeirim', 1500503, 36545, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (135, 'Altamira', 1500602, 140450, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (215, 'Anajás', 1500701, 30482, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (220, 'Ananindeua', 1500800, 510563, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (222, 'Anapu', 1500859, 36304, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (427, 'Augusto Corrêa', 1500909, 48216, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (436, 'Aurora do Pará', 1500958, 24070, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (442, 'Aveiro', 1501006, 19531, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (455, 'Bagre', 1501105, 35640, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (459, 'Baião', 1501204, 57717, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (487, 'Bannach', 1501253, 4327, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (503, 'Barcarena', 1501303, 140756, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (599, 'Belterra', 1501451, 19191, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (603, 'Benevides', 1501501, 69703, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (695, 'Bom Jesus do Tocantins', 1501576, 19294, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (718, 'Bonito', 1501600, 12925, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (746, 'Bragança', 1501709, 133268, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (751, 'Brasil Novo', 1501725, 27635, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (778, 'Brejo Grande do Araguaia', 1501758, 6947, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (782, 'Breu Branco', 1501782, 46792, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (783, 'Breves', 1501808, 117028, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (800, 'Bujaru', 1501907, 25019, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (849, 'Cachoeira do Piriá', 1501956, 18881, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (848, 'Cachoeira do Arari', 1502004, 25683, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (935, 'Cametá', 1502103, 145843, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (1005, 'Canaã dos Carajás', 1502152, 92311, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (1051, 'Capanema', 1502202, 75791, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (1081, 'Capitão Poço', 1502301, 60663, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (1174, 'Castanhal', 1502400, 210592, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (1264, 'Chaves', 1502509, 21514, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (1304, 'Colares', 1502608, 13720, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (1338, 'Conceição do Araguaia', 1502707, 47187, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (1352, 'Concórdia do Pará', 1502756, 28253, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (1502, 'Cumaru do Norte', 1502764, 15354, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (1511, 'Curionópolis', 1502772, 21088, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (1521, 'Curralinho', 1502806, 37164, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (1523, 'Curuá', 1502855, 15069, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (1524, 'Curuçá', 1502905, 45330, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (1598, 'Dom Eliseu', 1502939, 63306, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (1650, 'Eldorado do Carajás', 1502954, 29154, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (1745, 'Faro', 1503002, 9208, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (1810, 'Floresta do Araguaia', 1503044, 18625, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (1891, 'Garrafão do Norte', 1503077, 25565, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (1929, 'Goianésia do Pará', 1503093, 26361, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (2052, 'Gurupá', 1503101, 34344, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (2149, 'Igarapé-Açu', 1503200, 37992, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (2150, 'Igarapé-Miri', 1503309, 69918, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (2210, 'Inhangapi', 1503408, 10813, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (2243, 'Ipixuna do Pará', 1503457, 28403, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (2280, 'Irituia', 1503507, 32780, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (2327, 'Itaituba', 1503606, 136990, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (2449, 'Itupiranga', 1503705, 52213, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (2476, 'Jacareacanga', 1503754, 27130, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (2488, 'Jacundá', 1503804, 37086, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (2660, 'Juruti', 1503903, 54546, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (2781, 'Limoeiro do Ajuru', 1504000, 32387, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (2856, 'Mãe do Rio', 1504059, 37881, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (2859, 'Magalhães Barata', 1504109, 8450, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (2, 'Marabá', 1504208, 293344, 179024, 5, '4839');
INSERT INTO public.geo_municipios VALUES (2919, 'Maracanã', 1504307, 27054, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (2928, 'Marapanim', 1504406, 28210, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (2973, 'Marituba', 1504422, 119859, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3040, 'Medicilândia', 1504455, 28718, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3043, 'Melgaço', 1504505, 30305, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3105, 'Mocajuba', 1504604, 28982, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3116, 'Moju', 1504703, 92688, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3117, 'Mojuí dos Campos', 1504752, 26305, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3135, 'Monte Alegre', 1504802, 64350, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3203, 'Muaná', 1504901, 50314, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3319, 'Nova Esperança do Piriá', 1504950, 21346, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3337, 'Nova Ipixuna', 1504976, 14383, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3383, 'Nova Timboteua', 1505007, 13147, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3419, 'Novo Progresso', 1505031, 37570, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3420, 'Novo Repartimento', 1505064, 63836, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3429, 'Óbidos', 1505106, 55774, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3433, 'Oeiras do Pará', 1505205, 37078, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3461, 'Oriximiná', 1505304, 73301, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3475, 'Ourém', 1505403, 18886, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3478, 'Ourilândia do Norte', 1505437, 35585, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3498, 'Pacajá', 1505486, 43882, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3523, 'Palestina do Pará', 1505494, 7041, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3571, 'Paragominas', 1505502, 114128, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (1, 'Parauapebas', 1505536, 312427, 200696, 5, '5835');
INSERT INTO public.geo_municipios VALUES (3657, 'Pau D''Arco', 1505551, 7410, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3773, 'Piçarra', 1505635, 13390, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3873, 'Placas', 1505650, 18258, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3910, 'Ponta de Pedras', 1505700, 25707, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3944, 'Portel', 1505809, 68236, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (3957, 'Porto de Moz', 1505908, 44552, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4004, 'Prainha', 1506005, 39132, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4038, 'Primavera', 1506104, 11424, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4063, 'Quatipuru', 1506112, 11807, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4114, 'Redenção', 1506138, 93414, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4228, 'Rio Maria', 1506161, 19250, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4274, 'Rondon do Pará', 1506187, 57452, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4292, 'Rurópolis', 1506195, 37042, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4318, 'Salinópolis', 1506203, 49140, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4336, 'Salvaterra', 1506302, 25925, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4353, 'Santa Bárbara do Pará', 1506351, 22764, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4379, 'Santa Cruz do Arari', 1506401, 7599, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4413, 'Santa Izabel do Pará', 1506500, 80039, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4425, 'Santa Luzia do Pará', 1506559, 21370, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4435, 'Santa Maria das Barreiras', 1506583, 17051, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4441, 'Santa Maria do Pará', 1506609, 25930, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4505, 'Santana do Araguaia', 1506708, 29273, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4525, 'Santarém', 1506807, 364298, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4526, 'Santarém Novo', 1506906, 6362, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4569, 'Santo Antônio do Tauá', 1507003, 29330, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4604, 'São Caetano de Odivelas', 1507102, 17267, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4619, 'São Domingos do Araguaia', 1507151, 21475, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4621, 'São Domingos do Capim', 1507201, 32655, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4636, 'São Félix do Xingu', 1507300, 63393, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4656, 'São Francisco do Pará', 1507409, 15439, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4666, 'São Geraldo do Araguaia', 1507458, 24882, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4695, 'São João da Ponta', 1507466, 4432, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4705, 'São João de Pirabas', 1507474, 21505, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4707, 'São João do Araguaia', 1507508, 14338, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4843, 'São Miguel do Guamá', 1507607, 56135, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4891, 'São Sebastião da Boa Vista', 1507706, 27853, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4933, 'Sapucaia', 1507755, 6261, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (4973, 'Senador José Porfírio', 1507805, 25517, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (5092, 'Soure', 1507904, 25409, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (5128, 'Tailândia', 1507953, 75062, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (5216, 'Terra Alta', 1507961, 10858, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (5225, 'Terra Santa', 1507979, 19912, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (5260, 'Tomé-Açu', 1508001, 73762, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (5270, 'Tracuateua', 1508035, 30612, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (5273, 'Trairão', 1508050, 15484, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (5311, 'Tucumã', 1508084, 43270, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (5313, 'Tucuruí', 1508100, 96004, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (5368, 'Ulianópolis', 1508126, 39153, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (5398, 'Uruará', 1508159, 45984, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (5504, 'Vigia', 1508209, 54309, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (5528, 'Viseu', 1508308, 62398, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (5542, 'Vitória do Xingu', 1508357, 16686, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (5566, 'Xinguara', 1508407, 58508, 0, 5, NULL);
INSERT INTO public.geo_municipios VALUES (5003, 'Serra do Navio', 1600055, 5019, 0, 6, NULL);
INSERT INTO public.geo_municipios VALUES (188, 'Amapá', 1600105, 8447, 0, 6, NULL);
INSERT INTO public.geo_municipios VALUES (3693, 'Pedra Branca do Amapari', 1600154, 13971, 0, 6, NULL);
INSERT INTO public.geo_municipios VALUES (907, 'Calçoene', 1600204, 11527, 0, 6, NULL);
INSERT INTO public.geo_municipios VALUES (1529, 'Cutias', 1600212, 4722, 0, 6, NULL);
INSERT INTO public.geo_municipios VALUES (1784, 'Ferreira Gomes', 1600238, 7220, 0, 6, NULL);
INSERT INTO public.geo_municipios VALUES (2426, 'Itaubal', 1600253, 6147, 0, 6, NULL);
INSERT INTO public.geo_municipios VALUES (2746, 'Laranjal do Jari', 1600279, 37781, 0, 6, NULL);
INSERT INTO public.geo_municipios VALUES (2834, 'Macapá', 1600303, 491987, 0, 6, NULL);
INSERT INTO public.geo_municipios VALUES (3036, 'Mazagão', 1600402, 23958, 0, 6, NULL);
INSERT INTO public.geo_municipios VALUES (3434, 'Oiapoque', 1600501, 31071, 0, 6, NULL);
INSERT INTO public.geo_municipios VALUES (3967, 'Porto Grande', 1600535, 19103, 0, 6, NULL);
INSERT INTO public.geo_municipios VALUES (3996, 'Pracuúba', 1600550, 4053, 0, 6, NULL);
INSERT INTO public.geo_municipios VALUES (4496, 'Santana', 1600600, 119224, 0, 6, NULL);
INSERT INTO public.geo_municipios VALUES (5181, 'Tartarugalzinho', 1600709, 13846, 0, 6, NULL);
INSERT INTO public.geo_municipios VALUES (5540, 'Vitória do Jari', 1600808, 11877, 0, 6, NULL);
INSERT INTO public.geo_municipios VALUES (17, 'Abreulândia', 1700251, 2695, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (82, 'Aguiarnópolis', 1700301, 4469, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (120, 'Aliança do Tocantins', 1700350, 5172, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (122, 'Almas', 1700400, 6428, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (179, 'Alvorada', 1700707, 9161, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (219, 'Ananás', 1701002, 10736, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (242, 'Angico', 1701051, 2889, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (274, 'Aparecida do Rio Negro', 1701101, 5152, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (312, 'Aragominas', 1701309, 5302, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (313, 'Araguacema', 1701903, 6006, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (314, 'Araguaçu', 1702000, 8213, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (316, 'Araguaína', 1702109, 184495, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (318, 'Araguanã', 1702158, 4263, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (322, 'Araguatins', 1702208, 33364, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (333, 'Arapoema', 1702307, 5425, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (394, 'Arraias', 1702406, 10500, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (426, 'Augustinópolis', 1702554, 18341, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (437, 'Aurora do Tocantins', 1702703, 3415, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (446, 'Axixá do Tocantins', 1702901, 10799, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (447, 'Babaçulândia', 1703008, 7498, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (486, 'Bandeirantes do Tocantins', 1703057, 3575, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (527, 'Barra do Ouro', 1703073, 4691, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (556, 'Barrolândia', 1703107, 4866, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (615, 'Bernardo Sayão', 1703206, 4298, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (694, 'Bom Jesus do Tocantins', 1703305, 4221, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (755, 'Brasilândia do Tocantins', 1703602, 2009, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (769, 'Brejinho de Nazaré', 1703701, 4752, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (807, 'Buriti do Tocantins', 1703800, 10737, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (858, 'Cachoeirinha', 1703826, 1973, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (997, 'Campos Lindos', 1703842, 9028, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1122, 'Cariri do Tocantins', 1703867, 4184, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1139, 'Carmolândia', 1703883, 2237, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1154, 'Carrasco Bonito', 1703891, 3326, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1166, 'Caseara', 1703909, 5047, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1220, 'Centenário', 1704105, 2088, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1250, 'Chapada de Areia', 1704600, 1585, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1249, 'Chapada da Natividade', 1705102, 3169, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1311, 'Colinas do Tocantins', 1705508, 36451, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1323, 'Combinado', 1705557, 4916, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1347, 'Conceição do Tocantins', 1705607, 3929, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1444, 'Couto Magalhães', 1706001, 5563, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1461, 'Cristalândia', 1706100, 6349, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1472, 'Crixás do Tocantins', 1706258, 1491, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1533, 'Darcinópolis', 1706506, 6130, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1562, 'Dianópolis', 1707009, 17905, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1580, 'Divinópolis do Tocantins', 1707108, 7388, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1589, 'Dois Irmãos do Tocantins', 1707207, 6311, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1638, 'Dueré', 1707306, 4289, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1702, 'Esperantina', 1707405, 7281, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1750, 'Fátima', 1707553, 3487, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1790, 'Figueirópolis', 1707652, 5331, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1792, 'Filadélfia', 1707702, 7746, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1831, 'Formoso do Araguaia', 1708205, 19517, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (5115, 'Tabocão', 1708254, 3804, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1933, 'Goianorte', 1708304, 4824, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1935, 'Goiatins', 1709005, 12884, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (2011, 'Guaraí', 1709302, 25975, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (2053, 'Gurupi', 1709500, 90818, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (2255, 'Ipueiras', 1709807, 1625, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (2299, 'Itacajá', 1710508, 6950, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (2317, 'Itaguatins', 1710706, 5116, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (2386, 'Itapiratins', 1710904, 3692, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (2393, 'Itaporã do Tocantins', 1711100, 2464, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (2562, 'Jaú do Tocantins', 1711506, 3389, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (2623, 'Juarina', 1711803, 2311, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (2687, 'Lagoa da Confusão', 1711902, 16934, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (2701, 'Lagoa do Tocantins', 1711951, 3616, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (2725, 'Lajeado', 1712009, 3595, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (2755, 'Lavandeira', 1712157, 1679, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (2792, 'Lizarda', 1712405, 2912, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (2828, 'Luzinópolis', 1712454, 2819, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (2957, 'Marianópolis do Tocantins', 1712504, 4812, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3000, 'Mateiros', 1712702, 2955, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3032, 'Maurilândia do Tocantins', 1712801, 3171, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3080, 'Miracema do Tocantins', 1713205, 18576, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3092, 'Miranorte', 1713304, 13090, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3153, 'Monte do Carmo', 1713601, 5614, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3160, 'Monte Santo do Tocantins', 1713700, 2541, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3546, 'Palmeiras do Tocantins', 1713809, 4806, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3228, 'Muricilândia', 1713957, 3517, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3245, 'Natividade', 1714203, 8950, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3250, 'Nazaré', 1714302, 4684, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3355, 'Nova Olinda', 1714880, 10592, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3373, 'Nova Rosalândia', 1715002, 3362, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3394, 'Novo Acordo', 1715101, 4134, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3396, 'Novo Alegre', 1715150, 1794, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3411, 'Novo Jardim', 1715259, 2241, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3452, 'Oliveira de Fátima', 1715507, 1228, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3543, 'Palmeirante', 1715705, 4900, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3548, 'Palmeirópolis', 1715754, 7090, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3584, 'Paraíso do Tocantins', 1716109, 56223, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3590, 'Paranã', 1716208, 10899, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3658, 'Pau D''Arco', 1716307, 4030, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3715, 'Pedro Afonso', 1716505, 15051, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3729, 'Peixe', 1716604, 9332, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3743, 'Pequizeiro', 1716653, 5032, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (1312, 'Colméia', 1716703, 9152, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3800, 'Pindorama do Tocantins', 1717008, 4602, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3852, 'Piraquê', 1717206, 2195, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3870, 'Pium', 1717503, 7440, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3920, 'Ponte Alta do Bom Jesus', 1717800, 4266, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3922, 'Ponte Alta do Tocantins', 1717909, 7905, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3951, 'Porto Alegre do Tocantins', 1718006, 2967, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3971, 'Porto Nacional', 1718204, 70507, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4003, 'Praia Norte', 1718303, 9640, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4026, 'Presidente Kennedy', 1718402, 2983, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4053, 'Pugmil', 1718451, 2215, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4113, 'Recursolândia', 1718501, 3438, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4146, 'Riachinho', 1718550, 4020, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4202, 'Rio da Conceição', 1718659, 1832, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4217, 'Rio dos Bois', 1718709, 2858, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4244, 'Rio Sono', 1718758, 4642, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4338, 'Sampaio', 1718808, 4422, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4341, 'Sandolândia', 1718840, 3927, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4392, 'Santa Fé do Araguaia', 1718865, 7575, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4444, 'Santa Maria do Tocantins', 1718881, 2707, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4464, 'Santa Rita do Tocantins', 1718899, 2306, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4476, 'Santa Rosa do Tocantins', 1718907, 4809, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4483, 'Santa Tereza do Tocantins', 1719004, 2925, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4491, 'Santa Terezinha do Tocantins', 1720002, 2459, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4593, 'São Bento do Tocantins', 1720101, 6070, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4635, 'São Félix do Tocantins', 1720150, 1919, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4849, 'São Miguel do Tocantins', 1720200, 14286, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4886, 'São Salvador do Tocantins', 1720259, 2329, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4904, 'São Sebastião do Tocantins', 1720309, 4176, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (4917, 'São Valério', 1720499, 4561, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (5049, 'Silvanópolis', 1720655, 5267, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (5072, 'Sítio Novo do Tocantins', 1720804, 11554, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (5095, 'Sucupira', 1720853, 1583, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (5126, 'Taguatinga', 1720903, 14153, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (5131, 'Taipas do Tocantins', 1720937, 2099, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (5134, 'Talismã', 1720978, 2501, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (3533, 'Palmas', 1721000, 333154, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (5251, 'Tocantínia', 1721109, 7851, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (5252, 'Tocantinópolis', 1721208, 23246, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (5332, 'Tupirama', 1721257, 2045, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (5333, 'Tupiratins', 1721307, 1875, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (5551, 'Wanderlândia', 1722081, 10718, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (5558, 'Xambioá', 1722107, 10591, 0, 7, NULL);
INSERT INTO public.geo_municipios VALUES (19, 'Açailândia', 2100055, 110703, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (40, 'Afonso Cunha', 2100105, 6309, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (56, 'Água Doce do Maranhão', 2100154, 12474, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (97, 'Alcântara', 2100204, 18675, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (102, 'Aldeias Altas', 2100303, 23772, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (136, 'Altamira do Maranhão', 2100402, 6534, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (145, 'Alto Alegre do Maranhão', 2100436, 24515, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (146, 'Alto Alegre do Pindaré', 2100477, 26241, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (163, 'Alto Parnaíba', 2100501, 11401, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (189, 'Amapá do Maranhão', 2100550, 7395, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (195, 'Amarante do Maranhão', 2100600, 38337, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (216, 'Anajatuba', 2100709, 26275, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (223, 'Anapurus', 2100808, 14115, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (281, 'Apicum-Açu', 2100832, 17693, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (319, 'Araguanã', 2100873, 11253, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (323, 'Araioses', 2100907, 40190, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (327, 'Arame', 2100956, 27782, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (347, 'Arari', 2101004, 30585, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (445, 'Axixá', 2101103, 12101, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (448, 'Bacabal', 2101202, 107874, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (449, 'Bacabeira', 2101251, 17498, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (450, 'Bacuri', 2101301, 16957, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (451, 'Bacurituba', 2101350, 5376, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (476, 'Balsas', 2101400, 106332, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (493, 'Barão de Grajaú', 2101509, 19524, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (522, 'Barra do Corda', 2101608, 87830, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (546, 'Barreirinhas', 2101707, 68439, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (581, 'Belágua', 2101731, 8782, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (577, 'Bela Vista do Maranhão', 2101772, 12132, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (601, 'Benedito Leite', 2101806, 5601, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (609, 'Bequimão', 2101905, 19955, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (614, 'Bernardo do Mearim', 2101939, 5994, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (651, 'Boa Vista do Gurupi', 2101970, 7792, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (672, 'Bom Jardim', 2102002, 33850, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (685, 'Bom Jesus das Selvas', 2102036, 29620, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (697, 'Bom Lugar', 2102077, 12333, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (770, 'Brejo', 2102101, 35382, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (773, 'Brejo de Areia', 2102150, 9343, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (803, 'Buriti', 2102200, 30925, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (805, 'Buriti Bravo', 2102309, 22937, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (810, 'Buriticupu', 2102325, 56590, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (813, 'Buritirana', 2102358, 13098, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (854, 'Cachoeira Grande', 2102374, 10057, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (895, 'Cajapió', 2102408, 10331, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (896, 'Cajari', 2102507, 16652, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1768, 'Felipe Guerra', 2403707, 6485, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (944, 'Campestre do Maranhão', 2102556, 12522, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1024, 'Cândido Mendes', 2102606, 20464, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1046, 'Cantanhede', 2102705, 25131, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1073, 'Capinzal do Norte', 2102754, 11696, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1150, 'Carolina', 2102804, 24630, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1156, 'Carutapera', 2102903, 24950, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1208, 'Caxias', 2103000, 163650, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1212, 'Cedral', 2103109, 10448, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1224, 'Central do Maranhão', 2103125, 7209, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1226, 'Centro do Guilherme', 2103158, 12715, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1227, 'Centro Novo do Maranhão', 2103174, 16432, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1257, 'Chapadinha', 2103208, 84564, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1278, 'Cidelândia', 2103257, 13131, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1299, 'Codó', 2103307, 118272, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1300, 'Coelho Neto', 2103406, 42774, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1309, 'Colinas', 2103505, 41826, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1343, 'Conceição do Lago-Açu', 2103554, 15291, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1398, 'Coroatá', 2103604, 61324, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1525, 'Cururupu', 2103703, 32598, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1538, 'Davinópolis', 2103752, 14863, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1605, 'Dom Pedro', 2103802, 23607, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1640, 'Duque Bacelar', 2103901, 10439, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1703, 'Esperantinópolis', 2104008, 18743, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1719, 'Estreito', 2104057, 34293, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1766, 'Feira Nova do Maranhão', 2104073, 8239, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1778, 'Fernando Falcão', 2104081, 11250, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1825, 'Formosa da Serra Negra', 2104099, 18164, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1837, 'Fortaleza dos Nogueiras', 2104107, 12974, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1840, 'Fortuna', 2104206, 17348, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1921, 'Godofredo Viana', 2104305, 10425, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1940, 'Gonçalves Dias', 2104404, 17580, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1945, 'Governador Archer', 2104503, 10480, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1948, 'Governador Edison Lobão', 2104552, 19010, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1949, 'Governador Eugênio Barros', 2104602, 14269, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1952, 'Governador Luiz Rocha', 2104628, 7213, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1954, 'Governador Newton Bello', 2104651, 11004, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1955, 'Governador Nunes Freire', 2104677, 23493, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1958, 'Graça Aranha', 2104701, 6160, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1960, 'Grajaú', 2104800, 75281, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2045, 'Guimarães', 2104909, 10412, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2075, 'Humberto de Campos', 2105005, 26552, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2134, 'Icatu', 2105104, 25332, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2147, 'Igarapé do Meio', 2105153, 14411, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2148, 'Igarapé Grande', 2105203, 10460, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2187, 'Imperatriz', 2105302, 286383, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2323, 'Itaipava do Grajaú', 2105351, 14142, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2367, 'Itapecuru Mirim', 2105401, 62260, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2433, 'Itinga do Maranhão', 2105427, 22863, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2558, 'Jatobá', 2105450, 7577, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2567, 'Jenipapo dos Vieiras', 2105476, 17555, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2595, 'João Lisboa', 2105500, 25331, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2618, 'Joselândia', 2105609, 15221, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2639, 'Junco do Maranhão', 2105658, 5287, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2679, 'Lago da Pedra', 2105708, 45857, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2680, 'Lago do Junco', 2105807, 9676, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2682, 'Lago Verde', 2105906, 15062, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2697, 'Lagoa do Mato', 2105922, 10804, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2681, 'Lago dos Rodrigues', 2105948, 8963, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2709, 'Lagoa Grande do Maranhão', 2105963, 11749, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2728, 'Lajeado Novo', 2105989, 7236, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2775, 'Lima Campos', 2106003, 11560, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2800, 'Loreto', 2106102, 11891, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2811, 'Luís Domingues', 2106201, 7379, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2860, 'Magalhães de Almeida', 2106300, 13873, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2915, 'Maracaçumé', 2106326, 21768, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2925, 'Marajá do Sena', 2106359, 7142, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2927, 'Maranhãozinho', 2106375, 14097, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (2996, 'Mata Roma', 2106409, 17618, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3009, 'Matinha', 2106508, 22549, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3019, 'Matões', 2106607, 33350, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3020, 'Matões do Norte', 2106631, 18087, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3063, 'Milagres do Maranhão', 2106672, 9079, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3081, 'Mirador', 2106706, 21552, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3088, 'Miranda do Norte', 2106755, 24371, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3102, 'Mirinzal', 2106805, 14298, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3120, 'Monção', 2106904, 28526, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3166, 'Montes Altos', 2107001, 9304, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3195, 'Morros', 2107100, 19033, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3268, 'Nina Rodrigues', 2107209, 14621, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3313, 'Nova Colinas', 2107258, 5152, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3336, 'Nova Iorque', 2107308, 4405, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3358, 'Nova Olinda do Maranhão', 2107357, 14302, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3438, 'Olho d''Água das Cunhãs', 2107407, 18281, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3448, 'Olinda Nova do Maranhão', 2107456, 13932, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3503, 'Paço do Lumiar', 2107506, 153903, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3542, 'Palmeirândia', 2107605, 21702, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3576, 'Paraibano', 2107704, 18564, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3625, 'Parnarama', 2107803, 32212, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3635, 'Passagem Franca', 2107902, 17590, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3644, 'Pastos Bons', 2108009, 19284, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3667, 'Paulino Neves', 2108058, 17625, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3679, 'Paulo Ramos', 2108108, 20803, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3711, 'Pedreiras', 2108207, 38239, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3720, 'Pedro do Rosário', 2108256, 24989, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3735, 'Penalva', 2108306, 33463, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3750, 'Peri Mirim', 2108405, 11187, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3753, 'Peritoró', 2108454, 20896, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3796, 'Pindaré-Mirim', 2108504, 32560, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3815, 'Pinheiro', 2108603, 88241, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3823, 'Pio XII', 2108702, 22378, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3845, 'Pirapemas', 2108801, 18143, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3888, 'Poção de Pedras', 2108900, 17351, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3966, 'Porto Franco', 2109007, 24618, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (3975, 'Porto Rico do Maranhão', 2109056, 6092, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4017, 'Presidente Dutra', 2109106, 46631, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4023, 'Presidente Juscelino', 2109205, 11616, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4029, 'Presidente Médici', 2109239, 4690, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4034, 'Presidente Sarney', 2109270, 17936, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4036, 'Presidente Vargas', 2109304, 10791, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4042, 'Primeira Cruz', 2109403, 13918, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4106, 'Raposa', 2109452, 32246, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4140, 'Riachão', 2109502, 22776, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4160, 'Ribamar Fiquene', 2109551, 7605, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4279, 'Rosário', 2109601, 39759, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4337, 'Sambaíba', 2109700, 6238, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4396, 'Santa Filomena do Maranhão', 2109759, 6828, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4400, 'Santa Helena', 2109809, 43278, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4406, 'Santa Inês', 2109908, 88320, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4420, 'Santa Luzia', 2110005, 58667, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4426, 'Santa Luzia do Paruá', 2110039, 24907, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4450, 'Santa Quitéria do Maranhão', 2110104, 24501, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4451, 'Santa Rita', 2110203, 38625, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (1779, 'Fernando Pedroza', 2403756, 3041, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4514, 'Santana do Maranhão', 2110237, 10744, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4533, 'Santo Amaro do Maranhão', 2110278, 14294, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4570, 'Santo Antônio dos Lopes', 2110302, 14632, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4584, 'São Benedito do Rio Preto', 2110401, 18825, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4588, 'São Bento', 2110500, 48280, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4597, 'São Bernardo', 2110609, 27930, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4620, 'São Domingos do Azeitão', 2110658, 8255, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4623, 'São Domingos do Maranhão', 2110708, 35269, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4630, 'São Félix de Balsas', 2110807, 4487, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4650, 'São Francisco do Brejão', 2110856, 9184, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4654, 'São Francisco do Maranhão', 2110906, 12367, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4684, 'São João Batista', 2111003, 18871, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4711, 'São João do Carú', 2111029, 12305, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4721, 'São João do Paraíso', 2111052, 10078, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4727, 'São João do Soter', 2111078, 17252, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4731, 'São João dos Patos', 2111102, 25926, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4761, 'São José de Ribamar', 2111201, 260695, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4796, 'São José dos Basílios', 2111250, 7087, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4816, 'São Luís Gonzaga do Maranhão', 2111409, 18097, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4829, 'São Mateus do Maranhão', 2111508, 40191, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4860, 'São Pedro da Água Branca', 2111532, 14829, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4875, 'São Pedro dos Crentes', 2111573, 6018, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4878, 'São Raimundo das Mangabeiras', 2111607, 19184, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4879, 'São Raimundo do Doca Bezerra', 2111631, 5755, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4881, 'São Roberto', 2111672, 4554, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4925, 'São Vicente Ferrer', 2111706, 19848, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4945, 'Satubinha', 2111722, 8770, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4964, 'Senador Alexandre Costa', 2111748, 10449, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (4974, 'Senador La Rocque', 2111763, 15052, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (5017, 'Serrano do Maranhão', 2111789, 10488, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (5071, 'Sítio Novo', 2111805, 17470, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (5096, 'Sucupira do Norte', 2111904, 10470, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (5097, 'Sucupira do Riachão', 2111953, 5076, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (5184, 'Tasso Fragoso', 2112001, 9150, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (5240, 'Timbiras', 2112100, 27314, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (5244, 'Timon', 2112209, 183123, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (5306, 'Trizidela do Vale', 2112233, 23137, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (5314, 'Tufilândia', 2112274, 5634, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (5321, 'Tuntum', 2112308, 37331, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (5334, 'Turiaçu', 2112407, 39070, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (5335, 'Turilândia', 2112456, 33383, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (5346, 'Tutóia', 2112506, 55107, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (5393, 'Urbano Santos', 2112605, 34216, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (5438, 'Vargem Grande', 2112704, 44359, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (5489, 'Viana', 2112803, 53229, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (5513, 'Vila Nova dos Martírios', 2112852, 10549, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (5541, 'Vitória do Mearim', 2112902, 31866, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (5544, 'Vitorino Freire', 2113009, 31933, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (5570, 'Zé Doca', 2114007, 41704, 0, 8, NULL);
INSERT INTO public.geo_municipios VALUES (25, 'Acauã', 2200053, 6309, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (44, 'Agricolândia', 2200103, 5010, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (51, 'Água Branca', 2200202, 18269, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (93, 'Alagoinha do Piauí', 2200251, 6853, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (106, 'Alegrete do Piauí', 2200277, 4696, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (157, 'Alto Longá', 2200301, 13723, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (170, 'Altos', 2200400, 50509, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (182, 'Alvorada do Gurguéia', 2200459, 5488, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (194, 'Amarante', 2200509, 17602, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (241, 'Angical do Piauí', 2200608, 7000, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (251, 'Anísio de Abreu', 2200707, 9665, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (259, 'Antônio Almeida', 2200806, 3240, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (389, 'Aroazes', 2200905, 5395, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (391, 'Aroeiras do Itaim', 2200954, 2787, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (392, 'Arraial', 2201002, 4510, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (416, 'Assunção do Piauí', 2201051, 7595, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (443, 'Avelino Lopes', 2201101, 11129, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (461, 'Baixa Grande do Ribeiro', 2201150, 14114, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (511, 'Barra D''Alcântara', 2201176, 4107, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (541, 'Barras', 2201200, 49856, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (544, 'Barreiras do Piauí', 2201309, 3338, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (553, 'Barro Duro', 2201408, 6719, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (564, 'Batalha', 2201507, 27161, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (579, 'Bela Vista do Piauí', 2201556, 4147, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (587, 'Belém do Piauí', 2201572, 3523, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (600, 'Beneditinos', 2201606, 10084, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (617, 'Bertolínia', 2201705, 5727, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (621, 'Betânia do Piauí', 2201739, 6607, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (640, 'Boa Hora', 2201770, 7104, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (658, 'Bocaina', 2201804, 4106, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (677, 'Bom Jesus', 2201903, 30965, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (699, 'Bom Princípio do Piauí', 2201919, 5821, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (712, 'Bonfim do Piauí', 2201929, 6142, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (725, 'Boqueirão do Piauí', 2201945, 6683, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (757, 'Brasileira', 2201960, 8707, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (775, 'Brejo do Piauí', 2201988, 3958, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (808, 'Buriti dos Lopes', 2202000, 20161, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (809, 'Buriti dos Montes', 2202026, 7498, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (827, 'Cabeceiras do Piauí', 2202059, 10481, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (899, 'Cajazeiras do Piauí', 2202075, 3124, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (903, 'Cajueiro da Praia', 2202083, 8284, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (913, 'Caldeirão Grande do Piauí', 2202091, 5599, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (955, 'Campinas do Piauí', 2202109, 4964, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (962, 'Campo Alegre do Fidalgo', 2202117, 4633, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (977, 'Campo Grande do Piauí', 2202133, 6233, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (979, 'Campo Largo do Piauí', 2202174, 7699, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (983, 'Campo Maior', 2202208, 47160, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1014, 'Canavieira', 2202251, 3381, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1047, 'Canto do Buriti', 2202307, 19613, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1077, 'Capitão de Campos', 2202406, 11374, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1079, 'Capitão Gervásio Oliveira', 2202455, 4076, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1091, 'Caracol', 2202505, 10553, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1106, 'Caraúbas do Piauí', 2202539, 5587, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1118, 'Caridade do Piauí', 2202554, 5189, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1179, 'Castelo do Piauí', 2202604, 19674, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1210, 'Caxingó', 2202653, 5704, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1291, 'Cocal', 2202703, 29386, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1292, 'Cocal de Telha', 2202711, 5057, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1294, 'Cocal dos Alves', 2202729, 6621, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1303, 'Coivaras', 2202737, 4265, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1316, 'Colônia do Gurguéia', 2202752, 6301, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1317, 'Colônia do Piauí', 2202778, 7025, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1339, 'Conceição do Canindé', 2202802, 5092, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1408, 'Coronel José Dias', 2202851, 4278, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1423, 'Corrente', 2202901, 28477, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1462, 'Cristalândia do Piauí', 2203008, 7411, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1469, 'Cristino Castro', 2203107, 10828, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1510, 'Curimatá', 2203206, 11606, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1515, 'Currais', 2203230, 4985, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1522, 'Curralinhos', 2203255, 4760, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1519, 'Curral Novo do Piauí', 2203271, 5196, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1543, 'Demerval Lobão', 2203305, 17294, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1570, 'Dirceu Arcoverde', 2203354, 7278, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1599, 'Dom Expedito Lopes', 2203404, 6366, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1610, 'Domingos Mourão', 2203420, 4121, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1601, 'Dom Inocêncio', 2203453, 9330, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1652, 'Elesbão Veloso', 2203503, 13704, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1654, 'Eliseu Martins', 2203602, 4409, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1701, 'Esperantina', 2203701, 42873, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1749, 'Fartura do Piauí', 2203750, 5437, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1806, 'Flores do Piauí', 2203800, 4515, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1811, 'Floresta do Piauí', 2203859, 2402, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1814, 'Floriano', 2203909, 64614, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1846, 'Francinópolis', 2204006, 4448, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1848, 'Francisco Ayres', 2204105, 4545, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1853, 'Francisco Macedo', 2204154, 2985, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1856, 'Francisco Santos', 2204204, 8334, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1870, 'Fronteiras', 2204303, 10310, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1900, 'Geminiano', 2204352, 5619, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1911, 'Gilbués', 2204402, 11219, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (1979, 'Guadalupe', 2204501, 10482, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2035, 'Guaribas', 2204550, 4339, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2071, 'Hugo Napoleão', 2204600, 3538, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2171, 'Ilha Grande', 2204659, 9540, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2214, 'Inhuma', 2204709, 15286, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2240, 'Ipiranga do Piauí', 2204808, 9638, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2282, 'Isaías Coelho', 2204907, 7770, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2321, 'Itainópolis', 2205003, 10958, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2428, 'Itaueira', 2205102, 10463, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2484, 'Jacobina do Piauí', 2205151, 5708, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2508, 'Jaicós', 2205201, 17768, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2545, 'Jardim do Mulato', 2205250, 4272, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2560, 'Jatobá do Piauí', 2205276, 4554, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2578, 'Jerumenha', 2205300, 4612, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2592, 'João Costa', 2205359, 3034, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2604, 'Joaquim Pires', 2205409, 14270, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2607, 'Joca Marques', 2205458, 5566, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2615, 'José de Freitas', 2205508, 44959, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2628, 'Juazeiro do Piauí', 2205516, 5306, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2635, 'Júlio Borges', 2205524, 5503, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2654, 'Jurema', 2205532, 4498, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2719, 'Lagoinha do Piauí', 2205540, 3000, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2684, 'Lagoa Alegre', 2205557, 8477, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2695, 'Lagoa do Barro do Piauí', 2205565, 5194, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2693, 'Lagoa de São Francisco', 2205573, 6443, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2699, 'Lagoa do Piauí', 2205581, 5061, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2700, 'Lagoa do Sítio', 2205599, 4555, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2740, 'Landri Sales', 2205607, 5306, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2810, 'Luís Correia', 2205706, 32015, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2827, 'Luzilândia', 2205805, 26189, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2852, 'Madeiro', 2205854, 8243, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2901, 'Manoel Emídio', 2205904, 5316, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2943, 'Marcolândia', 2205953, 8857, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2944, 'Marcos Parente', 2206001, 4876, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2990, 'Massapê do Piauí', 2206050, 5119, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3007, 'Matias Olímpio', 2206100, 10896, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3056, 'Miguel Alves', 2206209, 33077, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3058, 'Miguel Leão', 2206308, 1359, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3065, 'Milton Brandão', 2206357, 6719, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3125, 'Monsenhor Gil', 2206407, 10514, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3126, 'Monsenhor Hipólito', 2206506, 7772, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3139, 'Monte Alegre do Piauí', 2206605, 10945, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3186, 'Morro Cabeça no Tempo', 2206654, 4453, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3190, 'Morro do Chapéu do Piauí', 2206670, 6546, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3227, 'Murici dos Portelas', 2206696, 10274, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3253, 'Nazaré do Piauí', 2206704, 6668, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3257, 'Nazária', 2206720, 11174, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3285, 'Nossa Senhora de Nazaré', 2206753, 5634, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3288, 'Nossa Senhora dos Remédios', 2206803, 8767, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3417, 'Novo Oriente do Piauí', 2206902, 6141, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3421, 'Novo Santo Antônio', 2206951, 2889, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3432, 'Oeiras', 2207009, 39275, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3442, 'Olho D''Água do Piauí', 2207108, 2708, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3508, 'Padre Marcos', 2207207, 6457, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3510, 'Paes Landim', 2207306, 4338, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3519, 'Pajeú do Piauí', 2207355, 3024, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3538, 'Palmeira do Piauí', 2207405, 5046, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3541, 'Palmeirais', 2207504, 13439, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3566, 'Paquetá', 2207553, 3842, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3621, 'Parnaguá', 2207603, 10276, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3622, 'Parnaíba', 2207702, 171342, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3636, 'Passagem Franca do Piauí', 2207751, 4223, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3650, 'Patos do Piauí', 2207777, 5394, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3659, 'Pau D''Arco do Piauí', 2207793, 3986, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3670, 'Paulistana', 2207801, 21698, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3682, 'Pavussu', 2207850, 3696, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3722, 'Pedro II', 2207900, 38978, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3723, 'Pedro Laurentino', 2207934, 2510, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3378, 'Nova Santa Rita', 2207959, 4141, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3774, 'Picos', 2208007, 87129, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3792, 'Pimenteiras', 2208106, 11471, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3822, 'Pio IX', 2208205, 17949, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3831, 'Piracuruca', 2208304, 29801, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3862, 'Piripiri', 2208403, 68076, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3946, 'Porto', 2208502, 12332, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (3950, 'Porto Alegre do Piauí', 2208551, 2373, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4008, 'Prata do Piauí', 2208601, 3094, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4070, 'Queimada Nova', 2208650, 8958, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (2064, 'Hidrolândia', 2305209, 18148, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (4117, 'Redenção do Gurguéia', 2208700, 8566, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4120, 'Regeneração', 2208809, 17385, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4155, 'Riacho Frio', 2208858, 4235, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4164, 'Ribeira do Piauí', 2208874, 4096, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4182, 'Ribeiro Gonçalves', 2208908, 6151, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4225, 'Rio Grande do Piauí', 2209005, 5824, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4382, 'Santa Cruz do Piauí', 2209104, 6028, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4386, 'Santa Cruz dos Milagres', 2209153, 3432, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4394, 'Santa Filomena', 2209203, 6210, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4418, 'Santa Luz', 2209302, 5410, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4518, 'Santana do Piauí', 2209351, 4114, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4473, 'Santa Rosa do Piauí', 2209377, 4643, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4547, 'Santo Antônio de Lisboa', 2209401, 5923, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4571, 'Santo Antônio dos Milagres', 2209450, 2173, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4579, 'Santo Inácio do Piauí', 2209500, 3632, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4603, 'São Braz do Piauí', 2209559, 4457, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4634, 'São Félix do Piauí', 2209609, 2874, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4644, 'São Francisco de Assis do Piauí', 2209658, 5722, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4657, 'São Francisco do Piauí', 2209708, 5317, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4672, 'São Gonçalo do Gurguéia', 2209757, 3033, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4674, 'São Gonçalo do Piauí', 2209807, 4922, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4690, 'São João da Canabrava', 2209856, 4287, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4691, 'São João da Fronteira', 2209872, 5601, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4697, 'São João da Serra', 2209906, 6232, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4699, 'São João da Varjota', 2209955, 4910, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4708, 'São João do Arraial', 2209971, 8535, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4723, 'São João do Piauí', 2210003, 22231, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4773, 'São José do Divino', 2210052, 5304, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4784, 'São José do Peixe', 2210102, 3282, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4785, 'São José do Piauí', 2210201, 6887, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4802, 'São Julião', 2210300, 6130, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4808, 'São Lourenço do Piauí', 2210359, 4497, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4814, 'São Luis do Piauí', 2210375, 2265, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4833, 'São Miguel da Baixa Grande', 2210383, 2295, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4841, 'São Miguel do Fidalgo', 2210391, 2801, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4848, 'São Miguel do Tapuio', 2210409, 17918, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4871, 'São Pedro do Piauí', 2210508, 14065, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4880, 'São Raimundo Nonato', 2210607, 41461, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4954, 'Sebastião Barros', 2210623, 3194, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (4956, 'Sebastião Leal', 2210631, 4606, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (5046, 'Sigefredo Pacheco', 2210656, 9704, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (5057, 'Simões', 2210706, 14677, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (5061, 'Simplício Mendes', 2210805, 14613, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (5079, 'Socorro do Piauí', 2210904, 4148, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (5105, 'Sussuapara', 2210938, 6264, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (5140, 'Tamboril do Piauí', 2210953, 3050, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (5148, 'Tanque do Piauí', 2210979, 2306, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (5211, 'Teresina', 2211001, 908012, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (5379, 'União', 2211100, 48067, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (5404, 'Uruçuí', 2211209, 27031, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (5424, 'Valença do Piauí', 2211308, 23121, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (5450, 'Várzea Branca', 2211357, 5189, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (5454, 'Várzea Grande', 2211407, 4524, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (5473, 'Vera Mendes', 2211506, 3283, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (5511, 'Vila Nova do Piauí', 2211605, 2969, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (5550, 'Wall Ferraz', 2211704, 4185, 0, 9, NULL);
INSERT INTO public.geo_municipios VALUES (8, 'Abaiara', 2300101, 10258, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (22, 'Acarape', 2300150, 14374, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (23, 'Acaraú', 2300200, 69848, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (27, 'Acopiara', 2300309, 45673, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (85, 'Aiuaba', 2300408, 14015, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (98, 'Alcântaras', 2300507, 11834, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (138, 'Altaneira', 2300606, 6977, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (167, 'Alto Santo', 2300705, 14327, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (205, 'Amontada', 2300754, 44814, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (258, 'Antonina do Norte', 2300804, 7529, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (289, 'Apuiarés', 2300903, 13167, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (292, 'Aquiraz', 2301000, 85865, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (299, 'Aracati', 2301109, 79636, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (304, 'Aracoiaba', 2301208, 26806, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (346, 'Ararendá', 2301257, 11576, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (349, 'Araripe', 2301307, 20166, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (356, 'Aratuba', 2301406, 11396, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (388, 'Arneiroz', 2301505, 7611, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (410, 'Assaré', 2301604, 22180, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (435, 'Aurora', 2301703, 24223, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (462, 'Baixio', 2301802, 5810, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (478, 'Banabuiú', 2301851, 17679, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (500, 'Barbalha', 2301901, 82602, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (542, 'Barreira', 2301950, 23591, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (550, 'Barro', 2302008, 19474, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (557, 'Barroquinha', 2302057, 15018, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (567, 'Baturité', 2302107, 37308, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (571, 'Beberibe', 2302206, 56272, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (572, 'Bela Cruz', 2302305, 34776, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (644, 'Boa Viagem', 2302404, 52100, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (779, 'Brejo Santo', 2302503, 54585, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (936, 'Camocim', 2302602, 65459, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1000, 'Campos Sales', 2302701, 26017, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1036, 'Canindé', 2302800, 77536, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1074, 'Capistrano', 2302909, 17828, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1117, 'Caridade', 2303006, 16058, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1121, 'Cariré', 2303105, 18073, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1123, 'Caririaçu', 2303204, 27579, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1124, 'Cariús', 2303303, 17225, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1145, 'Carnaubal', 2303402, 17869, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1164, 'Cascavel', 2303501, 77340, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1188, 'Catarina', 2303600, 8667, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1199, 'Catunda', 2303659, 10909, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1204, 'Caucaia', 2303709, 380944, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1214, 'Cedro', 2303808, 22455, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1262, 'Chaval', 2303907, 12816, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1268, 'Choró', 2303931, 12325, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1269, 'Chorozinho', 2303956, 20850, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1390, 'Coreaú', 2304004, 21396, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1449, 'Crateús', 2304103, 80435, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1450, 'Crato', 2304202, 139781, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1473, 'Croatá', 2304236, 18090, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1476, 'Cruz', 2304251, 32706, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1546, 'Deputado Irapuan Pinheiro', 2304269, 9174, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1686, 'Ereré', 2304277, 6371, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1734, 'Eusébio', 2304285, 83641, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1744, 'Farias Brito', 2304301, 18442, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1833, 'Forquilha', 2304350, 25460, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1835, 'Fortaleza', 2304400, 2582360, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1839, 'Fortim', 2304459, 18365, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1859, 'Frecheirinha', 2304509, 16663, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1906, 'General Sampaio', 2304608, 6934, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1957, 'Graça', 2304657, 14179, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1966, 'Granja', 2304707, 55975, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1967, 'Granjeiro', 2304806, 4951, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1973, 'Groaíras', 2304905, 11422, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (1986, 'Guaiúba', 2304954, 25227, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2009, 'Guaraciaba do Norte', 2305001, 44823, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2013, 'Guaramiranga', 2305100, 5833, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2068, 'Horizonte', 2305233, 82325, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2085, 'Ibaretama', 2305266, 12109, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2095, 'Ibiapina', 2305308, 24727, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2102, 'Ibicuitinga', 2305332, 12036, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2130, 'Icapuí', 2305357, 22747, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2137, 'Icó', 2305407, 64691, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2165, 'Iguatu', 2305506, 102907, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2197, 'Independência', 2305605, 24400, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2224, 'Ipaporanga', 2305654, 11988, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2226, 'Ipaumirim', 2305704, 12476, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2249, 'Ipu', 2305803, 43193, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2254, 'Ipueiras', 2305902, 38289, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2260, 'Iracema', 2306009, 14467, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2276, 'Irauçuba', 2306108, 24977, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2320, 'Itaiçaba', 2306207, 7821, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2326, 'Itaitinga', 2306256, 74250, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2361, 'Itapajé', 2306306, 49061, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2380, 'Itapipoca', 2306405, 137795, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2389, 'Itapiúna', 2306504, 18168, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2411, 'Itarema', 2306553, 46219, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2421, 'Itatira', 2306603, 21230, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2498, 'Jaguaretama', 2306702, 17584, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2501, 'Jaguaribara', 2306801, 10680, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2502, 'Jaguaribe', 2306900, 35161, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2505, 'Jaguaruana', 2307007, 33159, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2540, 'Jardim', 2307106, 28891, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2557, 'Jati', 2307205, 8127, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2582, 'Jijoca de Jericoacoara', 2307254, 28707, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2627, 'Juazeiro do Norte', 2307304, 307928, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2629, 'Jucás', 2307403, 24655, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2758, 'Lavras da Mangabeira', 2307502, 32201, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2782, 'Limoeiro do Norte', 2307601, 62945, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2851, 'Madalena', 2307635, 17207, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2920, 'Maracanaú', 2307650, 253442, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2926, 'Maranguape', 2307700, 108323, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2942, 'Marco', 2307809, 27283, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2981, 'Martinópole', 2307908, 11326, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (2989, 'Massapê', 2308005, 40037, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3033, 'Mauriti', 2308104, 47592, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3050, 'Meruoca', 2308203, 15952, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3061, 'Milagres', 2308302, 26779, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3064, 'Milhã', 2308351, 14787, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3086, 'Miraíma', 2308377, 14912, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3104, 'Missão Velha', 2308401, 39215, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3118, 'Mombaça', 2308500, 38264, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3128, 'Monsenhor Tabosa', 2308609, 17675, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3172, 'Morada Nova', 2308708, 65453, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3174, 'Moraújo', 2308807, 8557, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3182, 'Morrinhos', 2308906, 23880, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3205, 'Mucambo', 2309003, 13988, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3212, 'Mulungu', 2309102, 11131, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3357, 'Nova Olinda', 2309201, 16126, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3374, 'Nova Russas', 2309300, 32089, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3415, 'Novo Oriente', 2309409, 29148, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3430, 'Ocara', 2309458, 25322, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3468, 'Orós', 2309508, 19871, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3499, 'Pacajus', 2309607, 76051, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3501, 'Pacatuba', 2309706, 87219, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3504, 'Pacoti', 2309805, 11402, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3505, 'Pacujá', 2309904, 6351, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3524, 'Palhano', 2310001, 9745, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3528, 'Palmácia', 2310100, 10169, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3570, 'Paracuru', 2310209, 42317, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3578, 'Paraipaba', 2310258, 34266, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3586, 'Parambu', 2310308, 32916, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3588, 'Paramoti', 2310407, 10399, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3691, 'Pedra Branca', 2310506, 42198, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3734, 'Penaforte', 2310605, 9403, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3740, 'Pentecoste', 2310704, 40081, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3749, 'Pereiro', 2310803, 15848, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3801, 'Pindoretama', 2310852, 25214, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3825, 'Piquet Carneiro', 2310902, 17363, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3860, 'Pires Ferreira', 2310951, 11014, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3934, 'Poranga', 2311009, 12458, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3942, 'Porteiras', 2311108, 18002, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3985, 'Potengi', 2311207, 8786, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (3989, 'Potiretama', 2311231, 6126, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (4089, 'Quiterianópolis', 2311264, 20580, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (4093, 'Quixadá', 2311306, 89190, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (4094, 'Quixelô', 2311355, 17004, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (4095, 'Quixeramobim', 2311405, 87030, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (4096, 'Quixeré', 2311504, 21707, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (4115, 'Redenção', 2311603, 28405, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (4128, 'Reriutaba', 2311702, 19043, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (4293, 'Russas', 2311801, 75073, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (4300, 'Saboeiro', 2311900, 13854, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (4319, 'Salitre', 2311959, 17381, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (4504, 'Santana do Acaraú', 2312007, 32218, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (4506, 'Santana do Cariri', 2312106, 17393, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (4449, 'Santa Quitéria', 2312205, 41496, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (4583, 'São Benedito', 2312304, 50274, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (4670, 'São Gonçalo do Amarante', 2312403, 58848, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (4714, 'São João do Jaguaribe', 2312502, 5579, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (4813, 'São Luís do Curu', 2312601, 10818, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (4976, 'Senador Pompeu', 2312700, 25076, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (4978, 'Senador Sá', 2312809, 7581, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (5076, 'Sobral', 2312908, 217690, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (5085, 'Solonópole', 2313005, 18831, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (5119, 'Tabuleiro do Norte', 2313104, 32196, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (5139, 'Tamboril', 2313203, 25314, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (5180, 'Tarrafas', 2313252, 7525, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (5186, 'Tauá', 2313302, 65035, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (5196, 'Tejuçuoca', 2313351, 17665, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (5229, 'Tianguá', 2313401, 87757, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (5274, 'Trairi', 2313500, 62466, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (5340, 'Tururu', 2313559, 16720, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (5353, 'Ubajara', 2313609, 34531, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (5369, 'Umari', 2313708, 6934, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (5375, 'Umirim', 2313757, 17701, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (5400, 'Uruburetama', 2313807, 22460, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (5408, 'Uruoca', 2313906, 14369, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (5445, 'Varjota', 2313955, 18754, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (5449, 'Várzea Alegre', 2314003, 40980, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (5498, 'Viçosa do Ceará', 2314102, 63316, 0, 10, NULL);
INSERT INTO public.geo_municipios VALUES (24, 'Acari', 2400109, 10846, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (414, 'Assú', 2400208, 59278, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (38, 'Afonso Bezerra', 2400307, 11165, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (61, 'Água Nova', 2400406, 3030, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (110, 'Alexandria', 2400505, 14073, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (125, 'Almino Afonso', 2400604, 4799, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (152, 'Alto do Rodrigues', 2400703, 12890, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (243, 'Angicos', 2400802, 11997, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (266, 'Antônio Martins', 2400901, 6722, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (283, 'Apodi', 2401008, 37574, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (370, 'Areia Branca', 2401107, 24573, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (378, 'Arez', 2401206, 13703, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (975, 'Campo Grande', 2401305, 10094, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (457, 'Baía Formosa', 2401404, 9131, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (498, 'Baraúna', 2401453, 28552, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (504, 'Barcelona', 2401503, 4112, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (607, 'Bento Fernandes', 2401602, 4903, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (664, 'Bodó', 2401651, 2357, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (678, 'Bom Jesus', 2401701, 10335, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (768, 'Brejinho', 2401800, 12670, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (888, 'Caiçara do Norte', 2401859, 6483, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (889, 'Caiçara do Rio do Vento', 2401909, 3361, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (890, 'Caicó', 2402006, 63338, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (988, 'Campo Redondo', 2402105, 10515, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1032, 'Canguaretama', 2402204, 30773, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1105, 'Caraúbas', 2402303, 20202, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1143, 'Carnaúba dos Dantas', 2402402, 8324, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1144, 'Carnaubais', 2402501, 10042, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1211, 'Ceará-Mirim', 2402600, 83662, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1235, 'Cerro Corá', 2402709, 11345, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1403, 'Coronel Ezequiel', 2402808, 5226, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1406, 'Coronel João Pessoa', 2402907, 4279, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1490, 'Cruzeta', 2403004, 8253, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1516, 'Currais Novos', 2403103, 42915, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1631, 'Doutor Severiano', 2403202, 7271, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3623, 'Parnamirim', 2403251, 273952, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1664, 'Encanto', 2403301, 6323, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1683, 'Equador', 2403400, 5447, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1707, 'Espírito Santo', 2403509, 10964, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1737, 'Extremoz', 2403608, 70452, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1801, 'Florânia', 2403806, 10582, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1851, 'Francisco Dantas', 2403905, 2753, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1873, 'Frutuoso Gomes', 2404002, 4229, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1880, 'Galinhos', 2404101, 2159, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1931, 'Goianinha', 2404200, 28616, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1947, 'Governador Dix-Sept Rosado', 2404309, 12223, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1974, 'Grossos', 2404408, 10308, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (1990, 'Guamaré', 2404507, 16197, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2139, 'Ielmo Marinho', 2404606, 11877, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2223, 'Ipanguaçu', 2404705, 14580, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2253, 'Ipueira', 2404804, 2090, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2328, 'Itajá', 2404853, 7570, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2423, 'Itaú', 2404903, 5441, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2472, 'Jaçanã', 2405009, 8055, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2516, 'Jandaíra', 2405108, 6756, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2518, 'Janduís', 2405207, 4794, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2522, 'Januário Cicco', 2405306, 8848, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2527, 'Japi', 2405405, 5207, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2543, 'Jardim de Angicos', 2405504, 2483, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2544, 'Jardim de Piranhas', 2405603, 14474, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2546, 'Jardim do Seridó', 2405702, 11933, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2591, 'João Câmara', 2405801, 34925, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2593, 'João Dias', 2405900, 2054, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2614, 'José da Penha', 2406007, 5967, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2632, 'Jucurutu', 2406106, 18320, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2641, 'Jundiá', 2406155, 3877, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2689, 'Lagoa d''Anta', 2406205, 6776, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2692, 'Lagoa de Pedras', 2406304, 7615, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2694, 'Lagoa de Velhos', 2406403, 2629, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2710, 'Lagoa Nova', 2406502, 16274, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2712, 'Lagoa Salgada', 2406601, 8692, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2733, 'Lajes', 2406700, 10082, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2734, 'Lajes Pintadas', 2406809, 4960, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2808, 'Lucrécia', 2406908, 3573, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2813, 'Luís Gomes', 2407005, 9257, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2830, 'Macaíba', 2407104, 87634, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2838, 'Macau', 2407203, 28318, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2870, 'Major Sales', 2407252, 4104, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2940, 'Marcelino Vieira', 2407302, 8075, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (2983, 'Martins', 2407401, 8420, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3034, 'Maxaranguape', 2407500, 10535, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3055, 'Messias Targino', 2407609, 4417, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3132, 'Montanhas', 2407708, 11794, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3134, 'Monte Alegre', 2407807, 24055, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3152, 'Monte das Gameleiras', 2407906, 2347, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3199, 'Mossoró', 2408003, 279100, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3241, 'Natal', 2408102, 783196, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3273, 'Nísia Floresta', 2408201, 34674, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3315, 'Nova Cruz', 2408300, 35514, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3440, 'Olho d''Água do Borges', 2408409, 3725, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3483, 'Ouro Branco', 2408508, 5095, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3589, 'Paraná', 2408607, 4050, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3608, 'Paraú', 2408706, 3642, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3610, 'Parazinho', 2408805, 4949, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3614, 'Parelhas', 2408904, 22300, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4211, 'Rio do Fogo', 2408953, 10711, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3627, 'Passa e Fica', 2409100, 11407, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3633, 'Passagem', 2409209, 3244, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3654, 'Patu', 2409308, 11186, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4431, 'Santa Maria', 2409332, 5006, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3660, 'Pau dos Ferros', 2409407, 32259, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3697, 'Pedra Grande', 2409506, 3743, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3700, 'Pedra Preta', 2409605, 2491, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3717, 'Pedro Avelino', 2409704, 6281, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3728, 'Pedro Velho', 2409803, 14196, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3737, 'Pendências', 2409902, 12464, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3788, 'Pilões', 2410009, 2976, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3890, 'Poço Branco', 2410108, 12514, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3939, 'Portalegre', 2410207, 7875, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (3959, 'Porto do Mangue', 2410256, 5345, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4998, 'Serra Caiada', 2410306, 11257, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4054, 'Pureza', 2410405, 10283, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4097, 'Rafael Fernandes', 2410504, 5714, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4098, 'Rafael Godeiro', 2410603, 3002, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4148, 'Riacho da Cruz', 2410702, 2708, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4151, 'Riacho de Santana', 2410801, 4247, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4156, 'Riachuelo', 2410900, 7663, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4261, 'Rodolfo Fernandes', 2411007, 4342, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5231, 'Tibau', 2411056, 5816, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4294, 'Ruy Barbosa', 2411106, 3241, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4367, 'Santa Cruz', 2411205, 39198, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4515, 'Santana do Matos', 2411403, 12700, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4521, 'Santana do Seridó', 2411429, 2804, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4538, 'Santo Antônio', 2411502, 22807, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4590, 'São Bento do Norte', 2411601, 3457, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4594, 'São Bento do Trairí', 2411700, 3888, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4637, 'São Fernando', 2411809, 3612, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4655, 'São Francisco do Oeste', 2411908, 4333, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4671, 'São Gonçalo do Amarante', 2412005, 125691, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4726, 'São João do Sabugi', 2412104, 6142, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4758, 'São José de Mipibu', 2412203, 50386, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4769, 'São José do Campestre', 2412302, 11259, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4791, 'São José do Seridó', 2412401, 4748, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4831, 'São Miguel', 2412500, 24509, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4842, 'São Miguel do Gostoso', 2412559, 10679, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4857, 'São Paulo do Potengi', 2412609, 17419, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4858, 'São Pedro', 2412708, 5877, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4877, 'São Rafael', 2412807, 7879, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4913, 'São Tomé', 2412906, 10136, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4921, 'São Vicente', 2413003, 6546, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4968, 'Senador Elói de Souza', 2413102, 6046, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (4970, 'Senador Georgino Avelino', 2413201, 4210, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5001, 'Serra de São Bento', 2413300, 5869, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5002, 'Serra do Mel', 2413359, 13935, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5010, 'Serra Negra do Norte', 2413409, 7799, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5024, 'Serrinha', 2413508, 6608, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5025, 'Serrinha dos Pintos', 2413557, 4818, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5042, 'Severiano Melo', 2413607, 5610, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5070, 'Sítio Novo', 2413706, 4736, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5117, 'Taboleiro Grande', 2413805, 2411, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5132, 'Taipu', 2413904, 11701, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5143, 'Tangará', 2414001, 13565, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5200, 'Tenente Ananias', 2414100, 10632, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5201, 'Tenente Laurentino Cruz', 2414159, 6183, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5232, 'Tibau do Sul', 2414209, 18302, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5238, 'Timbaúba dos Batistas', 2414308, 2428, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5268, 'Touros', 2414407, 34412, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5305, 'Triunfo Potiguar', 2414456, 3480, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5370, 'Umarizal', 2414506, 10639, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5389, 'Upanema', 2414605, 14080, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5447, 'Várzea', 2414704, 5391, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5464, 'Venha-Ver', 2414753, 2976, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5471, 'Vera Cruz', 2414803, 11061, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5497, 'Viçosa', 2414902, 1909, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (5507, 'Vila Flor', 2415008, 3318, 0, 11, NULL);
INSERT INTO public.geo_municipios VALUES (52, 'Água Branca', 2500106, 9582, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (81, 'Aguiar', 2500205, 4993, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (89, 'Alagoa Grande', 2500304, 26544, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (90, 'Alagoa Nova', 2500403, 21916, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (91, 'Alagoinha', 2500502, 14159, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (99, 'Alcantil', 2500536, 5833, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (117, 'Algodão de Jandaíra', 2500577, 3179, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (118, 'Alhandra', 2500601, 23318, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4725, 'São João do Rio do Peixe', 2500700, 18531, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (208, 'Amparo', 2500734, 2340, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (270, 'Aparecida', 2500775, 8286, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (294, 'Araçagi', 2500809, 16972, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (342, 'Arara', 2500908, 12469, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (353, 'Araruna', 2501005, 17282, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (369, 'Areia', 2501104, 22983, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (372, 'Areia de Baraúnas', 2501153, 2017, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (373, 'Areial', 2501203, 7473, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (390, 'Aroeiras', 2501302, 19136, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (415, 'Assunção', 2501351, 4423, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (456, 'Baía da Traição', 2501401, 9830, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (480, 'Bananeiras', 2501500, 24271, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (497, 'Baraúna', 2501534, 5050, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (514, 'Barra de Santana', 2501575, 8241, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (513, 'Barra de Santa Rosa', 2501609, 12959, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (518, 'Barra de São Miguel', 2501708, 6144, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (569, 'Bayeux', 2501807, 83351, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (583, 'Belém', 2501906, 16682, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (586, 'Belém do Brejo do Cruz', 2502003, 6223, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (612, 'Bernardino Batista', 2502052, 3704, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (642, 'Boa Ventura', 2502102, 5217, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (645, 'Boa Vista', 2502151, 6608, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (679, 'Bom Jesus', 2502201, 2323, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (706, 'Bom Sucesso', 2502300, 4701, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (721, 'Bonito de Santa Fé', 2502409, 10407, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (723, 'Boqueirão', 2502508, 18276, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2144, 'Igaracy', 2502607, 5696, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (731, 'Borborema', 2502706, 4142, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (774, 'Brejo do Cruz', 2502805, 14137, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (776, 'Brejo dos Santos', 2502904, 5793, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (820, 'Caaporã', 2503001, 22014, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (823, 'Cabaceiras', 2503100, 5557, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (828, 'Cabedelo', 2503209, 71364, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (851, 'Cachoeira dos Índios', 2503308, 9319, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (861, 'Cacimba de Areia', 2503407, 3334, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (862, 'Cacimba de Dentro', 2503506, 16293, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (863, 'Cacimbas', 2503555, 7546, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (887, 'Caiçara', 2503605, 6657, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (898, 'Cajazeiras', 2503704, 66976, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (900, 'Cajazeirinhas', 2503753, 2744, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (909, 'Caldas Brandão', 2503803, 5955, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (920, 'Camalaú', 2503902, 6354, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (949, 'Campina Grande', 2504009, 446720, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1068, 'Capim', 2504033, 7539, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1104, 'Caraúbas', 2504074, 4074, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1153, 'Carrapateira', 2504108, 2363, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1170, 'Casserengue', 2504157, 7048, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1193, 'Catingueira', 2504207, 4540, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1195, 'Catolé do Rocha', 2504306, 32449, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1202, 'Caturité', 2504355, 5592, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1328, 'Conceição', 2504405, 18739, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1353, 'Condado', 2504504, 6632, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1356, 'Conde', 2504603, 30446, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1362, 'Congo', 2504702, 5145, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1391, 'Coremas', 2504801, 14970, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1447, 'Coxixola', 2504850, 1893, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1479, 'Cruz do Espírito Santo', 2504900, 17918, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1494, 'Cubati', 2505006, 7864, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1496, 'Cuité', 2505105, 20210, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1498, 'Cuitegi', 2505204, 6887, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1497, 'Cuité de Mamanguape', 2505238, 6450, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1517, 'Curral de Cima', 2505279, 5423, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1520, 'Curral Velho', 2505303, 2304, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1531, 'Damião', 2505352, 5151, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1551, 'Desterro', 2505402, 8327, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5533, 'Vista Serrana', 2505501, 3784, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1556, 'Diamante', 2505600, 6403, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1614, 'Dona Inês', 2505709, 10636, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1637, 'Duas Estradas', 2505808, 3344, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1658, 'Emas', 2505907, 3020, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1698, 'Esperança', 2506004, 32671, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1739, 'Fagundes', 2506103, 11300, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1864, 'Frei Martinho', 2506202, 2908, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (1877, 'Gado Bravo', 2506251, 8401, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2003, 'Guarabira', 2506301, 60265, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2050, 'Gurinhém', 2506400, 14148, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2051, 'Gurjão', 2506509, 3361, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2096, 'Ibiara', 2506608, 5693, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2178, 'Imaculada', 2506707, 10447, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2205, 'Ingá', 2506806, 18268, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2286, 'Itabaiana', 2506905, 23498, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2394, 'Itaporanga', 2507002, 24842, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2397, 'Itapororoca', 2507101, 19270, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2422, 'Itatuba', 2507200, 10863, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2474, 'Jacaraú', 2507309, 15013, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2575, 'Jericó', 2507408, 7734, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2598, 'João Pessoa', 2507507, 906093, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2622, 'Juarez Távora', 2507606, 8117, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2625, 'Juazeirinho', 2507705, 17551, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2640, 'Junco do Seridó', 2507804, 7035, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2655, 'Juripiranga', 2507903, 10250, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2656, 'Juru', 2508000, 9352, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2683, 'Lagoa', 2508109, 4476, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2690, 'Lagoa de Dentro', 2508208, 8155, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2715, 'Lagoa Seca', 2508307, 29356, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2751, 'Lastro', 2508406, 3339, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2790, 'Livramento', 2508505, 7038, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2795, 'Logradouro', 2508554, 5166, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2805, 'Lucena', 2508604, 13153, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2855, 'Mãe d''Água', 2508703, 3575, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2878, 'Malta', 2508802, 6315, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2879, 'Mamanguape', 2508901, 47200, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2885, 'Manaíra', 2509008, 10698, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2937, 'Marcação', 2509057, 9634, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2950, 'Mari', 2509107, 22212, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2974, 'Marizópolis', 2509156, 7041, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2991, 'Massaranduba', 2509206, 14842, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2999, 'Mataraca', 2509305, 8711, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3010, 'Matinhas', 2509339, 4781, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3014, 'Mato Grosso', 2509370, 2577, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3026, 'Maturéia', 2509396, 6754, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3110, 'Mogeiro', 2509404, 14492, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3129, 'Montadas', 2509503, 6201, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3155, 'Monte Horebe', 2509602, 4422, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3162, 'Monteiro', 2509701, 34023, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3213, 'Mulungu', 2509800, 8875, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3247, 'Natuba', 2509909, 8860, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3256, 'Nazarezinho', 2510006, 7396, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3325, 'Nova Floresta', 2510105, 9799, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3356, 'Nova Olinda', 2510204, 5884, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3362, 'Nova Palmeira', 2510303, 4356, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3437, 'Olho d''Água', 2510402, 6010, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3450, 'Olivedos', 2510501, 3676, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3488, 'Ouro Velho', 2510600, 3003, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3605, 'Parari', 2510659, 1739, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3634, 'Passagem', 2510709, 2597, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3648, 'Patos', 2510808, 108416, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3668, 'Paulista', 2510907, 12184, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3692, 'Pedra Branca', 2511004, 3856, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3698, 'Pedra Lavrada', 2511103, 6963, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3706, 'Pedras de Fogo', 2511202, 31549, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3769, 'Piancó', 2511301, 17166, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3775, 'Picuí', 2511400, 18888, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3784, 'Pilar', 2511509, 12972, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3787, 'Pilões', 2511608, 6970, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3789, 'Pilõezinhos', 2511707, 5562, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3864, 'Pirpirituba', 2511806, 9358, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3869, 'Pitimbu', 2511905, 17168, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3889, 'Pocinhos', 2512002, 18083, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3891, 'Poço Dantas', 2512036, 3935, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3894, 'Poço de José de Moura', 2512077, 4132, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3904, 'Pombal', 2512101, 33933, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4007, 'Prata', 2512200, 4038, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4045, 'Princesa Isabel', 2512309, 21688, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4056, 'Puxinanã', 2512408, 15041, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4071, 'Queimadas', 2512507, 51156, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4090, 'Quixaba', 2512606, 1807, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4126, 'Remígio', 2512705, 18424, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (3726, 'Pedro Régis', 2512721, 5937, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4139, 'Riachão', 2512747, 2927, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4142, 'Riachão do Bacamarte', 2512754, 4942, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4145, 'Riachão do Poço', 2512762, 5030, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4152, 'Riacho de Santo Antônio', 2512788, 2082, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4153, 'Riacho dos Cavalos', 2512804, 8813, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4245, 'Rio Tinto', 2512903, 25600, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4311, 'Salgadinho', 2513000, 3434, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4313, 'Salgado de São Félix', 2513109, 11723, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4361, 'Santa Cecília', 2513158, 8191, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4366, 'Santa Cruz', 2513208, 5985, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4401, 'Santa Helena', 2513307, 6025, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4405, 'Santa Inês', 2513356, 3240, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4419, 'Santa Luzia', 2513406, 15447, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4501, 'Santana de Mangueira', 2513505, 5075, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4522, 'Santana dos Garrotes', 2513604, 6580, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (2606, 'Joca Claudino', 2513653, 2608, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4452, 'Santa Rita', 2513703, 162488, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4479, 'Santa Teresinha', 2513802, 4485, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4536, 'Santo André', 2513851, 2714, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4587, 'São Bento', 2513901, 33982, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4586, 'São Bentinho', 2513927, 4506, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4622, 'São Domingos do Cariri', 2513943, 2700, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4617, 'São Domingos', 2513968, 2612, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4642, 'São Francisco', 2513984, 3163, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4710, 'São João do Cariri', 2514008, 4348, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4729, 'São João do Tigre', 2514107, 4355, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4747, 'São José da Lagoa Tapada', 2514206, 7234, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4756, 'São José de Caiana', 2514305, 4904, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4757, 'São José de Espinharas', 2514404, 4015, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4801, 'São José dos Ramos', 2514453, 6167, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4759, 'São José de Piranhas', 2514503, 19571, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4760, 'São José de Princesa', 2514552, 3267, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4766, 'São José do Bonfim', 2514602, 3341, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4767, 'São José do Brejo do Cruz', 2514651, 1753, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4790, 'São José do Sabugi', 2514701, 4295, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4798, 'São José dos Cordeiros', 2514800, 3450, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4821, 'São Mamede', 2514909, 7619, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4837, 'São Miguel de Taipu', 2515005, 7326, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4894, 'São Sebastião de Lagoa de Roça', 2515104, 11407, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4906, 'São Sebastião do Umbuzeiro', 2515203, 3388, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4927, 'Sapé', 2515302, 53598, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4923, 'São Vicente do Seridó', 2515401, 10683, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4997, 'Serra Branca', 2515500, 14185, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (4999, 'Serra da Raiz', 2515609, 3150, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5008, 'Serra Grande', 2515708, 3068, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5013, 'Serra Redonda', 2515807, 6967, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5022, 'Serraria', 2515906, 4673, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5035, 'Sertãozinho', 2515930, 5378, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5075, 'Sobrado', 2515971, 8709, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5080, 'Solânea', 2516003, 27748, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5081, 'Soledade', 2516102, 14435, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5091, 'Sossêgo', 2516151, 3490, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5093, 'Sousa', 2516201, 70247, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5102, 'Sumé', 2516300, 17936, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5123, 'Tacima', 2516409, 7662, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5157, 'Taperoá', 2516508, 14342, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5189, 'Tavares', 2516607, 14482, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5191, 'Teixeira', 2516706, 15173, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5203, 'Tenório', 2516755, 3095, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5304, 'Triunfo', 2516805, 10369, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5367, 'Uiraúna', 2516904, 15475, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5374, 'Umbuzeiro', 2517001, 9248, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5448, 'Várzea', 2517100, 2790, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5503, 'Vieirópolis', 2517209, 4961, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (5568, 'Zabelê', 2517407, 2335, 0, 12, NULL);
INSERT INTO public.geo_municipios VALUES (16, 'Abreu e Lima', 2600054, 104527, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (37, 'Afogados da Ingazeira', 2600104, 42915, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (41, 'Afrânio', 2600203, 19464, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (43, 'Agrestina', 2600302, 24740, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (62, 'Água Preta', 2600401, 26760, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (66, 'Águas Belas', 2600500, 43922, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (92, 'Alagoinha', 2600609, 14473, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (119, 'Aliança', 2600708, 37328, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (140, 'Altinho', 2600807, 21087, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (191, 'Amaraji', 2600906, 18209, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (238, 'Angelim', 2601003, 10600, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (305, 'Araçoiaba', 2601052, 20052, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (350, 'Araripina', 2601102, 90873, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (365, 'Arcoverde', 2601201, 82933, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (512, 'Barra de Guabiraba', 2601300, 12587, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (547, 'Barreiros', 2601409, 42108, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (585, 'Belém de Maria', 2601508, 10769, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (588, 'Belém do São Francisco', 2601607, 18588, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (595, 'Belo Jardim', 2601706, 84389, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (620, 'Betânia', 2601805, 11944, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (623, 'Bezerros', 2601904, 65190, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (665, 'Bodocó', 2602001, 36161, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (669, 'Bom Conselho', 2602100, 46212, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (671, 'Bom Jardim', 2602209, 39300, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (717, 'Bonito', 2602308, 39258, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (765, 'Brejão', 2602407, 9433, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (767, 'Brejinho', 2602506, 8055, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (772, 'Brejo da Madre de Deus', 2602605, 51492, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (795, 'Buenos Aires', 2602704, 13958, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (798, 'Buíque', 2602803, 53545, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (830, 'Cabo de Santo Agostinho', 2602902, 219044, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (835, 'Cabrobó', 2603009, 31776, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (859, 'Cachoeirinha', 2603108, 20729, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (874, 'Caetés', 2603207, 30692, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (906, 'Calçado', 2603306, 11461, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (916, 'Calumbi', 2603405, 5342, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (925, 'Camaragibe', 2603454, 156425, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (937, 'Camocim de São Félix', 2603504, 18044, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1002, 'Camutanga', 2603603, 7952, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1035, 'Canhotinho', 2603702, 25114, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1087, 'Capoeiras', 2603801, 18821, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1142, 'Carnaíba', 2603900, 19551, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1146, 'Carnaubeira da Penha', 2603926, 12739, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1151, 'Carpina', 2604007, 83727, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1155, 'Caruaru', 2604106, 408281, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1169, 'Casinhas', 2604155, 13447, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1191, 'Catende', 2604205, 32909, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1215, 'Cedro', 2604304, 10842, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1243, 'Chã de Alegria', 2604403, 13528, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1244, 'Chã Grande', 2604502, 21289, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1354, 'Condado', 2604601, 25446, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1424, 'Correntes', 2604700, 17679, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1426, 'Cortês', 2604809, 10347, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1501, 'Cumaru', 2604908, 16179, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1508, 'Cupira', 2605004, 24382, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1528, 'Custódia', 2605103, 39797, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1621, 'Dormentes', 2605152, 17874, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1694, 'Escada', 2605202, 62102, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1738, 'Exu', 2605301, 33533, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1764, 'Feira Nova', 2605400, 22271, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1777, 'Fernando de Noronha', 2605459, 3364, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1785, 'Ferreiros', 2605509, 16103, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1803, 'Flores', 2605608, 20723, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1807, 'Floresta', 2605707, 31771, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1865, 'Frei Miguelinho', 2605806, 14043, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1882, 'Gameleira', 2605905, 17223, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1886, 'Garanhuns', 2606002, 152484, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1918, 'Glória do Goitá', 2606101, 30465, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1924, 'Goiana', 2606200, 85806, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1965, 'Granito', 2606309, 7227, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (1970, 'Gravatá', 2606408, 92929, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2082, 'Iati', 2606507, 17538, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2103, 'Ibimirim', 2606606, 28207, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2113, 'Ibirajuba', 2606705, 7325, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2151, 'Igarassu', 2606804, 123666, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2161, 'Iguaracy', 2606903, 11329, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2191, 'Inajá', 2607000, 28008, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2207, 'Ingazeira', 2607109, 4989, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2244, 'Ipojuca', 2607208, 107370, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2252, 'Ipubi', 2607307, 30828, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2304, 'Itacuruba', 2607406, 4491, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2319, 'Itaíba', 2607505, 34380, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2170, 'Ilha de Itamaracá', 2607604, 25778, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2346, 'Itambé', 2607653, 36677, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2373, 'Itapetim', 2607703, 14240, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2387, 'Itapissuma', 2607752, 29859, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2407, 'Itaquitinga', 2607802, 17171, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2464, 'Jaboatão dos Guararapes', 2607901, 685222, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2534, 'Jaqueira', 2607950, 10400, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2555, 'Jataúba', 2608008, 16332, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2559, 'Jatobá', 2608057, 14490, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2590, 'João Alfredo', 2608107, 28786, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2603, 'Joaquim Nabuco', 2608206, 13334, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2630, 'Jucati', 2608255, 12067, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2647, 'Jupi', 2608305, 16095, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2653, 'Jurema', 2608404, 13980, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2696, 'Lagoa do Carro', 2608453, 18892, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2691, 'Lagoa de Itaenga', 2608503, 19815, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2698, 'Lagoa do Ouro', 2608602, 12369, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2702, 'Lagoa dos Gatos', 2608701, 14283, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2708, 'Lagoa Grande', 2608750, 25020, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2731, 'Lajedo', 2608800, 42120, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2779, 'Limoeiro', 2608909, 59194, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2835, 'Macaparana', 2609006, 24658, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2847, 'Machados', 2609105, 11310, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2887, 'Manari', 2609154, 25990, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (2924, 'Maraial', 2609204, 9220, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3089, 'Mirandiba', 2609303, 14610, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3177, 'Moreno', 2609402, 57661, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3252, 'Nazaré da Mata', 2609501, 32205, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3447, 'Olinda', 2609600, 364087, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3466, 'Orobó', 2609709, 22389, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3467, 'Orocó', 2609808, 14157, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3477, 'Ouricuri', 2609907, 68637, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3529, 'Palmares', 2610004, 56346, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3547, 'Palmeirina', 2610103, 7059, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3560, 'Panelas', 2610202, 23234, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3599, 'Paranatama', 2610301, 12838, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3624, 'Parnamirim', 2610400, 18897, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3637, 'Passira', 2610509, 29767, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3661, 'Paudalho', 2610608, 60187, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3669, 'Paulista', 2610707, 367155, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3687, 'Pedra', 2610806, 23732, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3761, 'Pesqueira', 2610905, 65549, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3762, 'Petrolândia', 2611002, 36209, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3764, 'Petrolina', 2611101, 422461, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3887, 'Poção', 2611200, 10781, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3905, 'Pombos', 2611309, 29261, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4039, 'Primavera', 2611408, 14408, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4085, 'Quipapá', 2611507, 17507, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4091, 'Quixaba', 2611533, 6751, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4111, 'Recife', 2611606, 1588983, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4149, 'Riacho das Almas', 2611705, 21561, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4166, 'Ribeirão', 2611804, 33464, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4221, 'Rio Formoso', 2611903, 20322, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4304, 'Sairé', 2612000, 11208, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4310, 'Salgadinho', 2612109, 5346, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4315, 'Salgueiro', 2612208, 66233, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4321, 'Saloá', 2612307, 14081, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4344, 'Sanharó', 2612406, 18699, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4368, 'Santa Cruz', 2612455, 14362, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4370, 'Santa Cruz da Baixa Verde', 2612471, 11936, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4380, 'Santa Cruz do Capibaribe', 2612505, 105386, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4395, 'Santa Filomena', 2612554, 12322, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4432, 'Santa Maria da Boa Vista', 2612604, 42874, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4438, 'Santa Maria do Cambucá', 2612703, 14634, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4484, 'Santa Terezinha', 2612802, 10464, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4585, 'São Benedito do Sul', 2612901, 13435, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4595, 'São Bento do Una', 2613008, 51075, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4606, 'São Caitano', 2613107, 39358, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4683, 'São João', 2613206, 25009, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4737, 'São Joaquim do Monte', 2613305, 20436, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4746, 'São José da Coroa Grande', 2613404, 19549, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4765, 'São José do Belmonte', 2613503, 37017, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4774, 'São José do Egito', 2613602, 32523, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4805, 'São Lourenço da Mata', 2613701, 118719, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (4926, 'São Vicente Férrer', 2613800, 17179, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5014, 'Serra Talhada', 2613909, 99436, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5026, 'Serrita', 2614006, 18769, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5030, 'Sertânia', 2614105, 34273, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5065, 'Sirinhaém', 2614204, 39113, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (3175, 'Moreilândia', 2614303, 10829, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5084, 'Solidão', 2614402, 5371, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5104, 'Surubim', 2614501, 68104, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5113, 'Tabira', 2614600, 29261, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5120, 'Tacaimbó', 2614709, 14380, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5121, 'Tacaratu', 2614808, 24986, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5135, 'Tamandaré', 2614857, 24796, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5173, 'Taquaritinga do Norte', 2615003, 25523, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5214, 'Terezinha', 2615102, 6850, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5219, 'Terra Nova', 2615201, 9241, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5237, 'Timbaúba', 2615300, 47069, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5262, 'Toritama', 2615409, 44183, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5271, 'Tracunhaém', 2615508, 14481, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5300, 'Trindade', 2615607, 32414, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5303, 'Triunfo', 2615706, 15141, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5324, 'Tupanatinga', 2615805, 30149, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5329, 'Tuparetama', 2615904, 8269, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5466, 'Venturosa', 2616001, 17605, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5475, 'Verdejante', 2616100, 9492, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5482, 'Vertente do Lério', 2616183, 7770, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5483, 'Vertentes', 2616209, 23286, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5491, 'Vicência', 2616308, 26522, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5539, 'Vitória de Santo Antão', 2616407, 142419, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (5565, 'Xexéu', 2616506, 11615, 0, 13, NULL);
INSERT INTO public.geo_municipios VALUES (50, 'Água Branca', 2700102, 19549, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (212, 'Anadia', 2700201, 14157, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (332, 'Arapiraca', 2700300, 243998, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (420, 'Atalaia', 2700409, 38461, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (515, 'Barra de Santo Antônio', 2700508, 16764, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (517, 'Barra de São Miguel', 2700607, 8124, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (563, 'Batalha', 2700706, 17103, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (584, 'Belém', 2700805, 4819, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (596, 'Belo Monte', 2700904, 5893, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (656, 'Boca da Mata', 2701001, 21465, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (749, 'Branquinha', 2701100, 9776, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (864, 'Cacimbinhas', 2701209, 10706, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (902, 'Cajueiro', 2701308, 16559, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (941, 'Campestre', 2701357, 6809, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (959, 'Campo Alegre', 2701407, 32499, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (974, 'Campo Grande', 2701506, 8282, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (1008, 'Canapi', 2701605, 15724, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (1061, 'Capela', 2701704, 15044, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (1148, 'Carneiros', 2701803, 9209, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (1245, 'Chã Preta', 2701902, 5996, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (1302, 'Coité do Nóia', 2702009, 11037, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (1318, 'Colônia Leopoldina', 2702108, 15902, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (1379, 'Coqueiro Seco', 2702207, 5702, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (1434, 'Coruripe', 2702306, 51783, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (1448, 'Craíbas', 2702355, 26154, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (1541, 'Delmiro Gouveia', 2702405, 52858, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (1591, 'Dois Riachos', 2702504, 9895, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (1722, 'Estrela de Alagoas', 2702553, 15683, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (1763, 'Feira Grande', 2702603, 23210, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (1772, 'Feliz Deserto', 2702702, 4033, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (1796, 'Flexeiras', 2702801, 9737, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (1912, 'Girau do Ponciano', 2702900, 37338, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2087, 'Ibateguara', 2703007, 13978, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2141, 'Igaci', 2703106, 24442, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2155, 'Igreja Nova', 2703205, 22109, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2211, 'Inhapi', 2703304, 15388, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2475, 'Jacaré dos Homens', 2703403, 5179, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2486, 'Jacuípe', 2703502, 5414, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2524, 'Japaratinga', 2703601, 9462, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2539, 'Jaramataia', 2703700, 5067, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2569, 'Jequiá da Praia', 2703759, 9600, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2602, 'Joaquim Gomes', 2703809, 17325, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2642, 'Jundiá', 2703908, 4175, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2645, 'Junqueiro', 2704005, 24382, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2686, 'Lagoa da Canoa', 2704104, 18838, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2780, 'Limoeiro de Anadia', 2704203, 25179, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2842, 'Maceió', 2704302, 995134, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2869, 'Major Isidoro', 2704401, 17825, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2922, 'Maragogi', 2704500, 33283, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2934, 'Maravilha', 2704609, 9706, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2946, 'Marechal Deodoro', 2704708, 62528, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2959, 'Maribondo', 2704807, 13971, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2911, 'Mar Vermelho', 2704906, 3207, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (2995, 'Mata Grande', 2705002, 22119, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3024, 'Matriz de Camaragibe', 2705101, 24331, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3054, 'Messias', 2705200, 15706, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3069, 'Minador do Negrão', 2705309, 4934, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3164, 'Monteirópolis', 2705408, 7345, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3226, 'Murici', 2705507, 25923, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3412, 'Novo Lino', 2705606, 10280, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3439, 'Olho d''Água das Flores', 2705705, 21137, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3441, 'Olho d''Água do Casado', 2705804, 8522, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3443, 'Olho d''Água Grande', 2705903, 4379, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3455, 'Olivença', 2706000, 11047, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3484, 'Ouro Branco', 2706109, 11709, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3520, 'Palestina', 2706208, 4407, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3540, 'Palmeira dos Índios', 2706307, 73631, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3563, 'Pão de Açúcar', 2706406, 24291, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3615, 'Pariconha', 2706422, 10809, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3618, 'Paripueira', 2706448, 14208, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3638, 'Passo de Camaragibe', 2706505, 14068, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3677, 'Paulo Jacinto', 2706604, 6689, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3738, 'Penedo', 2706703, 60183, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3767, 'Piaçabuçu', 2706802, 16189, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3783, 'Pilar', 2706901, 36534, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3797, 'Pindoba', 2707008, 2785, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3844, 'Piranhas', 2707107, 23053, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3893, 'Poço das Trincheiras', 2707206, 12962, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3955, 'Porto Calvo', 2707305, 24505, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3958, 'Porto de Pedras', 2707404, 9520, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (3973, 'Porto Real do Colégio', 2707503, 20277, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (4068, 'Quebrangulo', 2707602, 11303, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (4226, 'Rio Largo', 2707701, 97742, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (4286, 'Roteiro', 2707800, 6606, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (4424, 'Santa Luzia do Norte', 2707909, 7067, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (4509, 'Santana do Ipanema', 2708006, 47426, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (4516, 'Santana do Mundaú', 2708105, 11574, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (4601, 'São Brás', 2708204, 6557, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (4748, 'São José da Laje', 2708303, 21175, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (4751, 'São José da Tapera', 2708402, 31574, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (4815, 'São Luís do Quitunde', 2708501, 31783, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (4850, 'São Miguel dos Campos', 2708600, 53376, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (4851, 'São Miguel dos Milagres', 2708709, 8705, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (4887, 'São Sebastião', 2708808, 32709, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (4944, 'Satuba', 2708907, 25145, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (4977, 'Senador Rui Palmeira', 2708956, 12544, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (5147, 'Tanque d''Arca', 2709004, 5905, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (5170, 'Taquarana', 2709103, 19431, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (5209, 'Teotônio Vilela', 2709152, 39137, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (5272, 'Traipu', 2709202, 24099, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (5385, 'União dos Palmares', 2709301, 60855, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (5496, 'Viçosa', 2709400, 24411, 0, 14, NULL);
INSERT INTO public.geo_municipios VALUES (209, 'Amparo do São Francisco', 2800100, 2199, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (290, 'Aquidabã', 2800209, 20570, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (296, 'Aracaju', 2800308, 623328, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (358, 'Arauá', 2800407, 10445, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (371, 'Areia Branca', 2800506, 18687, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (534, 'Barra dos Coqueiros', 2800605, 45916, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (726, 'Boquim', 2800670, 24978, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (777, 'Brejo Grande', 2800704, 8034, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (968, 'Campo do Brito', 2801009, 18788, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (1034, 'Canhoba', 2801108, 3845, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (1037, 'Canindé de São Francisco', 2801207, 33782, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (1060, 'Capela', 2801306, 32847, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (1120, 'Carira', 2801405, 20314, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (1140, 'Carmópolis', 2801504, 14226, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (1216, 'Cedro de São João', 2801603, 5467, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (1468, 'Cristinápolis', 2801702, 17646, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (1503, 'Cumbe', 2801900, 3875, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (1571, 'Divina Pastora', 2802007, 4439, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (1714, 'Estância', 2802106, 67136, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (1765, 'Feira Nova', 2802205, 6389, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (1866, 'Frei Paulo', 2802304, 14957, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (1887, 'Gararu', 2802403, 11288, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (1904, 'General Maynard', 2802502, 3124, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (1959, 'Graccho Cardoso', 2802601, 5921, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (2169, 'Ilha das Flores', 2802700, 8502, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (2203, 'Indiaroba', 2802809, 17030, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (2287, 'Itabaiana', 2802908, 110041, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (2288, 'Itabaianinha', 2803005, 42339, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (2293, 'Itabi', 2803104, 4809, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (2396, 'Itaporanga d''Ajuda', 2803203, 36272, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (2525, 'Japaratuba', 2803302, 16432, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (2529, 'Japoatã', 2803401, 13737, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (2677, 'Lagarto', 2803500, 106330, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (2748, 'Laranjeiras', 2803609, 23932, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (2833, 'Macambira', 2803708, 7070, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (2875, 'Malhada dos Bois', 2803807, 3681, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (2876, 'Malhador', 2803906, 11697, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (2985, 'Maruim', 2804003, 15938, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (3115, 'Moita Bonita', 2804102, 11305, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (3138, 'Monte Alegre de Sergipe', 2804201, 14829, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (3225, 'Muribeca', 2804300, 8084, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (3259, 'Neópolis', 2804409, 16394, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (3280, 'Nossa Senhora Aparecida', 2804458, 9570, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (3281, 'Nossa Senhora da Glória', 2804508, 44088, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (3282, 'Nossa Senhora das Dores', 2804607, 25600, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (3284, 'Nossa Senhora de Lourdes', 2804706, 6413, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (3287, 'Nossa Senhora do Socorro', 2804805, 205611, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (3502, 'Pacatuba', 2804904, 12671, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (3699, 'Pedra Mole', 2805000, 2804, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (3712, 'Pedrinhas', 2805109, 7298, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (3812, 'Pinhão', 2805208, 5750, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (3838, 'Pirambu', 2805307, 8006, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (3896, 'Poço Redondo', 2805406, 29352, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (3897, 'Poço Verde', 2805505, 22221, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (3956, 'Porto da Folha', 2805604, 27345, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (4049, 'Propriá', 2805703, 27157, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (4143, 'Riachão do Dantas', 2805802, 18505, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (4157, 'Riachuelo', 2805901, 8832, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (4183, 'Ribeirópolis', 2806008, 17368, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (4281, 'Rosário do Catete', 2806107, 9516, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (4312, 'Salgado', 2806206, 20874, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (4423, 'Santa Luzia do Itanhy', 2806305, 14038, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (4520, 'Santana do São Francisco', 2806404, 7566, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (4471, 'Santa Rosa de Lima', 2806503, 4059, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (4532, 'Santo Amaro das Brotas', 2806602, 11281, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (4610, 'São Cristóvão', 2806701, 111567, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (4616, 'São Domingos', 2806800, 10567, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (4641, 'São Francisco', 2806909, 3337, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (4838, 'São Miguel do Aleixo', 2807006, 3462, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (5055, 'Simão Dias', 2807105, 44708, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (5066, 'Siriri', 2807204, 7978, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (5199, 'Telha', 2807303, 3405, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (5250, 'Tobias Barreto', 2807402, 52943, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (5257, 'Tomar do Geru', 2807501, 12047, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (5371, 'Umbaúba', 2807600, 24693, 0, 15, NULL);
INSERT INTO public.geo_municipios VALUES (9, 'Abaíra', 2900108, 7366, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (10, 'Abaré', 2900207, 18303, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (20, 'Acajutiba', 2900306, 14187, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (36, 'Adustina', 2900355, 14470, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (58, 'Água Fria', 2900405, 14798, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1687, 'Érico Cardoso', 2900504, 10932, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (84, 'Aiquara', 2900603, 4627, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (94, 'Alagoinhas', 2900702, 161682, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (101, 'Alcobaça', 2900801, 25769, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (121, 'Almadina', 2900900, 5267, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (196, 'Amargosa', 2901007, 38656, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (198, 'Amélia Rodrigues', 2901106, 24814, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (199, 'América Dourada', 2901155, 15566, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (213, 'Anagé', 2901205, 26772, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (228, 'Andaraí', 2901304, 13557, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (230, 'Andorinha', 2901353, 15496, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (240, 'Angical', 2901403, 14183, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (245, 'Anguera', 2901502, 11521, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (256, 'Antas', 2901601, 14915, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (260, 'Antônio Cardoso', 2901700, 11494, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (264, 'Antônio Gonçalves', 2901809, 11258, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (284, 'Aporá', 2901908, 16344, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (286, 'Apuarema', 2901957, 7090, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (300, 'Aracatu', 2902005, 14456, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (298, 'Araçás', 2902054, 11960, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (302, 'Araci', 2902104, 50282, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (325, 'Aramari', 2902203, 10091, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (354, 'Arataca', 2902252, 10405, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (357, 'Aratuípe', 2902302, 9003, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (431, 'Aurelino Leal', 2902401, 11276, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (458, 'Baianópolis', 2902500, 14163, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (460, 'Baixa Grande', 2902609, 18579, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (488, 'Banzaê', 2902658, 12270, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (507, 'Barra', 2902708, 53745, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (510, 'Barra da Estiva', 2902807, 27890, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (521, 'Barra do Choça', 2902906, 38671, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (526, 'Barra do Mendes', 2903003, 14404, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (532, 'Barra do Rocha', 2903102, 5878, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (543, 'Barreiras', 2903201, 172521, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (551, 'Barro Alto', 2903235, 13932, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (555, 'Barrocas', 2903276, 15814, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (554, 'Barro Preto', 2903300, 5909, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (591, 'Belmonte', 2903409, 20490, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (593, 'Belo Campo', 2903508, 19104, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (631, 'Biritinga', 2903607, 15599, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (641, 'Boa Nova', 2903706, 13587, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (655, 'Boa Vista do Tupim', 2903805, 17221, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (682, 'Bom Jesus da Lapa', 2903904, 68869, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (684, 'Bom Jesus da Serra', 2903953, 10010, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (715, 'Boninal', 2904001, 14143, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (716, 'Bonito', 2904050, 16453, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (727, 'Boquira', 2904100, 19723, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (740, 'Botuporã', 2904209, 11443, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (780, 'Brejões', 2904308, 13195, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (781, 'Brejolândia', 2904407, 9344, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (788, 'Brotas de Macaúbas', 2904506, 12190, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (790, 'Brumado', 2904605, 74617, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (796, 'Buerarema', 2904704, 14853, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (812, 'Buritirama', 2904753, 20230, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (822, 'Caatiba', 2904803, 6041, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (824, 'Cabaceiras do Paraguaçu', 2904852, 17009, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (842, 'Cachoeira', 2904902, 30450, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (869, 'Caculé', 2905008, 23336, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (870, 'Caém', 2905107, 10736, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (872, 'Caetanos', 2905156, 11370, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (875, 'Caetité', 2905206, 54852, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (876, 'Cafarnaum', 2905305, 18073, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (892, 'Cairu', 2905404, 18662, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (912, 'Caldeirão Grande', 2905503, 13626, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (917, 'Camacan', 2905602, 22239, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (918, 'Camaçari', 2905701, 323676, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (921, 'Camamu', 2905800, 31621, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (961, 'Campo Alegre de Lourdes', 2905909, 32613, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (973, 'Campo Formoso', 2906006, 75311, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1009, 'Canápolis', 2906105, 10668, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1011, 'Canarana', 2906204, 25024, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1015, 'Canavieiras', 2906303, 34437, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1016, 'Candeal', 2906402, 7914, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1017, 'Candeias', 2906501, 74645, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1021, 'Candiba', 2906600, 13410, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1027, 'Cândido Sales', 2906709, 26472, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1041, 'Cansanção', 2906808, 39878, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1048, 'Canudos', 2906824, 16722, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1064, 'Capela do Alto Alegre', 2906857, 11016, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1070, 'Capim Grosso', 2906873, 35627, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1095, 'Caraíbas', 2906899, 10258, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1107, 'Caravelas', 2906907, 21719, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1110, 'Cardeal da Silva', 2907004, 8632, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1119, 'Carinhanha', 2907103, 30498, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1161, 'Casa Nova', 2907202, 76416, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1182, 'Castro Alves', 2907301, 25468, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1194, 'Catolândia', 2907400, 3566, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1196, 'Catu', 2907509, 50068, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1201, 'Caturama', 2907558, 9127, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1222, 'Central', 2907608, 16844, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1270, 'Chorrochó', 2907707, 10932, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1275, 'Cícero Dantas', 2907806, 32314, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1280, 'Cipó', 2907905, 17910, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1289, 'Coaraci', 2908002, 17460, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1297, 'Cocos', 2908101, 19926, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1332, 'Conceição da Feira', 2908200, 21556, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1337, 'Conceição do Almeida', 2908309, 16087, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1341, 'Conceição do Coité', 2908408, 71860, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1342, 'Conceição do Jacuípe', 2908507, 37816, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1355, 'Conde', 2908606, 24484, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1357, 'Condeúba', 2908705, 17563, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1376, 'Contendas do Sincorá', 2908804, 4506, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1382, 'Coração de Maria', 2908903, 28544, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1386, 'Cordeiros', 2909000, 7735, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1393, 'Coribe', 2909109, 14444, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1407, 'Coronel João Sá', 2909208, 17602, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1425, 'Correntina', 2909307, 34347, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1439, 'Cotegipe', 2909406, 13451, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1452, 'Cravolândia', 2909505, 4463, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1455, 'Crisópolis', 2909604, 20348, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1470, 'Cristópolis', 2909703, 14585, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1478, 'Cruz das Almas', 2909802, 63437, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1509, 'Curaçá', 2909901, 36220, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1534, 'Dário Meira', 2910008, 11316, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1563, 'Dias d''Ávila', 2910057, 75516, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1595, 'Dom Basílio', 2910107, 12348, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1603, 'Dom Macedo Costa', 2910206, 4627, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1656, 'Elísio Medrado', 2910305, 8071, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1665, 'Encruzilhada', 2910404, 19373, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1675, 'Entre Rios', 2910503, 39880, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1711, 'Esplanada', 2910602, 34179, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1729, 'Euclides da Cunha', 2910701, 64969, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1733, 'Eunápolis', 2910727, 121577, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1751, 'Fátima', 2910750, 18489, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1761, 'Feira da Mata', 2910776, 5838, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1762, 'Feira de Santana', 2910800, 663408, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1793, 'Filadélfia', 2910859, 18694, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1794, 'Firmino Alves', 2910909, 4981, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1809, 'Floresta Azul', 2911006, 11466, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1827, 'Formosa do Rio Preto', 2911105, 27700, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1885, 'Gandu', 2911204, 34154, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1898, 'Gavião', 2911253, 4485, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1908, 'Gentio do Ouro', 2911303, 11287, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1916, 'Glória', 2911402, 16139, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1941, 'Gongogi', 2911501, 5399, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1953, 'Governador Mangabeira', 2911600, 21387, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1989, 'Guajeru', 2911659, 8136, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (1992, 'Guanambi', 2911709, 93873, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2029, 'Guaratinga', 2911808, 19360, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2058, 'Heliópolis', 2911857, 13040, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2079, 'Iaçu', 2911907, 25299, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2097, 'Ibiassucê', 2912004, 10739, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2098, 'Ibicaraí', 2912103, 22067, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2100, 'Ibicoara', 2912202, 21952, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2101, 'Ibicuí', 2912301, 14236, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2104, 'Ibipeba', 2912400, 17139, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2105, 'Ibipitanga', 2912509, 14318, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2107, 'Ibiquera', 2912608, 3829, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2115, 'Ibirapitanga', 2912707, 27029, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2116, 'Ibirapuã', 2912806, 9332, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2119, 'Ibirataia', 2912905, 19379, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2122, 'Ibitiara', 2913002, 15036, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2125, 'Ibititá', 2913101, 17525, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2129, 'Ibotirama', 2913200, 27771, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2136, 'Ichu', 2913309, 6439, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2142, 'Igaporã', 2913408, 16088, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2154, 'Igrapiúna', 2913457, 13477, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2158, 'Iguaí', 2913507, 21677, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2174, 'Ilhéus', 2913606, 189259, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2209, 'Inhambupe', 2913705, 35384, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2229, 'Ipecaetá', 2913804, 13973, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2233, 'Ipiaú', 2913903, 42359, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2236, 'Ipirá', 2914000, 59183, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2258, 'Ipupiara', 2914109, 10377, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2266, 'Irajuba', 2914208, 6211, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2267, 'Iramaia', 2914307, 11018, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2272, 'Iraquara', 2914406, 24901, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2273, 'Irará', 2914505, 29630, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2277, 'Irecê', 2914604, 79105, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2289, 'Itabela', 2914653, 29589, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2291, 'Itaberaba', 2914703, 68590, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2298, 'Itabuna', 2914802, 196041, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2302, 'Itacaré', 2914901, 29641, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2306, 'Itaeté', 2915007, 13734, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2307, 'Itagi', 2915106, 14737, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2308, 'Itagibá', 2915205, 15692, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2309, 'Itagimirim', 2915304, 6464, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2311, 'Itaguaçu da Bahia', 2915353, 12656, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2333, 'Itaju do Colônia', 2915403, 5742, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2335, 'Itajuípe', 2915502, 19138, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2337, 'Itamaraju', 2915601, 61947, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2341, 'Itamari', 2915700, 7158, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2345, 'Itambé', 2915809, 24912, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2350, 'Itanagra', 2915908, 6069, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2354, 'Itanhém', 2916005, 18172, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2362, 'Itaparica', 2916104, 20339, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2363, 'Itapé', 2916203, 10640, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2364, 'Itapebi', 2916302, 9437, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2374, 'Itapetinga', 2916401, 68714, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2379, 'Itapicuru', 2916500, 33311, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2388, 'Itapitanga', 2916609, 10648, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2404, 'Itaquara', 2916708, 8478, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2409, 'Itarantim', 2916807, 17456, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2419, 'Itatim', 2916856, 16526, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2437, 'Itiruçu', 2916906, 11165, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2438, 'Itiúba', 2917003, 35489, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2440, 'Itororó', 2917102, 16920, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2442, 'Ituaçu', 2917201, 18519, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2443, 'Ituberá', 2917300, 22022, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2454, 'Iuiu', 2917334, 11584, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2467, 'Jaborandi', 2917359, 9598, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2473, 'Jacaraci', 2917409, 14919, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2483, 'Jacobina', 2917508, 87121, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2493, 'Jaguaquara', 2917607, 47519, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2496, 'Jaguarari', 2917706, 34609, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2503, 'Jaguaripe', 2917805, 18395, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2515, 'Jandaíra', 2917904, 9483, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2570, 'Jequié', 2918001, 169623, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2574, 'Jeremoabo', 2918100, 39573, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2584, 'Jiquiriçá', 2918209, 14076, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2585, 'Jitaúna', 2918308, 14571, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2594, 'João Dourado', 2918357, 25976, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2626, 'Juazeiro', 2918407, 257616, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2631, 'Jucuruçu', 2918456, 9934, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2664, 'Jussara', 2918506, 17053, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2665, 'Jussari', 2918555, 6378, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2666, 'Jussiape', 2918605, 7550, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2675, 'Lafaiete Coutinho', 2918704, 4235, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2711, 'Lagoa Real', 2918753, 14553, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2722, 'Laje', 2918803, 21706, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2729, 'Lajedão', 2918902, 4002, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2730, 'Lajedinho', 2919009, 3600, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2732, 'Lajedo do Tabocal', 2919058, 7666, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2736, 'Lamarão', 2919108, 9302, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2742, 'Lapão', 2919157, 27025, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2753, 'Lauro de Freitas', 2919207, 221023, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2765, 'Lençóis', 2919306, 11216, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2773, 'Licínio de Almeida', 2919405, 12196, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2791, 'Livramento de Nossa Senhora', 2919504, 46476, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2812, 'Luís Eduardo Magalhães', 2919553, 119947, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2831, 'Macajuba', 2919603, 10723, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2836, 'Macarani', 2919702, 22924, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2840, 'Macaúbas', 2919801, 43587, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2850, 'Macururé', 2919900, 7417, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2853, 'Madre de Deus', 2919926, 19271, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2857, 'Maetinga', 2919959, 7224, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2863, 'Maiquinique', 2920007, 9007, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2864, 'Mairi', 2920106, 18102, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2873, 'Malhada', 2920205, 15796, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2874, 'Malhada de Pedras', 2920304, 8992, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2905, 'Manoel Vitorino', 2920403, 14280, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2906, 'Mansidão', 2920452, 14595, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2921, 'Maracás', 2920502, 29450, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2923, 'Maragogipe', 2920601, 36875, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2933, 'Maraú', 2920700, 25965, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2941, 'Marcionílio Souza', 2920809, 9447, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2988, 'Mascote', 2920908, 13897, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (2994, 'Mata de São João', 2921005, 45073, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3008, 'Matina', 2921054, 10593, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3038, 'Medeiros Neto', 2921104, 22524, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3057, 'Miguel Calmon', 2921203, 25213, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3062, 'Milagres', 2921302, 11438, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3091, 'Mirangaba', 2921401, 16150, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3093, 'Mirante', 2921450, 10529, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3158, 'Monte Santo', 2921500, 49793, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3179, 'Morpará', 2921609, 8209, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3189, 'Morro do Chapéu', 2921708, 35245, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3196, 'Mortugaba', 2921807, 11469, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3206, 'Mucugê', 2921906, 12768, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3208, 'Mucuri', 2922003, 40213, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3214, 'Mulungu do Morro', 2922052, 13660, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3215, 'Mundo Novo', 2922102, 16997, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3220, 'Muniz Ferreira', 2922201, 7462, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3222, 'Muquém do São Francisco', 2922250, 10810, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3229, 'Muritiba', 2922300, 30210, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3231, 'Mutuípe', 2922409, 20569, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3251, 'Nazaré', 2922508, 28450, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3266, 'Nilo Peçanha', 2922607, 12381, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3277, 'Nordestina', 2922656, 19903, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3307, 'Nova Canaã', 2922706, 13910, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3324, 'Nova Fátima', 2922730, 8301, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3332, 'Nova Ibiá', 2922755, 6691, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3339, 'Nova Itarana', 2922805, 8085, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3369, 'Nova Redenção', 2922854, 7634, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3381, 'Nova Soure', 2922904, 24828, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3391, 'Nova Viçosa', 2923001, 41699, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3406, 'Novo Horizonte', 2923035, 11605, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3425, 'Novo Triunfo', 2923050, 10935, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3449, 'Olindina', 2923100, 22838, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3453, 'Oliveira dos Brejinhos', 2923209, 21315, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3476, 'Ouriçangas', 2923308, 7912, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3495, 'Ourolândia', 2923357, 20236, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3534, 'Palmas de Monte Alto', 2923407, 20656, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3544, 'Palmeiras', 2923506, 10962, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3587, 'Paramirim', 2923605, 21104, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3606, 'Paratinga', 2923704, 30689, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3617, 'Paripiranga', 2923803, 27854, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3656, 'Pau Brasil', 2923902, 9494, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3673, 'Paulo Afonso', 2924009, 119686, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3683, 'Pé de Serra', 2924058, 13678, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3704, 'Pedrão', 2924108, 6392, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3716, 'Pedro Alexandre', 2924207, 14169, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3770, 'Piatã', 2924306, 21010, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3782, 'Pilão Arcado', 2924405, 37493, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3794, 'Pindaí', 2924504, 15106, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3798, 'Pindobaçu', 2924603, 19579, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3819, 'Pintadas', 2924652, 10651, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3833, 'Piraí do Norte', 2924678, 11527, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3861, 'Piripá', 2924702, 9042, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3863, 'Piritiba', 2924801, 17569, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3877, 'Planaltino', 2924900, 8226, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3878, 'Planalto', 2925006, 24018, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3898, 'Poções', 2925105, 50893, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3902, 'Pojuca', 2925204, 33541, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3932, 'Ponto Novo', 2925253, 18848, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3976, 'Porto Seguro', 2925303, 184087, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3987, 'Potiraguá', 2925402, 10659, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (3997, 'Prado', 2925501, 37733, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4018, 'Presidente Dutra', 2925600, 15702, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4022, 'Presidente Jânio Quadros', 2925709, 12941, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4035, 'Presidente Tancredo Neves', 2925758, 29622, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4072, 'Queimadas', 2925808, 27490, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4080, 'Quijingue', 2925907, 26431, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4092, 'Quixabeira', 2925931, 9861, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4099, 'Rafael Jambeiro', 2925956, 20023, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4125, 'Remanso', 2926004, 42957, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4138, 'Retirolândia', 2926103, 14199, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4141, 'Riachão das Neves', 2926202, 22352, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4144, 'Riachão do Jacuípe', 2926301, 35251, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4150, 'Riacho de Santana', 2926400, 32032, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4163, 'Ribeira do Amparo', 2926509, 14529, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4165, 'Ribeira do Pombal', 2926608, 56449, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4173, 'Ribeirão do Largo', 2926657, 10021, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4207, 'Rio de Contas', 2926707, 13641, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4209, 'Rio do Antônio', 2926806, 13469, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4213, 'Rio do Pires', 2926905, 10764, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4242, 'Rio Real', 2927002, 36938, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4260, 'Rodelas', 2927101, 10959, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4295, 'Ruy Barbosa', 2927200, 29575, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4317, 'Salinas da Margarida', 2927309, 15685, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4333, 'Salvador', 2927408, 2559945, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4349, 'Santa Bárbara', 2927507, 21845, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4358, 'Santa Brígida', 2927606, 15411, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4369, 'Santa Cruz Cabrália', 2927705, 31148, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4373, 'Santa Cruz da Vitória', 2927804, 4612, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4407, 'Santa Inês', 2927903, 10621, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4494, 'Santaluz', 2928000, 40196, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4421, 'Santa Luzia', 2928059, 14405, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4434, 'Santa Maria da Vitória', 2928109, 40486, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4495, 'Santana', 2928208, 25531, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4524, 'Santanópolis', 2928307, 9046, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4454, 'Santa Rita de Cássia', 2928406, 28932, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4487, 'Santa Terezinha', 2928505, 10914, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4530, 'Santo Amaro', 2928604, 58384, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4545, 'Santo Antônio de Jesus', 2928703, 110268, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4574, 'Santo Estêvão', 2928802, 55333, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4612, 'São Desidério', 2928901, 35161, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4613, 'São Domingos', 2928950, 8687, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4629, 'São Félix', 2929008, 11014, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4633, 'São Félix do Coribe', 2929057, 15816, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4627, 'São Felipe', 2929107, 20927, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4651, 'São Francisco do Conde', 2929206, 41272, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4660, 'São Gabriel', 2929255, 19246, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4678, 'São Gonçalo dos Campos', 2929305, 42409, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4753, 'São José da Vitória', 2929354, 5415, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4779, 'São José do Jacuípe', 2929370, 10594, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4835, 'São Miguel das Matas', 2929404, 10625, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4901, 'São Sebastião do Passé', 2929503, 42951, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4928, 'Sapeaçu', 2929602, 18699, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4943, 'Sátiro Dias', 2929701, 16468, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4946, 'Saubara', 2929750, 11875, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4949, 'Saúde', 2929800, 10612, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4951, 'Seabra', 2929909, 48894, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4955, 'Sebastião Laranjeiras', 2930006, 9556, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4981, 'Senhor do Bonfim', 2930105, 78193, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5004, 'Serra do Ramalho', 2930154, 36517, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4986, 'Sento Sé', 2930204, 40310, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5007, 'Serra Dourada', 2930303, 17558, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5012, 'Serra Preta', 2930402, 18818, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5023, 'Serrinha', 2930501, 84928, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5028, 'Serrolândia', 2930600, 13893, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5058, 'Simões Filho', 2930709, 120429, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5068, 'Sítio do Mato', 2930758, 14030, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5069, 'Sítio do Quinto', 2930766, 14504, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5073, 'Sobradinho', 2930774, 27222, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5094, 'Souto Soares', 2930808, 17777, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5116, 'Tabocas do Brejo Velho', 2930907, 12367, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5146, 'Tanhaçu', 2931004, 21828, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5149, 'Tanque Novo', 2931053, 17815, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5150, 'Tanquinho', 2931103, 7998, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5156, 'Taperoá', 2931202, 18542, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5163, 'Tapiramutá', 2931301, 16200, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5192, 'Teixeira de Freitas', 2931350, 154114, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5204, 'Teodoro Sampaio', 2931400, 7261, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5206, 'Teofilândia', 2931509, 21824, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5208, 'Teolândia', 2931608, 15809, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5220, 'Terra Nova', 2931707, 10923, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5278, 'Tremedal', 2931806, 16604, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5310, 'Tucano', 2931905, 51067, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5348, 'Uauá', 2932002, 25457, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5351, 'Ubaíra', 2932101, 19118, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5352, 'Ubaitaba', 2932200, 17797, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5356, 'Ubatã', 2932309, 15605, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5364, 'Uibaí', 2932408, 13891, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5372, 'Umburanas', 2932457, 13692, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5377, 'Una', 2932507, 18117, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5391, 'Urandi', 2932606, 15759, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5403, 'Uruçuca', 2932705, 22178, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5414, 'Utinga', 2932804, 16603, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5423, 'Valença', 2932903, 90075, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5425, 'Valente', 2933000, 25138, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5452, 'Várzea da Roça', 2933059, 14308, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5453, 'Várzea do Poço', 2933109, 8325, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5456, 'Várzea Nova', 2933158, 13883, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5458, 'Varzedo', 2933174, 10357, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5470, 'Vera Cruz', 2933208, 45386, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5478, 'Vereda', 2933257, 6076, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5537, 'Vitória da Conquista', 2933307, 398970, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5549, 'Wagner', 2933406, 9883, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5552, 'Wanderley', 2933455, 13481, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5555, 'Wenceslau Guimarães', 2933505, 25835, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (5567, 'Xique-Xique', 2933604, 47056, 0, 16, NULL);
INSERT INTO public.geo_municipios VALUES (4, 'Abadia dos Dourados', 3100104, 6326, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (6, 'Abaeté', 3100203, 23185, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (15, 'Abre Campo', 3100302, 14395, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (18, 'Acaiaca', 3100401, 4000, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (31, 'Açucena', 3100500, 8862, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (48, 'Água Boa', 3100609, 12245, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (54, 'Água Comprida', 3100708, 2176, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (65, 'Aguanil', 3100807, 4527, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (72, 'Águas Formosas', 3100906, 18859, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (76, 'Águas Vermelhas', 3101003, 14643, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (83, 'Aimorés', 3101102, 26257, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (86, 'Aiuruoca', 3101201, 6397, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (88, 'Alagoa', 3101300, 2823, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (96, 'Albertina', 3101409, 3031, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (108, 'Além Paraíba', 3101508, 30994, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (112, 'Alfenas', 3101607, 82637, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (115, 'Alfredo Vasconcelos', 3101631, 7285, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (124, 'Almenara', 3101706, 42137, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (129, 'Alpercata', 3101805, 7009, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (131, 'Alpinópolis', 3101904, 18673, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (139, 'Alterosa', 3102001, 14291, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (151, 'Alto Caparaó', 3102050, 6043, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (165, 'Alto Rio Doce', 3102100, 10871, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (173, 'Alvarenga', 3102209, 3961, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (178, 'Alvinópolis', 3102308, 15355, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (181, 'Alvorada de Minas', 3102407, 4393, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (210, 'Amparo do Serra', 3102506, 4554, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (231, 'Andradas', 3102605, 42708, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (847, 'Cachoeira de Pajeú', 3102704, 9360, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (234, 'Andrelândia', 3102803, 12157, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (236, 'Angelândia', 3102852, 7839, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (261, 'Antônio Carlos', 3102902, 11356, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (263, 'Antônio Dias', 3103009, 9362, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (269, 'Antônio Prado de Minas', 3103108, 1545, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (295, 'Araçaí', 3103207, 2220, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (303, 'Aracitaba', 3103306, 2096, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (309, 'Araçuaí', 3103405, 35124, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (321, 'Araguari', 3103504, 123959, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (330, 'Arantina', 3103603, 3004, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (334, 'Araponga', 3103702, 8217, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (336, 'Araporã', 3103751, 9196, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (338, 'Arapuá', 3103801, 2662, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (360, 'Araújos', 3103900, 9708, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (361, 'Araxá', 3104007, 119834, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (362, 'Arceburgo', 3104106, 9323, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (364, 'Arcos', 3104205, 43941, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (366, 'Areado', 3104304, 14245, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (379, 'Argirita', 3104403, 2706, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (380, 'Aricanduva', 3104452, 4820, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (381, 'Arinos', 3104502, 17574, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (417, 'Astolfo Dutra', 3104601, 14697, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (423, 'Ataléia', 3104700, 13907, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (428, 'Augusto de Lima', 3104809, 4553, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (453, 'Baependi', 3104908, 18796, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (465, 'Baldim', 3105004, 7577, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (477, 'Bambuí', 3105103, 24258, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (481, 'Bandeira', 3105202, 4800, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (482, 'Bandeira do Sul', 3105301, 6218, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (491, 'Barão de Cocais', 3105400, 32424, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (495, 'Barão do Monte Alto', 3105509, 4915, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (499, 'Barbacena', 3105608, 129757, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (536, 'Barra Longa', 3105707, 5696, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (559, 'Barroso', 3105905, 20640, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (576, 'Bela Vista de Minas', 3106002, 10442, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (590, 'Belmiro Braga', 3106101, 3286, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (594, 'Belo Horizonte', 3106200, 2415451, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (597, 'Belo Oriente', 3106309, 24587, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (598, 'Belo Vale', 3106408, 9074, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (610, 'Berilo', 3106507, 9515, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (618, 'Bertópolis', 3106606, 4546, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (611, 'Berizal', 3106655, 4264, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (622, 'Betim', 3106705, 433902, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (624, 'Bias Fortes', 3106804, 3346, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (625, 'Bicas', 3106903, 14383, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (628, 'Biquinhas', 3107000, 2385, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (636, 'Boa Esperança', 3107109, 41547, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (660, 'Bocaina de Minas', 3107208, 5551, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (662, 'Bocaiúva', 3107307, 49919, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (670, 'Bom Despacho', 3107406, 54738, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (676, 'Bom Jardim de Minas', 3107505, 7007, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (683, 'Bom Jesus da Penha', 3107604, 4710, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (687, 'Bom Jesus do Amparo', 3107703, 5797, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (689, 'Bom Jesus do Galho', 3107802, 14683, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (701, 'Bom Repouso', 3107901, 13434, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (705, 'Bom Sucesso', 3108008, 17519, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (711, 'Bonfim', 3108107, 7747, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (714, 'Bonfinópolis de Minas', 3108206, 5585, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (720, 'Bonito de Minas', 3108255, 10557, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (733, 'Borda da Mata', 3108305, 17861, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (737, 'Botelhos', 3108404, 15144, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (739, 'Botumirim', 3108503, 5772, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (753, 'Brasilândia de Minas', 3108552, 15535, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (759, 'Brasília de Minas', 3108602, 33332, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (750, 'Brás Pires', 3108701, 4278, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (762, 'Braúnas', 3108800, 4417, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (764, 'Brazópolis', 3108909, 14478, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (789, 'Brumadinho', 3109006, 41382, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (793, 'Bueno Brandão', 3109105, 11176, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (794, 'Buenópolis', 3109204, 9117, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (797, 'Bugre', 3109253, 4169, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (815, 'Buritis', 3109303, 24860, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (817, 'Buritizeiro', 3109402, 23756, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (825, 'Cabeceira Grande', 3109451, 6824, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (832, 'Cabo Verde', 3109501, 11150, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (844, 'Cachoeira da Prata', 3109600, 3790, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (846, 'Cachoeira de Minas', 3109709, 12353, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (852, 'Cachoeira Dourada', 3109808, 2329, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (871, 'Caetanópolis', 3109907, 11976, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (873, 'Caeté', 3110004, 39704, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (882, 'Caiana', 3110103, 5505, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (904, 'Cajuri', 3110202, 4195, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (908, 'Caldas', 3110301, 14666, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (919, 'Camacho', 3110400, 2836, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (922, 'Camanducaia', 3110509, 28152, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (933, 'Cambuí', 3110608, 31252, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (934, 'Cambuquira', 3110707, 12543, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (938, 'Campanário', 3110806, 2852, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (939, 'Campanha', 3110905, 16406, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (940, 'Campestre', 3111002, 21167, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (951, 'Campina Verde', 3111101, 18129, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (963, 'Campo Azul', 3111150, 3810, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (964, 'Campo Belo', 3111200, 54106, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (969, 'Campo do Meio', 3111309, 11627, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (972, 'Campo Florido', 3111408, 9019, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (990, 'Campos Altos', 3111507, 13020, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (996, 'Campos Gerais', 3111606, 26693, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1004, 'Canaã', 3111705, 4847, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1010, 'Canápolis', 3111804, 10678, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1003, 'Cana Verde', 3111903, 5328, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1018, 'Candeias', 3112000, 14188, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1043, 'Cantagalo', 3112059, 4020, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1059, 'Caparaó', 3112109, 5133, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1065, 'Capela Nova', 3112208, 4379, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1066, 'Capelinha', 3112307, 42162, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1067, 'Capetinga', 3112406, 6603, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1069, 'Capim Branco', 3112505, 11316, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1071, 'Capinópolis', 3112604, 14847, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1076, 'Capitão Andrade', 3112653, 4619, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1078, 'Capitão Enéas', 3112703, 14406, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1082, 'Capitólio', 3112802, 11111, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1088, 'Caputira', 3112901, 9128, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1094, 'Caraí', 3113008, 19376, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1097, 'Caranaíba', 3113107, 2925, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1098, 'Carandaí', 3113206, 24436, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1099, 'Carangola', 3113305, 32105, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1102, 'Caratinga', 3113404, 91082, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1109, 'Carbonita', 3113503, 8574, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1113, 'Careaçu', 3113602, 7093, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1128, 'Carlos Chagas', 3113701, 18717, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1130, 'Carmésia', 3113800, 2702, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1132, 'Carmo da Cachoeira', 3113909, 11758, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1133, 'Carmo da Mata', 3114006, 11302, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1134, 'Carmo de Minas', 3114105, 14136, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1135, 'Carmo do Cajuru', 3114204, 24775, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1136, 'Carmo do Paranaíba', 3114303, 29872, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1137, 'Carmo do Rio Claro', 3114402, 21545, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1141, 'Carmópolis de Minas', 3114501, 18621, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1147, 'Carneirinho', 3114550, 9636, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1152, 'Carrancas', 3114600, 4168, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1157, 'Carvalhópolis', 3114709, 3421, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1158, 'Carvalhos', 3114808, 4498, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1160, 'Casa Grande', 3114907, 2260, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1163, 'Cascalho Rico', 3115003, 2745, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1171, 'Cássia', 3115102, 17487, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1331, 'Conceição da Barra de Minas', 3115201, 3558, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1183, 'Cataguases', 3115300, 67600, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1189, 'Catas Altas', 3115359, 5741, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1190, 'Catas Altas da Noruega', 3115409, 3107, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1198, 'Catuji', 3115458, 7269, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1203, 'Catuti', 3115474, 4771, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1206, 'Caxambu', 3115508, 21390, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1217, 'Cedro do Abaeté', 3115607, 1078, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1223, 'Central de Minas', 3115706, 6186, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1225, 'Centralina', 3115805, 10454, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1246, 'Chácara', 3115904, 3211, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1247, 'Chalé', 3116001, 6315, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1251, 'Chapada do Norte', 3116100, 9515, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1253, 'Chapada Gaúcha', 3116159, 12992, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1265, 'Chiador', 3116209, 2870, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1281, 'Cipotânea', 3116308, 5502, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1283, 'Claraval', 3116407, 4980, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1284, 'Claro dos Poções', 3116506, 7202, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1286, 'Cláudio', 3116605, 32192, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1301, 'Coimbra', 3116704, 7300, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1322, 'Coluna', 3116803, 8165, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1324, 'Comendador Gomes', 3116902, 2795, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1326, 'Comercinho', 3117009, 6458, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1329, 'Conceição da Aparecida', 3117108, 10740, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1334, 'Conceição das Pedras', 3117207, 2843, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1333, 'Conceição das Alagoas', 3117306, 30589, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1335, 'Conceição de Ipanema', 3117405, 4503, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1344, 'Conceição do Mato Dentro', 3117504, 24846, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1345, 'Conceição do Pará', 3117603, 5601, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1346, 'Conceição do Rio Verde', 3117702, 12751, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1348, 'Conceição dos Ouros', 3117801, 11250, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1359, 'Cônego Marinho', 3117836, 7446, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1360, 'Confins', 3117876, 7836, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1363, 'Congonhal', 3117900, 11483, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1364, 'Congonhas', 3118007, 55542, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1365, 'Congonhas do Norte', 3118106, 4920, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1367, 'Conquista', 3118205, 6890, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1369, 'Conselheiro Lafaiete', 3118304, 139858, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1371, 'Conselheiro Pena', 3118403, 20989, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1372, 'Consolação', 3118502, 1561, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1374, 'Contagem', 3118601, 652973, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1377, 'Coqueiral', 3118700, 9179, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1381, 'Coração de Jesus', 3118809, 26125, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1388, 'Cordisburgo', 3118908, 7481, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1389, 'Cordislândia', 3119005, 3225, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1394, 'Corinto', 3119104, 23981, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1396, 'Coroaci', 3119203, 11279, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1399, 'Coromandel', 3119302, 30209, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1404, 'Coronel Fabriciano', 3119401, 108857, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1411, 'Coronel Murta', 3119500, 8194, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1412, 'Coronel Pacheco', 3119609, 2779, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1416, 'Coronel Xavier Chaves', 3119708, 3610, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1417, 'Córrego Danta', 3119807, 2935, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1418, 'Córrego do Bom Jesus', 3119906, 4493, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1420, 'Córrego Fundo', 3119955, 6355, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1421, 'Córrego Novo', 3120003, 2889, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1443, 'Couto de Magalhães de Minas', 3120102, 4355, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1454, 'Crisólita', 3120151, 5219, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1457, 'Cristais', 3120201, 12688, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1463, 'Cristália', 3120300, 5103, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1465, 'Cristiano Otoni', 3120409, 4704, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1467, 'Cristina', 3120508, 10657, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1475, 'Crucilândia', 3120607, 5712, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1484, 'Cruzeiro da Fortaleza', 3120706, 3623, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1491, 'Cruzília', 3120805, 15879, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1507, 'Cuparaque', 3120839, 3924, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1518, 'Curral de Dentro', 3120870, 7692, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1527, 'Curvelo', 3120904, 84709, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1535, 'Datas', 3121001, 5651, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1539, 'Delfim Moreira', 3121100, 8137, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1540, 'Delfinópolis', 3121209, 8938, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1542, 'Delta', 3121258, 11275, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1550, 'Descoberto', 3121308, 5081, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1552, 'Desterro de Entre Rios', 3121407, 7979, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1553, 'Desterro do Melo', 3121506, 3061, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1560, 'Diamantina', 3121605, 49625, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1565, 'Diogo de Vasconcelos', 3121704, 3568, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1566, 'Dionísio', 3121803, 6594, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1572, 'Divinésia', 3121902, 4532, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1573, 'Divino', 3122009, 21521, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1574, 'Divino das Laranjeiras', 3122108, 4110, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1577, 'Divinolândia de Minas', 3122207, 6560, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1578, 'Divinópolis', 3122306, 244769, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1581, 'Divisa Alegre', 3122355, 6568, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1582, 'Divisa Nova', 3122405, 6010, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1583, 'Divisópolis', 3122454, 10730, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1596, 'Dom Bosco', 3122470, 3759, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1597, 'Dom Cavati', 3122504, 4954, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1602, 'Dom Joaquim', 3122603, 5096, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1607, 'Dom Silvério', 3122702, 5360, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1608, 'Dom Viçoso', 3122801, 3191, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1612, 'Dona Euzébia', 3122900, 6258, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1615, 'Dores de Campos', 3123007, 10401, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1616, 'Dores de Guanhães', 3123106, 5107, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1617, 'Dores do Indaiá', 3123205, 12678, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1619, 'Dores do Turvo', 3123304, 5222, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1620, 'Doresópolis', 3123403, 1500, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1625, 'Douradoquara', 3123502, 1870, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1642, 'Durandé', 3123528, 8090, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1657, 'Elói Mendes', 3123601, 27510, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1669, 'Engenheiro Caldas', 3123700, 14684, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1671, 'Engenheiro Navarro', 3123809, 6336, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1674, 'Entre Folhas', 3123858, 5297, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1677, 'Entre Rios de Minas', 3123908, 15191, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1693, 'Ervália', 3124005, 21222, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1696, 'Esmeraldas', 3124104, 94543, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1697, 'Espera Feliz', 3124203, 24922, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1706, 'Espinosa', 3124302, 31366, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1708, 'Espírito Santo do Dourado', 3124401, 7250, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1717, 'Estiva', 3124500, 11921, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1721, 'Estrela Dalva', 3124609, 2176, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1723, 'Estrela do Indaiá', 3124708, 2674, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1726, 'Estrela do Sul', 3124807, 6869, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1732, 'Eugenópolis', 3124906, 11116, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1735, 'Ewbank da Câmara', 3125002, 3994, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1736, 'Extrema', 3125101, 60681, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1742, 'Fama', 3125200, 2690, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1743, 'Faria Lemos', 3125309, 3222, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1767, 'Felício dos Santos', 3125408, 5253, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4676, 'São Gonçalo do Rio Preto', 3125507, 3099, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1769, 'Felisburgo', 3125606, 6558, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1770, 'Felixlândia', 3125705, 14281, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1776, 'Fernandes Tourinho', 3125804, 2803, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1786, 'Ferros', 3125903, 9543, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1787, 'Fervedouro', 3125952, 10716, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1812, 'Florestal', 3126000, 8548, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1822, 'Formiga', 3126109, 71113, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1830, 'Formoso', 3126208, 8088, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1836, 'Fortaleza de Minas', 3126307, 3422, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1841, 'Fortuna de Minas', 3126406, 3252, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1849, 'Francisco Badaró', 3126505, 6907, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1852, 'Francisco Dumont', 3126604, 4530, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1855, 'Francisco Sá', 3126703, 23691, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1857, 'Franciscópolis', 3126752, 4986, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1861, 'Frei Gaspar', 3126802, 5722, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1862, 'Frei Inocêncio', 3126901, 8269, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1863, 'Frei Lagonegro', 3126950, 3486, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1868, 'Fronteira', 3127008, 14980, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1869, 'Fronteira dos Vales', 3127057, 4373, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1871, 'Fruta de Leite', 3127073, 4473, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1872, 'Frutal', 3127107, 61588, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1875, 'Funilândia', 3127206, 4981, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1879, 'Galiléia', 3127305, 6209, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1884, 'Gameleiras', 3127339, 4831, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1914, 'Glaucilândia', 3127354, 2991, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1923, 'Goiabeira', 3127370, 2849, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1925, 'Goianá', 3127388, 4237, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1939, 'Gonçalves', 3127404, 4951, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1942, 'Gonzaga', 3127503, 5202, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1943, 'Gouveia', 3127602, 11524, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1956, 'Governador Valadares', 3127701, 266478, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1968, 'Grão Mogol', 3127800, 13987, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1975, 'Grupiara', 3127909, 1430, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1993, 'Guanhães', 3128006, 33596, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (1994, 'Guapé', 3128105, 14079, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2008, 'Guaraciaba', 3128204, 9882, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2010, 'Guaraciama', 3128253, 5245, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2015, 'Guaranésia', 3128303, 19679, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2016, 'Guarani', 3128402, 7685, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2026, 'Guarará', 3128501, 3052, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2032, 'Guarda-Mor', 3128600, 6689, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2042, 'Guaxupé', 3128709, 52862, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2044, 'Guidoval', 3128808, 7285, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2046, 'Guimarânia', 3128907, 8948, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2048, 'Guiricema', 3129004, 7759, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2049, 'Gurinhatã', 3129103, 5107, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2057, 'Heliodora', 3129202, 6283, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2080, 'Iapu', 3129301, 12675, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2090, 'Ibertioga', 3129400, 5357, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2091, 'Ibiá', 3129509, 22515, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2093, 'Ibiaí', 3129608, 6094, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2109, 'Ibiracatu', 3129657, 5089, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2110, 'Ibiraci', 3129707, 10753, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2120, 'Ibirité', 3129806, 180404, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2126, 'Ibitiúra de Minas', 3129905, 3441, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2127, 'Ibituruna', 3130002, 2726, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2132, 'Icaraí de Minas', 3130051, 10917, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2146, 'Igarapé', 3130101, 49729, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2153, 'Igaratinga', 3130200, 11434, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2162, 'Iguatama', 3130309, 6723, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2166, 'Ijaci', 3130408, 7422, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2176, 'Ilicínea', 3130507, 13321, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2182, 'Imbé de Minas', 3130556, 7277, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2192, 'Inconfidentes', 3130606, 7561, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2193, 'Indaiabira', 3130655, 6281, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2200, 'Indianópolis', 3130705, 6314, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2206, 'Ingaí', 3130804, 2630, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2212, 'Inhapim', 3130903, 22854, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2213, 'Inhaúma', 3131000, 6494, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2216, 'Inimutaba', 3131109, 7642, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2220, 'Ipaba', 3131158, 17619, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2222, 'Ipanema', 3131208, 20262, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2225, 'Ipatinga', 3131307, 234930, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2232, 'Ipiaçu', 3131406, 3792, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2256, 'Ipuiúna', 3131505, 9268, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2265, 'Iraí de Minas', 3131604, 7509, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2294, 'Itabira', 3131703, 118342, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2295, 'Itabirinha', 3131802, 10537, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2296, 'Itabirito', 3131901, 56818, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2300, 'Itacambira', 3132008, 4191, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2301, 'Itacarambi', 3132107, 17485, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2314, 'Itaguara', 3132206, 14500, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2324, 'Itaipé', 3132305, 10418, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2334, 'Itajubá', 3132404, 97065, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2338, 'Itamarandiba', 3132503, 34279, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2340, 'Itamarati de Minas', 3132602, 3692, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2342, 'Itambacuri', 3132701, 21129, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2347, 'Itambé do Mato Dentro', 3132800, 2162, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2348, 'Itamogi', 3132909, 11120, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2349, 'Itamonte', 3133006, 15294, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2352, 'Itanhandu', 3133105, 15815, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2355, 'Itanhomi', 3133204, 11233, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2356, 'Itaobim', 3133303, 19177, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2360, 'Itapagipe', 3133402, 14024, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2365, 'Itapecerica', 3133501, 21450, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2377, 'Itapeva', 3133600, 13778, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2416, 'Itatiaiuçu', 3133709, 13945, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2424, 'Itaú de Minas', 3133758, 14614, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2429, 'Itaúna', 3133808, 104002, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2431, 'Itaverava', 3133907, 5742, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2432, 'Itinga', 3134004, 13928, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2444, 'Itueta', 3134103, 6249, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2445, 'Ituiutaba', 3134202, 107133, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2447, 'Itumirim', 3134301, 6906, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2451, 'Iturama', 3134400, 40493, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2452, 'Itutinga', 3134509, 4384, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2471, 'Jaboticatubas', 3134608, 21609, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2481, 'Jacinto', 3134707, 11064, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2485, 'Jacuí', 3134806, 7672, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2491, 'Jacutinga', 3134905, 27060, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2494, 'Jaguaraçu', 3135001, 3188, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2507, 'Jaíba', 3135050, 39884, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2511, 'Jampruca', 3135076, 4229, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2512, 'Janaúba', 3135100, 73814, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2521, 'Januária', 3135209, 67157, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2523, 'Japaraíba', 3135308, 4738, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2530, 'Japonvar', 3135357, 8411, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2565, 'Jeceaba', 3135407, 6522, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2566, 'Jenipapo de Minas', 3135456, 6022, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2568, 'Jequeri', 3135506, 12621, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2571, 'Jequitaí', 3135605, 6304, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2572, 'Jequitibá', 3135704, 6184, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2573, 'Jequitinhonha', 3135803, 24523, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2579, 'Jesuânia', 3135902, 5342, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2587, 'Joaíma', 3136009, 13988, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2588, 'Joanésia', 3136108, 4191, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2596, 'João Monlevade', 3136207, 84198, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2599, 'João Pinheiro', 3136306, 48906, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2601, 'Joaquim Felício', 3136405, 3847, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2610, 'Jordânia', 3136504, 10546, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2616, 'José Gonçalves de Minas', 3136520, 3935, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2617, 'José Raydan', 3136553, 4345, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2619, 'Josenópolis', 3136579, 3511, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3387, 'Nova União', 3136603, 6129, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2624, 'Juatuba', 3136652, 33730, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2634, 'Juiz de Fora', 3136702, 569588, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2651, 'Juramento', 3136801, 3782, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2658, 'Juruaia', 3136900, 11755, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2669, 'Juvenília', 3136959, 5945, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2673, 'Ladainha', 3137007, 14134, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2676, 'Lagamar', 3137106, 6576, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2688, 'Lagoa da Prata', 3137205, 54251, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2703, 'Lagoa dos Patos', 3137304, 3191, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2705, 'Lagoa Dourada', 3137403, 13186, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2706, 'Lagoa Formosa', 3137502, 19716, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2707, 'Lagoa Grande', 3137536, 9257, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2713, 'Lagoa Santa', 3137601, 82544, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2735, 'Lajinha', 3137700, 21577, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2737, 'Lambari', 3137809, 21066, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2739, 'Lamim', 3137908, 3201, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2745, 'Laranjal', 3138005, 5995, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2750, 'Lassance', 3138104, 7436, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2757, 'Lavras', 3138203, 111437, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2761, 'Leandro Ferreira', 3138302, 3273, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2764, 'Leme do Prado', 3138351, 4343, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2768, 'Leopoldina', 3138401, 52779, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2772, 'Liberdade', 3138500, 4715, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2776, 'Lima Duarte', 3138609, 17847, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2778, 'Limeira do Oeste', 3138625, 9290, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2797, 'Lontra', 3138658, 8958, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2814, 'Luisburgo', 3138674, 7281, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2815, 'Luislândia', 3138682, 6316, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2819, 'Luminárias', 3138708, 5756, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2824, 'Luz', 3138807, 18366, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2843, 'Machacalis', 3138906, 6534, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2846, 'Machado', 3139003, 38788, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2854, 'Madre de Deus de Minas', 3139102, 5378, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2872, 'Malacacheta', 3139201, 17635, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2882, 'Mamonas', 3139250, 6068, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2895, 'Manga', 3139300, 19109, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2898, 'Manhuaçu', 3139409, 98067, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2899, 'Manhumirim', 3139508, 20910, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2907, 'Mantena', 3139607, 27342, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2936, 'Maravilhas', 3139706, 7545, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2910, 'Mar de Espanha', 3139805, 13238, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2951, 'Maria da Fé', 3139904, 14577, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2954, 'Mariana', 3140001, 64929, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2961, 'Marilac', 3140100, 4325, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2969, 'Mário Campos', 3140159, 16855, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2972, 'Maripá de Minas', 3140209, 3600, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2975, 'Marliéria', 3140308, 4829, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2977, 'Marmelópolis', 3140407, 3328, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2980, 'Martinho Campos', 3140506, 14626, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2984, 'Martins Soares', 3140530, 8866, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (2997, 'Mata Verde', 3140555, 9602, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3002, 'Materlândia', 3140605, 3918, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3003, 'Mateus Leme', 3140704, 41371, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3005, 'Matias Barbosa', 3140803, 14590, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3006, 'Matias Cardoso', 3140852, 8871, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3012, 'Matipó', 3140902, 19173, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3018, 'Mato Verde', 3141009, 12183, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3022, 'Matozinhos', 3141108, 39753, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3027, 'Matutina', 3141207, 3917, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3037, 'Medeiros', 3141306, 4094, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3041, 'Medina', 3141405, 20421, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3045, 'Mendes Pimentel', 3141504, 5580, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3048, 'Mercês', 3141603, 10621, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3053, 'Mesquita', 3141702, 4934, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3071, 'Minas Novas', 3141801, 23514, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3072, 'Minduri', 3141900, 3808, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3077, 'Mirabela', 3142007, 14110, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3083, 'Miradouro', 3142106, 8899, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3085, 'Miraí', 3142205, 13920, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3100, 'Miravânia', 3142254, 3955, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3108, 'Moeda', 3142304, 5340, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3109, 'Moema', 3142403, 7843, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3124, 'Monjolos', 3142502, 2178, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3127, 'Monsenhor Paulo', 3142601, 8579, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3130, 'Montalvânia', 3142700, 13982, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3137, 'Monte Alegre de Minas', 3142809, 20748, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3144, 'Monte Azul', 3142908, 20421, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3146, 'Monte Belo', 3143005, 13353, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3149, 'Monte Carmelo', 3143104, 49637, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3154, 'Monte Formoso', 3143153, 4425, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3159, 'Monte Santo de Minas', 3143203, 21288, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3167, 'Montes Claros', 3143302, 440700, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3161, 'Monte Sião', 3143401, 25271, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3169, 'Montezuma', 3143450, 6925, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3173, 'Morada Nova de Minas', 3143500, 9462, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3188, 'Morro da Garça', 3143609, 2414, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3191, 'Morro do Pilar', 3143708, 3149, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3218, 'Munhoz', 3143807, 7997, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3224, 'Muriaé', 3143906, 108716, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3232, 'Mutum', 3144003, 28824, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3234, 'Muzambinho', 3144102, 22708, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3235, 'Nacip Raydan', 3144201, 2365, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3237, 'Nanuque', 3144300, 34989, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3239, 'Naque', 3144359, 6445, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3242, 'Natalândia', 3144375, 3656, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3243, 'Natércia', 3144409, 4810, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3255, 'Nazareno', 3144508, 8424, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3260, 'Nepomuceno', 3144607, 25741, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3269, 'Ninheira', 3144656, 11011, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3301, 'Nova Belém', 3144672, 3098, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3316, 'Nova Era', 3144706, 17818, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3342, 'Nova Lima', 3144805, 122683, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3348, 'Nova Módica', 3144904, 3722, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3364, 'Nova Ponte', 3145000, 15321, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3365, 'Nova Porteirinha', 3145059, 6714, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3370, 'Nova Resende', 3145109, 16981, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3380, 'Nova Serrana', 3145208, 116570, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3401, 'Novo Cruzeiro', 3145307, 27094, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3416, 'Novo Oriente de Minas', 3145356, 10506, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3427, 'Novorizonte', 3145372, 4594, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3435, 'Olaria', 3145406, 1985, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3444, 'Olhos-d''Água', 3145455, 5539, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3446, 'Olímpio Noronha', 3145505, 2621, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3451, 'Oliveira', 3145604, 40599, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3454, 'Oliveira Fortes', 3145703, 2054, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3456, 'Onça de Pitangui', 3145802, 3021, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3458, 'Oratórios', 3145851, 5127, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3462, 'Orizânia', 3145877, 8893, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3482, 'Ouro Branco', 3145901, 40853, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3485, 'Ouro Fino', 3146008, 33340, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3486, 'Ouro Preto', 3146107, 78210, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3492, 'Ouro Verde de Minas', 3146206, 5837, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3507, 'Padre Carvalho', 3146255, 5007, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3509, 'Padre Paraíso', 3146305, 17394, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3515, 'Paineiras', 3146404, 4235, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3517, 'Pains', 3146503, 8364, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3511, 'Pai Pedro', 3146552, 5599, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3518, 'Paiva', 3146602, 1491, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3526, 'Palma', 3146701, 5658, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3555, 'Palmópolis', 3146750, 6313, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3564, 'Papagaios', 3146909, 14197, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3569, 'Paracatu', 3147006, 99578, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3567, 'Pará de Minas', 3147105, 103611, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3572, 'Paraguaçu', 3147204, 22541, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3585, 'Paraisópolis', 3147303, 21143, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3603, 'Paraopeba', 3147402, 24993, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3632, 'Passabém', 3147501, 1601, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3628, 'Passa Quatro', 3147600, 15852, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3630, 'Passa Tempo', 3147709, 8735, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3631, 'Passa Vinte', 3147808, 2320, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3642, 'Passos', 3147907, 117349, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3645, 'Patis', 3147956, 4789, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3649, 'Patos de Minas', 3148004, 170404, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3651, 'Patrocínio', 3148103, 94834, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3652, 'Patrocínio do Muriaé', 3148202, 5772, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3663, 'Paula Cândido', 3148301, 8730, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3672, 'Paulistas', 3148400, 4377, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3680, 'Pavão', 3148509, 8119, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3685, 'Peçanha', 3148608, 17882, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3688, 'Pedra Azul', 3148707, 25088, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3690, 'Pedra Bonita', 3148756, 7638, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3694, 'Pedra do Anta', 3148806, 3360, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3695, 'Pedra do Indaiá', 3148905, 4262, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3696, 'Pedra Dourada', 3149002, 2948, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3702, 'Pedralva', 3149101, 10860, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3707, 'Pedras de Maria da Cruz', 3149150, 10584, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3714, 'Pedrinópolis', 3149200, 3392, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3724, 'Pedro Leopoldo', 3149309, 65424, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3727, 'Pedro Teixeira', 3149408, 1859, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3741, 'Pequeri', 3149507, 3472, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3742, 'Pequi', 3149606, 4271, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3744, 'Perdigão', 3149705, 13301, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3745, 'Perdizes', 3149804, 18145, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3746, 'Perdões', 3149903, 22154, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3751, 'Periquito', 3149952, 6602, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3759, 'Pescador', 3150000, 3532, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3771, 'Piau', 3150109, 2853, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3777, 'Piedade de Caratinga', 3150158, 9046, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3778, 'Piedade de Ponte Nova', 3150208, 4052, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3779, 'Piedade do Rio Grande', 3150307, 4691, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3780, 'Piedade dos Gerais', 3150406, 5222, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3790, 'Pimenta', 3150505, 8839, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3802, 'Pingo-d''Água', 3150539, 4882, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3821, 'Pintópolis', 3150570, 7225, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3829, 'Piracema', 3150604, 6924, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3836, 'Pirajuba', 3150703, 5864, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3839, 'Piranga', 3150802, 17356, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3841, 'Piranguçu', 3150901, 6366, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3842, 'Piranguinho', 3151008, 9581, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3846, 'Pirapetinga', 3151107, 11498, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3848, 'Pirapora', 3151206, 57873, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3857, 'Piraúba', 3151305, 12052, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3868, 'Pitangui', 3151404, 27929, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3872, 'Piumhi', 3151503, 38257, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3884, 'Planura', 3151602, 11579, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3895, 'Poço Fundo', 3151701, 16856, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3900, 'Poços de Caldas', 3151800, 173100, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3901, 'Pocrane', 3151909, 8409, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3908, 'Pompéu', 3152006, 32570, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3924, 'Ponte Nova', 3152105, 59703, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3930, 'Ponto Chique', 3152131, 3788, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3931, 'Ponto dos Volantes', 3152170, 11041, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3943, 'Porteirinha', 3152204, 38714, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3965, 'Porto Firme', 3152303, 10854, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3984, 'Poté', 3152402, 13553, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3990, 'Pouso Alegre', 3152501, 163439, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3991, 'Pouso Alto', 3152600, 6801, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4000, 'Prados', 3152709, 9409, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4006, 'Prata', 3152808, 29903, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4010, 'Pratápolis', 3152907, 8518, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4011, 'Pratinha', 3153004, 3709, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4014, 'Presidente Bernardes', 3153103, 4814, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4024, 'Presidente Juscelino', 3153202, 3450, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4027, 'Presidente Kubitschek', 3153301, 3169, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4032, 'Presidente Olegário', 3153400, 19205, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (156, 'Alto Jequitibá', 3153509, 8615, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4051, 'Prudente de Morais', 3153608, 12157, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4059, 'Quartel Geral', 3153707, 3227, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4076, 'Queluzito', 3153806, 1792, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4107, 'Raposos', 3153905, 16854, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4108, 'Raul Soares', 3154002, 23866, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4112, 'Recreio', 3154101, 11426, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4119, 'Reduto', 3154150, 8317, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4130, 'Resende Costa', 3154200, 11567, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4134, 'Resplendor', 3154309, 17646, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4135, 'Ressaquinha', 3154408, 4638, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4147, 'Riachinho', 3154457, 6775, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4154, 'Riacho dos Machados', 3154507, 8831, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4172, 'Ribeirão das Neves', 3154606, 348996, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4180, 'Ribeirão Vermelho', 3154705, 4233, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4187, 'Rio Acima', 3154804, 10772, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4198, 'Rio Casca', 3154903, 12785, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4216, 'Rio Doce', 3155009, 2547, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4214, 'Rio do Prado', 3155108, 4622, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4220, 'Rio Espera', 3155207, 5417, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4227, 'Rio Manso', 3155306, 5765, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4232, 'Rio Novo', 3155405, 8678, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4234, 'Rio Paranaíba', 3155504, 15443, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4236, 'Rio Pardo de Minas', 3155603, 29083, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4237, 'Rio Piracicaba', 3155702, 15069, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4238, 'Rio Pomba', 3155801, 17912, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4239, 'Rio Preto', 3155900, 5230, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4248, 'Rio Vermelho', 3156007, 12725, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4252, 'Ritápolis', 3156106, 5128, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4256, 'Rochedo de Minas', 3156205, 2384, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4259, 'Rodeiro', 3156304, 9267, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4267, 'Romaria', 3156403, 3421, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4280, 'Rosário da Limeira', 3156452, 4954, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4287, 'Rubelita', 3156502, 5354, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4290, 'Rubim', 3156601, 10628, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4296, 'Sabará', 3156700, 134850, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4299, 'Sabinópolis', 3156809, 14240, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4301, 'Sacramento', 3156908, 28251, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4316, 'Salinas', 3157005, 41826, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4325, 'Salto da Divisa', 3157104, 6091, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4348, 'Santa Bárbara', 3157203, 32068, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4351, 'Santa Bárbara do Leste', 3157252, 8831, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4352, 'Santa Bárbara do Monte Verde', 3157278, 3236, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4355, 'Santa Bárbara do Tugúrio', 3157302, 4228, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4376, 'Santa Cruz de Minas', 3157336, 8357, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4378, 'Santa Cruz de Salinas', 3157377, 3896, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4381, 'Santa Cruz do Escalvado', 3157401, 4714, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4387, 'Santa Efigênia de Minas', 3157500, 4011, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4391, 'Santa Fé de Minas', 3157609, 3507, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4403, 'Santa Helena de Minas', 3157658, 6054, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4414, 'Santa Juliana', 3157708, 17058, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4422, 'Santa Luzia', 3157807, 231473, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4428, 'Santa Margarida', 3157906, 17071, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4436, 'Santa Maria de Itabira', 3158003, 10721, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4442, 'Santa Maria do Salto', 3158102, 4752, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4443, 'Santa Maria do Suaçuí', 3158201, 12741, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4499, 'Santana da Vargem', 3158300, 6731, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4500, 'Santana de Cataguases', 3158409, 3543, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4503, 'Santana de Pirapama', 3158508, 6982, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4507, 'Santana do Deserto', 3158607, 3811, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4508, 'Santana do Garambéu', 3158706, 2167, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4511, 'Santana do Jacaré', 3158805, 4228, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4513, 'Santana do Manhuaçu', 3158904, 9290, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4517, 'Santana do Paraíso', 3158953, 49978, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4519, 'Santana do Riacho', 3159001, 5724, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4523, 'Santana dos Montes', 3159100, 3474, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4453, 'Santa Rita de Caldas', 3159209, 8537, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4456, 'Santa Rita de Jacutinga', 3159308, 4816, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4457, 'Santa Rita de Minas', 3159357, 6984, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4455, 'Santa Rita de Ibitipoca', 3159407, 3318, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4459, 'Santa Rita do Itueto', 3159506, 5994, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4463, 'Santa Rita do Sapucaí', 3159605, 42703, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4468, 'Santa Rosa da Serra', 3159704, 3497, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4492, 'Santa Vitória', 3159803, 22073, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4550, 'Santo Antônio do Amparo', 3159902, 17664, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4552, 'Santo Antônio do Aventureiro', 3160009, 3910, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4555, 'Santo Antônio do Grama', 3160108, 4362, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4557, 'Santo Antônio do Itambé', 3160207, 3960, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4558, 'Santo Antônio do Jacinto', 3160306, 10254, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4561, 'Santo Antônio do Monte', 3160405, 28549, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4566, 'Santo Antônio do Retiro', 3160454, 6715, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4567, 'Santo Antônio do Rio Abaixo', 3160504, 1858, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4577, 'Santo Hipólito', 3160603, 2667, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4582, 'Santos Dumont', 3160702, 43054, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4589, 'São Bento Abade', 3160801, 4855, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4602, 'São Brás do Suaçuí', 3160900, 4189, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4618, 'São Domingos das Dores', 3160959, 5808, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4625, 'São Domingos do Prata', 3161007, 17794, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4631, 'São Félix de Minas', 3161056, 3237, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4640, 'São Francisco', 3161106, 54208, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4647, 'São Francisco de Paula', 3161205, 6269, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4649, 'São Francisco de Sales', 3161304, 5859, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4652, 'São Francisco do Glória', 3161403, 4831, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4664, 'São Geraldo', 3161502, 10531, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4665, 'São Geraldo da Piedade', 3161601, 3145, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4667, 'São Geraldo do Baixio', 3161650, 3142, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4669, 'São Gonçalo do Abaeté', 3161700, 7510, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4673, 'São Gonçalo do Pará', 3161809, 12353, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4675, 'São Gonçalo do Rio Abaixo', 3161908, 12590, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4677, 'São Gonçalo do Sapucaí', 3162005, 24513, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4679, 'São Gotardo', 3162104, 44364, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4686, 'São João Batista do Glória', 3162203, 8003, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4692, 'São João da Lagoa', 3162252, 4973, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4693, 'São João da Mata', 3162302, 3023, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4696, 'São João da Ponte', 3162401, 24128, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4702, 'São João das Missões', 3162450, 13623, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4706, 'São João del Rei', 3162500, 94852, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4715, 'São João do Manhuaçu', 3162559, 11735, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4716, 'São João do Manteninha', 3162575, 5490, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4718, 'São João do Oriente', 3162609, 7061, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4719, 'São João do Pacuí', 3162658, 4047, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4720, 'São João do Paraíso', 3162708, 24802, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4732, 'São João Evangelista', 3162807, 15609, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4733, 'São João Nepomuceno', 3162906, 26577, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4736, 'São Joaquim de Bicas', 3162922, 37509, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4743, 'São José da Barra', 3162948, 8203, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4749, 'São José da Lapa', 3162955, 28445, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4750, 'São José da Safira', 3163003, 3837, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4752, 'São José da Varginha', 3163102, 4719, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4763, 'São José do Alegre', 3163201, 4261, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4772, 'São José do Divino', 3163300, 3465, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4775, 'São José do Goiabal', 3163409, 5472, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4780, 'São José do Jacuri', 3163508, 6267, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4781, 'São José do Mantimento', 3163607, 2854, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4804, 'São Lourenço', 3163706, 47071, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4839, 'São Miguel do Anta', 3163805, 6392, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4864, 'São Pedro da União', 3163904, 4968, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4876, 'São Pedro dos Ferros', 3164001, 7074, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4872, 'São Pedro do Suaçuí', 3164100, 5121, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4882, 'São Romão', 3164209, 10570, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4884, 'São Roque de Minas', 3164308, 7397, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4890, 'São Sebastião da Bela Vista', 3164407, 6857, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4893, 'São Sebastião da Vargem Alegre', 3164431, 3257, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4896, 'São Sebastião do Anta', 3164472, 6442, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4898, 'São Sebastião do Maranhão', 3164506, 10194, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4899, 'São Sebastião do Oeste', 3164605, 9689, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4900, 'São Sebastião do Paraíso', 3164704, 75593, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4902, 'São Sebastião do Rio Preto', 3164803, 1211, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4903, 'São Sebastião do Rio Verde', 3164902, 2396, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4910, 'São Tiago', 3165008, 11598, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4911, 'São Tomás de Aquino', 3165107, 6822, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4914, 'São Tomé das Letras', 3165206, 7124, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4922, 'São Vicente de Minas', 3165305, 6922, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4935, 'Sapucaí-Mirim', 3165404, 6477, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4940, 'Sardoá', 3165503, 5117, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4942, 'Sarzedo', 3165537, 40585, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5040, 'Setubinha', 3165552, 9940, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4962, 'Sem-Peixe', 3165560, 2400, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4965, 'Senador Amaral', 3165578, 6572, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4967, 'Senador Cortes', 3165602, 2349, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4969, 'Senador Firmino', 3165701, 8007, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4972, 'Senador José Bento', 3165800, 2161, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4975, 'Senador Modestino Gonçalves', 3165909, 3979, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4982, 'Senhora de Oliveira', 3166006, 5569, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4983, 'Senhora do Porto', 3166105, 3046, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4984, 'Senhora dos Remédios', 3166204, 10673, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4988, 'Sericita', 3166303, 7568, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4991, 'Seritinga', 3166402, 1869, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (4996, 'Serra Azul de Minas', 3166501, 3788, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5000, 'Serra da Saudade', 3166600, 857, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5006, 'Serra dos Aimorés', 3166709, 6786, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5005, 'Serra do Salitre', 3166808, 12359, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5016, 'Serrania', 3166907, 7820, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5019, 'Serranópolis de Minas', 3166956, 4498, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5021, 'Serranos', 3167004, 2037, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5027, 'Serro', 3167103, 22695, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5038, 'Sete Lagoas', 3167202, 239833, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5051, 'Silveirânia', 3167301, 2408, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5054, 'Silvianópolis', 3167400, 6359, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5056, 'Simão Pereira', 3167509, 3108, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5060, 'Simonésia', 3167608, 20518, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5077, 'Sobrália', 3167707, 5107, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5083, 'Soledade de Minas', 3167806, 5733, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5118, 'Tabuleiro', 3167905, 4095, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5130, 'Taiobeiras', 3168002, 34675, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5151, 'Taparuba', 3168051, 3523, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5160, 'Tapira', 3168101, 4217, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5161, 'Tapiraí', 3168200, 1690, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5167, 'Taquaraçu de Minas', 3168309, 4399, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5183, 'Tarumirim', 3168408, 15134, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5194, 'Teixeiras', 3168507, 12745, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5207, 'Teófilo Otoni', 3168606, 143115, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5245, 'Timóteo', 3168705, 84253, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5247, 'Tiradentes', 3168804, 8102, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5249, 'Tiros', 3168903, 8287, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5253, 'Tocantins', 3169000, 16631, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5254, 'Tocos do Moji', 3169059, 3890, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5255, 'Toledo', 3169109, 7705, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5259, 'Tombos', 3169208, 8609, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5284, 'Três Corações', 3169307, 78492, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5290, 'Três Marias', 3169356, 30040, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5293, 'Três Pontas', 3169406, 57325, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5316, 'Tumiritinga', 3169505, 5937, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5323, 'Tupaciguara', 3169604, 26679, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5338, 'Turmalina', 3169703, 20882, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5345, 'Turvolândia', 3169802, 5114, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5349, 'Ubá', 3169901, 107613, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5350, 'Ubaí', 3170008, 11993, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5354, 'Ubaporanga', 3170057, 13543, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5358, 'Uberaba', 3170107, 359275, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5359, 'Uberlândia', 3170206, 768339, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5373, 'Umburatiba', 3170305, 2743, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5378, 'Unaí', 3170404, 91884, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5382, 'União de Minas', 3170438, 3789, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5397, 'Uruana de Minas', 3170479, 3369, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5401, 'Urucânia', 3170503, 10921, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5405, 'Urucuia', 3170529, 18727, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5434, 'Vargem Alegre', 3170578, 5768, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5436, 'Vargem Bonita', 3170602, 2208, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5439, 'Vargem Grande do Rio Pardo', 3170651, 4721, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5442, 'Varginha', 3170701, 144503, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5444, 'Varjão de Minas', 3170750, 7363, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5451, 'Várzea da Palma', 3170800, 34475, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5459, 'Varzelândia', 3170909, 19206, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5461, 'Vazante', 3171006, 20483, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5476, 'Verdelândia', 3171030, 7706, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5479, 'Veredinha', 3171071, 5223, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5480, 'Veríssimo', 3171105, 3476, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5481, 'Vermelho Novo', 3171154, 5062, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5484, 'Vespasiano', 3171204, 140004, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5495, 'Viçosa', 3171303, 79797, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5502, 'Vieiras', 3171402, 3781, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (3004, 'Mathias Lobato', 3171501, 3037, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5522, 'Virgem da Lapa', 3171600, 11686, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5523, 'Virgínia', 3171709, 9184, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5524, 'Virginópolis', 3171808, 10503, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5525, 'Virgolândia', 3171907, 4416, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5527, 'Visconde do Rio Branco', 3172004, 40809, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5545, 'Volta Grande', 3172103, 4411, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (5553, 'Wenceslau Braz', 3172202, 2368, 0, 17, NULL);
INSERT INTO public.geo_municipios VALUES (39, 'Afonso Cláudio', 3200102, 32479, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (80, 'Águia Branca', 3200136, 10183, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (57, 'Água Doce do Norte', 3200169, 12610, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (104, 'Alegre', 3200201, 30693, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (113, 'Alfredo Chaves', 3200300, 14376, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (166, 'Alto Rio Novo', 3200359, 7772, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (227, 'Anchieta', 3200409, 33397, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (278, 'Apiacá', 3200508, 7438, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (307, 'Aracruz', 3200607, 104304, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (425, 'Atílio Vivácqua', 3200706, 11078, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (463, 'Baixo Guandu', 3200805, 32930, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (516, 'Barra de São Francisco', 3200904, 45574, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (635, 'Boa Esperança', 3201001, 14029, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (691, 'Bom Jesus do Norte', 3201100, 10867, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (766, 'Brejetuba', 3201159, 13800, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (860, 'Cachoeiro de Itapemirim', 3201209, 198367, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (1116, 'Cariacica', 3201308, 376914, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (1178, 'Castelo', 3201407, 39747, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (1305, 'Colatina', 3201506, 130043, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (1330, 'Conceição da Barra', 3201605, 28891, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (1340, 'Conceição do Castelo', 3201704, 12475, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (1575, 'Divino de São Lourenço', 3201803, 5391, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (1609, 'Domingos Martins', 3201902, 38498, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (1618, 'Dores do Rio Preto', 3202009, 6919, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (1644, 'Ecoporanga', 3202108, 22554, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (1874, 'Fundão', 3202207, 18941, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (1951, 'Governador Lindenberg', 3202256, 11501, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (1978, 'Guaçuí', 3202306, 31528, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (2023, 'Guarapari', 3202405, 137659, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (2088, 'Ibatiba', 3202454, 27765, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (2111, 'Ibiraçu', 3202504, 12350, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (2124, 'Ibitirama', 3202553, 10119, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (2138, 'Iconha', 3202603, 12801, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (2281, 'Irupi', 3202652, 14793, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (2310, 'Itaguaçu', 3202702, 14004, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (2370, 'Itapemirim', 3202801, 44621, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (2408, 'Itarana', 3202900, 10997, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (2455, 'Iúna', 3203007, 30626, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (2497, 'Jaguaré', 3203056, 31858, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (2577, 'Jerônimo Monteiro', 3203106, 12112, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (2597, 'João Neiva', 3203130, 14203, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (2743, 'Laranja da Terra', 3203163, 11622, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (2788, 'Linhares', 3203205, 185621, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (2908, 'Mantenópolis', 3203304, 13090, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (2931, 'Marataízes', 3203320, 46461, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (2947, 'Marechal Floriano', 3203346, 19159, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (2962, 'Marilândia', 3203353, 13150, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (3067, 'Mimoso do Sul', 3203403, 25011, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (3131, 'Montanha', 3203502, 19891, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (3209, 'Mucurici', 3203601, 5667, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (3221, 'Muniz Freire', 3203700, 18806, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (3223, 'Muqui', 3203809, 14160, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (3388, 'Nova Venécia', 3203908, 52531, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (3559, 'Pancas', 3204005, 18914, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (3718, 'Pedro Canário', 3204054, 21803, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (3818, 'Pinheiros', 3204104, 24861, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (3871, 'Piúma', 3204203, 24176, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (3929, 'Ponto Belo', 3204252, 6640, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (4025, 'Presidente Kennedy', 3204302, 15050, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (4189, 'Rio Bananal', 3204351, 20467, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (4233, 'Rio Novo do Sul', 3204401, 11471, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (4415, 'Santa Leopoldina', 3204500, 13950, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (4437, 'Santa Maria de Jetibá', 3204559, 45975, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (4478, 'Santa Teresa', 3204609, 23977, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (4624, 'São Domingos do Norte', 3204658, 9089, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (4662, 'São Gabriel da Palha', 3204708, 34313, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (4768, 'São José do Calçado', 3204807, 11451, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (4828, 'São Mateus', 3204906, 135450, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (4885, 'São Roque do Canaã', 3204955, 11222, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (4993, 'Serra', 3205002, 586901, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (5088, 'Sooretama', 3205010, 28876, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (5435, 'Vargem Alta', 3205036, 20413, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (5463, 'Venda Nova do Imigrante', 3205069, 25630, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (5488, 'Viana', 3205101, 79611, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (5514, 'Vila Pavão', 3205150, 9340, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (5517, 'Vila Valério', 3205176, 14289, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (5518, 'Vila Velha', 3205200, 510512, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (5535, 'Vitória', 3205309, 343935, 0, 18, NULL);
INSERT INTO public.geo_municipios VALUES (244, 'Angra dos Reis', 3300100, 179152, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (277, 'Aperibé', 3300159, 11429, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (351, 'Araruama', 3300209, 137922, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (367, 'Areal', 3300225, 12213, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (386, 'Armação dos Búzios', 3300233, 44365, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (393, 'Arraial do Cabo', 3300258, 32835, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (528, 'Barra do Piraí', 3300308, 98508, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (537, 'Barra Mansa', 3300407, 181675, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (589, 'Belford Roxo', 3300456, 518442, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (673, 'Bom Jardim', 3300506, 29769, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (690, 'Bom Jesus do Itabapoana', 3300605, 37178, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (831, 'Cabo Frio', 3300704, 236772, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (856, 'Cachoeiras de Macacu', 3300803, 59873, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (932, 'Cambuci', 3300902, 15060, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (1100, 'Carapebus', 3300936, 14331, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (1325, 'Comendador Levy Gasparian', 3300951, 9050, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (995, 'Campos dos Goytacazes', 3301009, 519378, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (1044, 'Cantagalo', 3301108, 20023, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (1112, 'Cardoso Moreira', 3301157, 13418, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (1131, 'Carmo', 3301207, 17741, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (1168, 'Casimiro de Abreu', 3301306, 48672, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (1336, 'Conceição de Macabu', 3301405, 21771, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (1384, 'Cordeiro', 3301504, 21422, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (1636, 'Duas Barras', 3301603, 11356, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (1641, 'Duque de Caxias', 3301702, 866167, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (1672, 'Engenheiro Paulo de Frontin', 3301801, 12804, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (1997, 'Guapimirim', 3301850, 54316, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (2157, 'Iguaba Grande', 3301876, 29681, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (2297, 'Itaboraí', 3301900, 240169, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (2312, 'Itaguaí', 3302007, 124040, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (2336, 'Italva', 3302056, 14510, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (2358, 'Itaocara', 3302106, 23646, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (2372, 'Itaperuna', 3302205, 107322, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (2415, 'Itatiaia', 3302254, 32721, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (2526, 'Japeri', 3302270, 102182, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (2723, 'Laje do Muriaé', 3302304, 7582, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (2829, 'Macaé', 3302403, 264583, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (2849, 'Macuco', 3302452, 5603, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (2862, 'Magé', 3302502, 244166, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (2896, 'Mangaratiba', 3302601, 43677, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (2960, 'Maricá', 3302700, 212703, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (3044, 'Mendes', 3302809, 18048, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (3052, 'Mesquita', 3302858, 178780, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (3059, 'Miguel Pereira', 3302908, 28151, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (3079, 'Miracema', 3303005, 28418, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (3244, 'Natividade', 3303104, 15552, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (3267, 'Nilópolis', 3303203, 155478, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (3274, 'Niterói', 3303302, 516820, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (3326, 'Nova Friburgo', 3303401, 203460, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (3333, 'Nova Iguaçu', 3303500, 843367, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (3568, 'Paracambi', 3303609, 43451, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (3575, 'Paraíba do Sul', 3303708, 44485, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (3607, 'Paraty', 3303807, 47694, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (3655, 'Paty do Alferes', 3303856, 31382, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (3766, 'Petrópolis', 3303906, 294954, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (3813, 'Pinheiral', 3303955, 25102, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (3832, 'Piraí', 3304003, 29072, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (3937, 'Porciúncula', 3304102, 17833, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (3972, 'Porto Real', 3304110, 21101, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4064, 'Quatis', 3304128, 14168, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4073, 'Queimados', 3304144, 149155, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4087, 'Quissamã', 3304151, 23149, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4129, 'Resende', 3304201, 137739, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4191, 'Rio Bonito', 3304300, 59147, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4199, 'Rio Claro', 3304409, 17951, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4204, 'Rio das Flores', 3304508, 9269, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4205, 'Rio das Ostras', 3304524, 168626, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4208, 'Rio de Janeiro', 3304557, 6731133, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4445, 'Santa Maria Madalena', 3304607, 10580, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4548, 'Santo Antônio de Pádua', 3304706, 43703, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4646, 'São Francisco de Itabapoana', 3304755, 47411, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4638, 'São Fidélis', 3304805, 41220, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4668, 'São Gonçalo', 3304904, 959977, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4688, 'São João da Barra', 3305000, 38756, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4704, 'São João de Meriti', 3305109, 466487, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4762, 'São José de Ubá', 3305133, 7328, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4793, 'São José do Vale do Rio Preto', 3305158, 22775, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4861, 'São Pedro da Aldeia', 3305208, 110735, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4895, 'São Sebastião do Alto', 3305307, 7990, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4932, 'Sapucaia', 3305406, 18292, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4936, 'Saquarema', 3305505, 95355, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (4992, 'Seropédica', 3305554, 84821, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (5047, 'Silva Jardim', 3305604, 22029, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (5103, 'Sumidouro', 3305703, 15695, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (5145, 'Tanguá', 3305752, 32868, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (5213, 'Teresópolis', 3305802, 176772, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (5275, 'Trajano de Moraes', 3305901, 10654, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (5295, 'Três Rios', 3306008, 82329, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (5422, 'Valença', 3306107, 71442, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (5446, 'Varre-Sai', 3306156, 10565, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (5460, 'Vassouras', 3306206, 35908, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (5546, 'Volta Redonda', 3306305, 280006, 0, 19, NULL);
INSERT INTO public.geo_municipios VALUES (32, 'Adamantina', 3500105, 35701, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (34, 'Adolfo', 3500204, 4529, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (64, 'Aguaí', 3500303, 32884, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (67, 'Águas da Prata', 3500402, 7457, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (69, 'Águas de Lindóia', 3500501, 18277, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (70, 'Águas de Santa Bárbara', 3500550, 7508, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (71, 'Águas de São Pedro', 3500600, 2933, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (78, 'Agudos', 3500709, 39084, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (95, 'Alambari', 3500758, 6411, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (114, 'Alfredo Marcondes', 3500808, 4591, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (134, 'Altair', 3500907, 3456, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (141, 'Altinópolis', 3501004, 17234, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (142, 'Alto Alegre', 3501103, 3866, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (171, 'Alumínio', 3501152, 17621, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (174, 'Álvares Florence', 3501202, 3980, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (175, 'Álvares Machado', 3501301, 28508, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (176, 'Álvaro de Carvalho', 3501400, 4906, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (177, 'Alvinlândia', 3501509, 2915, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (200, 'Americana', 3501608, 248392, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (202, 'Américo Brasiliense', 3501707, 33663, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (203, 'Américo de Campos', 3501806, 5986, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (207, 'Amparo', 3501905, 69859, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (217, 'Analândia', 3502002, 4703, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (232, 'Andradina', 3502101, 61761, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (235, 'Angatuba', 3502200, 24628, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (248, 'Anhembi', 3502309, 5767, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (249, 'Anhumas', 3502408, 4126, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (271, 'Aparecida', 3502507, 33067, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (276, 'Aparecida d''Oeste', 3502606, 4101, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (280, 'Apiaí', 3502705, 24831, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (297, 'Araçariguama', 3502754, 22448, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (301, 'Araçatuba', 3502804, 208987, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (306, 'Araçoiaba da Serra', 3502903, 33989, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (328, 'Aramina', 3503000, 5543, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (329, 'Arandu', 3503109, 7099, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (331, 'Arapeí', 3503158, 2350, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (344, 'Araraquara', 3503208, 254508, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (345, 'Araras', 3503307, 136113, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (363, 'Arco-Íris', 3503356, 2092, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (368, 'Arealva', 3503406, 8299, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (374, 'Areias', 3503505, 3614, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (375, 'Areiópolis', 3503604, 10229, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (384, 'Ariranha', 3503703, 7592, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (402, 'Artur Nogueira', 3503802, 53686, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (404, 'Arujá', 3503901, 90644, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (408, 'Aspásia', 3503950, 1876, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (411, 'Assis', 3504008, 105051, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (424, 'Atibaia', 3504107, 168162, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (432, 'Auriflama', 3504206, 13841, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (439, 'Avaí', 3504305, 4489, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (440, 'Avanhandava', 3504404, 11435, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (441, 'Avaré', 3504503, 96764, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (452, 'Bady Bassitt', 3504602, 29738, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (464, 'Balbinos', 3504701, 3975, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (475, 'Bálsamo', 3504800, 9946, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (479, 'Bananal', 3504909, 10089, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (490, 'Barão de Antonina', 3505005, 3644, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (501, 'Barbosa', 3505104, 5598, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (506, 'Bariri', 3505203, 32406, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (508, 'Barra Bonita', 3505302, 35102, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (520, 'Barra do Chapéu', 3505351, 5252, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (533, 'Barra do Turvo', 3505401, 6868, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (548, 'Barretos', 3505500, 127276, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (549, 'Barrinha', 3505609, 33414, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (560, 'Barueri', 3505708, 336015, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (561, 'Bastos', 3505807, 21968, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (565, 'Batatais', 3505906, 59999, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (568, 'Bauru', 3506003, 394028, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (570, 'Bebedouro', 3506102, 78298, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (606, 'Bento de Abreu', 3506201, 2638, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (613, 'Bernardino de Campos', 3506300, 11906, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (616, 'Bertioga', 3506359, 67941, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (627, 'Bilac', 3506409, 7473, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (629, 'Birigui', 3506508, 123655, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (630, 'Biritiba Mirim', 3506607, 30599, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (639, 'Boa Esperança do Sul', 3506706, 13093, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (659, 'Bocaina', 3506805, 11492, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (667, 'Bofete', 3506904, 10735, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (668, 'Boituva', 3507001, 64240, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (696, 'Bom Jesus dos Perdões', 3507100, 22648, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (707, 'Bom Sucesso de Itararé', 3507159, 3609, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (728, 'Borá', 3507209, 935, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (729, 'Boracéia', 3507308, 4852, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (732, 'Borborema', 3507407, 14396, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (734, 'Borebi', 3507456, 2814, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (738, 'Botucatu', 3507506, 151600, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (747, 'Bragança Paulista', 3507605, 186631, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (761, 'Braúna', 3507704, 5487, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (771, 'Brejo Alegre', 3507753, 2605, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (786, 'Brodowski', 3507803, 26446, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (787, 'Brotas', 3507902, 24571, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (801, 'Buri', 3508009, 20783, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (802, 'Buritama', 3508108, 17712, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (816, 'Buritizal', 3508207, 4467, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (833, 'Cabrália Paulista', 3508306, 4358, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (834, 'Cabreúva', 3508405, 48815, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (837, 'Caçapava', 3508504, 100422, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (855, 'Cachoeira Paulista', 3508603, 32579, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (867, 'Caconde', 3508702, 17192, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (879, 'Cafelândia', 3508801, 16908, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (881, 'Caiabu', 3508900, 3715, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (891, 'Caieiras', 3509007, 98810, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (893, 'Caiuá', 3509106, 5612, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (894, 'Cajamar', 3509205, 99249, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (897, 'Cajati', 3509254, 29267, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (901, 'Cajobi', 3509304, 9191, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (905, 'Cajuru', 3509403, 24247, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (947, 'Campina do Monte Alegre', 3509452, 6101, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (954, 'Campinas', 3509502, 1189761, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (981, 'Campo Limpo Paulista', 3509601, 79890, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (994, 'Campos do Jordão', 3509700, 47932, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (999, 'Campos Novos Paulista', 3509809, 5013, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1007, 'Cananéia', 3509908, 12493, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1013, 'Canas', 3509957, 5084, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1025, 'Cândido Mota', 3510005, 30144, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1026, 'Cândido Rodrigues', 3510104, 2966, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1038, 'Canitar', 3510153, 6647, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1054, 'Capão Bonito', 3510203, 47415, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1063, 'Capela do Alto', 3510302, 23939, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1083, 'Capivari', 3510401, 51415, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1093, 'Caraguatatuba', 3510500, 143291, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1101, 'Carapicuíba', 3510609, 398772, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1111, 'Cardoso', 3510708, 11462, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1159, 'Casa Branca', 3510807, 28773, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1172, 'Cássia dos Coqueiros', 3510906, 2866, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1180, 'Castilho', 3511003, 20545, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1185, 'Catanduva', 3511102, 119368, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1192, 'Catiguá', 3511201, 7097, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1213, 'Cedral', 3511300, 13454, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1230, 'Cerqueira César', 3511409, 22329, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1231, 'Cerquilho', 3511508, 46547, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1240, 'Cesário Lange', 3511607, 19813, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1259, 'Charqueada', 3511706, 15827, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1287, 'Clementina', 3511904, 7082, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1307, 'Colina', 3512001, 18914, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1314, 'Colômbia', 3512100, 6822, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1349, 'Conchal', 3512209, 29220, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1350, 'Conchas', 3512308, 15314, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1385, 'Cordeirópolis', 3512407, 25390, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1397, 'Coroados', 3512506, 5509, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1409, 'Coronel Macedo', 3512605, 4249, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1430, 'Corumbataí', 3512704, 4305, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1435, 'Cosmópolis', 3512803, 61196, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1436, 'Cosmorama', 3512902, 9064, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1440, 'Cotia', 3513009, 291704, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1451, 'Cravinhos', 3513108, 34356, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1458, 'Cristais Paulista', 3513207, 9651, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1481, 'Cruzália', 3513306, 2118, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1483, 'Cruzeiro', 3513405, 76381, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1493, 'Cubatão', 3513504, 114681, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1504, 'Cunha', 3513603, 22467, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1548, 'Descalvado', 3513702, 32685, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1555, 'Diadema', 3513801, 403802, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1569, 'Dirce Reis', 3513850, 1637, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1576, 'Divinolândia', 3513900, 11296, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1584, 'Dobrada', 3514007, 9011, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1585, 'Dois Córregos', 3514106, 24839, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1593, 'Dolcinópolis', 3514205, 2257, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1624, 'Dourado', 3514304, 8154, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1634, 'Dracena', 3514403, 46800, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1635, 'Duartina', 3514502, 12534, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1639, 'Dumont', 3514601, 9804, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1643, 'Echaporã', 3514700, 6288, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1649, 'Eldorado', 3514809, 13062, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1653, 'Elias Fausto', 3514908, 18226, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1655, 'Elisiário', 3514924, 3191, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1659, 'Embaúba', 3514957, 2346, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1660, 'Embu das Artes', 3515004, 260113, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1661, 'Embu-Guaçu', 3515103, 69041, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1662, 'Emilianópolis', 3515129, 3061, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1670, 'Engenheiro Coelho', 3515152, 20377, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1709, 'Espírito Santo do Pinhal', 3515186, 40547, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1710, 'Espírito Santo do Turvo', 3515194, 4211, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1727, 'Estrela d''Oeste', 3515202, 9733, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1725, 'Estrela do Norte', 3515301, 2752, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1730, 'Euclides da Cunha Paulista', 3515350, 7833, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1748, 'Fartura', 3515400, 17069, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1781, 'Fernandópolis', 3515509, 73706, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1780, 'Fernando Prestes', 3515608, 6092, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1782, 'Fernão', 3515657, 1695, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1783, 'Ferraz de Vasconcelos', 3515707, 186816, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1799, 'Flora Rica', 3515806, 1475, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1802, 'Floreal', 3515905, 2739, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1818, 'Flórida Paulista', 3516002, 13179, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1819, 'Florínea', 3516101, 4053, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1845, 'Franca', 3516200, 366534, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1854, 'Francisco Morato', 3516309, 171806, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1858, 'Franco da Rocha', 3516408, 150648, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1876, 'Gabriel Monteiro', 3516507, 2815, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1878, 'Gália', 3516606, 6394, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1888, 'Garça', 3516705, 43051, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1895, 'Gastão Vidigal', 3516804, 3175, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1899, 'Gavião Peixoto', 3516853, 4815, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1905, 'General Salgado', 3516903, 10426, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1909, 'Getulina', 3517000, 10321, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1915, 'Glicério', 3517109, 4145, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1981, 'Guaiçara', 3517208, 11496, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1982, 'Guaimbê', 3517307, 5611, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1983, 'Guaíra', 3517406, 40547, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1995, 'Guapiaçu', 3517505, 22562, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1996, 'Guapiara', 3517604, 17197, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2002, 'Guará', 3517703, 18711, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2004, 'Guaraçaí', 3517802, 7423, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2005, 'Guaraci', 3517901, 10566, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2019, 'Guarani d''Oeste', 3518008, 1999, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2021, 'Guarantã', 3518107, 6532, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2027, 'Guararapes', 3518206, 31902, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2028, 'Guararema', 3518305, 32785, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2030, 'Guaratinguetá', 3518404, 122100, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2033, 'Guareí', 3518503, 15299, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2034, 'Guariba', 3518602, 38740, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2037, 'Guarujá', 3518701, 294780, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2039, 'Guarulhos', 3518800, 1351284, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2041, 'Guatapará', 3518859, 7485, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2054, 'Guzolândia', 3518909, 4243, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2059, 'Herculândia', 3519006, 9329, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2066, 'Holambra', 3519055, 15832, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2070, 'Hortolândia', 3519071, 250195, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2076, 'Iacanga', 3519105, 10661, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2078, 'Iacri', 3519204, 6189, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2081, 'Iaras', 3519253, 8362, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2086, 'Ibaté', 3519303, 33204, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2108, 'Ibirá', 3519402, 11976, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2118, 'Ibirarema', 3519501, 6439, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2123, 'Ibitinga', 3519600, 62353, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2128, 'Ibiúna', 3519709, 77936, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2135, 'Icém', 3519808, 7992, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2140, 'Iepê', 3519907, 7739, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2143, 'Igaraçu do Tietê', 3520004, 23414, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2145, 'Igarapava', 3520103, 26643, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2152, 'Igaratá', 3520202, 11037, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2159, 'Iguape', 3520301, 29900, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2173, 'Ilhabela', 3520400, 36766, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2168, 'Ilha Comprida', 3520426, 14237, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2172, 'Ilha Solteira', 3520442, 26272, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2195, 'Indaiatuba', 3520509, 271322, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2198, 'Indiana', 3520608, 5208, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2201, 'Indiaporã', 3520707, 4117, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2218, 'Inúbia Paulista', 3520806, 3670, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2227, 'Ipaussu', 3520905, 13936, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2230, 'Iperó', 3521002, 38527, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2231, 'Ipeúna', 3521101, 7051, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2234, 'Ipiguá', 3521150, 7184, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2248, 'Iporanga', 3521200, 4075, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2250, 'Ipuã', 3521309, 14711, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2262, 'Iracemápolis', 3521408, 22559, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2270, 'Irapuã', 3521507, 6920, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2271, 'Irapuru', 3521606, 7098, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2290, 'Itaberá', 3521705, 18267, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2318, 'Itaí', 3521804, 26023, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2331, 'Itajobi', 3521903, 17576, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2332, 'Itaju', 3522000, 3726, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2351, 'Itanhaém', 3522109, 119274, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2357, 'Itaoca', 3522158, 3503, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2366, 'Itapecerica da Serra', 3522208, 163187, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2375, 'Itapetininga', 3522307, 164687, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2376, 'Itapeva', 3522406, 92454, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2378, 'Itapevi', 3522505, 243967, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2381, 'Itapira', 3522604, 74145, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2385, 'Itapirapuã Paulista', 3522653, 4433, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2391, 'Itápolis', 3522703, 40429, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2395, 'Itaporanga', 3522802, 14231, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2400, 'Itapuí', 3522901, 14080, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2401, 'Itapura', 3523008, 3990, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2403, 'Itaquaquecetuba', 3523107, 384436, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2410, 'Itararé', 3523206, 45111, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2412, 'Itariri', 3523305, 15917, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2417, 'Itatiba', 3523404, 127729, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2420, 'Itatinga', 3523503, 19493, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2435, 'Itirapina', 3523602, 16473, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2436, 'Itirapuã', 3523701, 5853, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2439, 'Itobi', 3523800, 8242, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2441, 'Itu', 3523909, 175483, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2448, 'Itupeva', 3524006, 75776, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2453, 'Ituverava', 3524105, 38379, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2466, 'Jaborandi', 3524204, 6269, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2470, 'Jaboticabal', 3524303, 73479, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2477, 'Jacareí', 3524402, 251848, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2479, 'Jaci', 3524501, 8003, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2489, 'Jacupiranga', 3524600, 16183, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2504, 'Jaguariúna', 3524709, 62764, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2509, 'Jales', 3524808, 50132, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2510, 'Jambeiro', 3524907, 6642, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2517, 'Jandira', 3525003, 121848, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2548, 'Jardinópolis', 3525102, 47354, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2551, 'Jarinu', 3525201, 40433, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2561, 'Jaú', 3525300, 137486, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2576, 'Jeriquara', 3525409, 4021, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2589, 'Joanópolis', 3525508, 13162, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2600, 'João Ramalho', 3525607, 4470, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2613, 'José Bonifácio', 3525706, 38111, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2637, 'Júlio Mesquita', 3525805, 4297, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2638, 'Jumirim', 3525854, 3139, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2643, 'Jundiaí', 3525904, 465277, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2646, 'Junqueirópolis', 3526001, 20991, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2649, 'Juquiá', 3526100, 17121, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2650, 'Juquitiba', 3526209, 27929, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2718, 'Lagoinha', 3526308, 5191, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2747, 'Laranjal Paulista', 3526407, 27075, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2756, 'Lavínia', 3526506, 9967, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2760, 'Lavrinhas', 3526605, 7365, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2763, 'Leme', 3526704, 101734, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2766, 'Lençóis Paulista', 3526803, 68724, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2777, 'Limeira', 3526902, 301780, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2784, 'Lindóia', 3527009, 7167, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2789, 'Lins', 3527108, 76946, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2799, 'Lorena', 3527207, 87551, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2801, 'Lourdes', 3527256, 1957, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2802, 'Louveira', 3527306, 55314, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2804, 'Lucélia', 3527405, 20383, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2806, 'Lucianópolis', 3527504, 2427, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2809, 'Luís Antônio', 3527603, 12594, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2818, 'Luiziânia', 3527702, 4730, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2821, 'Lupércio', 3527801, 3993, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2823, 'Lutécia', 3527900, 2696, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2837, 'Macatuba', 3528007, 17157, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2839, 'Macaubal', 3528106, 7575, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2841, 'Macedônia', 3528205, 4067, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2861, 'Magda', 3528304, 3210, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2865, 'Mairinque', 3528403, 52092, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2866, 'Mairiporã', 3528502, 98241, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2893, 'Manduri', 3528601, 10148, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2914, 'Marabá Paulista', 3528700, 4612, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2916, 'Maracaí', 3528809, 12784, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2929, 'Marapoama', 3528858, 3435, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2958, 'Mariápolis', 3528908, 3514, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2965, 'Marília', 3529005, 247992, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2968, 'Marinópolis', 3529104, 1854, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2982, 'Martinópolis', 3529203, 25260, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (2998, 'Matão', 3529302, 81144, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3028, 'Mauá', 3529401, 429064, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3046, 'Mendonça', 3529500, 6466, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3049, 'Meridiano', 3529609, 4743, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3051, 'Mesópolis', 3529658, 1992, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3060, 'Miguelópolis', 3529708, 19591, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3074, 'Mineiros do Tietê', 3529807, 11297, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3078, 'Miracatu', 3529906, 18549, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3076, 'Mira Estrela', 3530003, 3218, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3090, 'Mirandópolis', 3530102, 28770, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3095, 'Mirante do Paranapanema', 3530201, 15997, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3097, 'Mirassol', 3530300, 66102, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3099, 'Mirassolândia', 3530409, 4795, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3106, 'Mococa', 3530508, 69415, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3111, 'Mogi das Cruzes', 3530607, 472255, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3112, 'Mogi Guaçu', 3530706, 160841, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3113, 'Mogi Mirim', 3530805, 95929, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3119, 'Mombuca', 3530904, 3844, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3121, 'Monções', 3531001, 1941, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3123, 'Mongaguá', 3531100, 65321, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3140, 'Monte Alegre do Sul', 3531209, 8967, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3142, 'Monte Alto', 3531308, 48787, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3143, 'Monte Aprazível', 3531407, 22684, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3145, 'Monte Azul Paulista', 3531506, 18314, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3151, 'Monte Castelo', 3531605, 4311, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3163, 'Monteiro Lobato', 3531704, 4206, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3156, 'Monte Mor', 3531803, 68311, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3184, 'Morro Agudo', 3531902, 28485, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3197, 'Morungaba', 3532009, 14206, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3201, 'Motuca', 3532058, 4063, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3230, 'Murutinga do Sul', 3532108, 3734, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3236, 'Nantes', 3532157, 2696, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3240, 'Narandiba', 3532207, 5999, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3246, 'Natividade da Serra', 3532306, 7164, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3254, 'Nazaré Paulista', 3532405, 18729, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3262, 'Neves Paulista', 3532504, 9981, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3264, 'Nhandeara', 3532603, 9888, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3271, 'Nipoã', 3532702, 4891, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3289, 'Nova Aliança', 3532801, 6910, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3306, 'Nova Campina', 3532827, 8630, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3309, 'Nova Canaã Paulista', 3532843, 2053, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3312, 'Nova Castilho', 3532868, 1070, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3322, 'Nova Europa', 3532900, 9460, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3328, 'Nova Granada', 3533007, 19741, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3330, 'Nova Guataporanga', 3533106, 2187, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3335, 'Nova Independência', 3533205, 4894, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3393, 'Novais', 3533254, 4457, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3344, 'Nova Luzitânia', 3533304, 2799, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3352, 'Nova Odessa', 3533403, 64924, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3405, 'Novo Horizonte', 3533502, 39548, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3428, 'Nuporanga', 3533601, 7587, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3431, 'Ocauçu', 3533700, 4423, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3436, 'Óleo', 3533809, 2530, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3445, 'Olímpia', 3533908, 57028, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3457, 'Onda Verde', 3534005, 4969, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3459, 'Oriente', 3534104, 6180, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3460, 'Orindiúva', 3534203, 6167, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3464, 'Orlândia', 3534302, 39099, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3470, 'Osasco', 3534401, 761441, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3471, 'Oscar Bressane', 3534500, 2500, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3473, 'Osvaldo Cruz', 3534609, 32123, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3479, 'Ourinhos', 3534708, 106941, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3494, 'Ouroeste', 3534757, 10717, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3489, 'Ouro Verde', 3534807, 7899, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3497, 'Pacaembu', 3534906, 15322, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3521, 'Palestina', 3535002, 11717, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3531, 'Palmares Paulista', 3535101, 9627, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3539, 'Palmeira d''Oeste', 3535200, 8951, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3552, 'Palmital', 3535309, 19666, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3561, 'Panorama', 3535408, 15239, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3573, 'Paraguaçu Paulista', 3535507, 42014, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3577, 'Paraibuna', 3535606, 17968, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3579, 'Paraíso', 3535705, 6224, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3596, 'Paranapanema', 3535804, 19901, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3598, 'Paranapuã', 3535903, 4125, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3604, 'Parapuã', 3536000, 10712, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3611, 'Pardinho', 3536109, 7482, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3619, 'Pariquera-Açu', 3536208, 19627, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3620, 'Parisi', 3536257, 3056, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3653, 'Patrocínio Paulista', 3536307, 14934, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3665, 'Paulicéia', 3536406, 8303, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3666, 'Paulínia', 3536505, 117554, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3671, 'Paulistânia', 3536570, 2166, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3675, 'Paulo de Faria', 3536604, 7354, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3686, 'Pederneiras', 3536703, 46439, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3689, 'Pedra Bela', 3536802, 6768, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3703, 'Pedranópolis', 3536901, 2863, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3709, 'Pedregulho', 3537008, 15732, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3710, 'Pedreira', 3537107, 44433, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3713, 'Pedrinhas Paulista', 3537156, 2829, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3719, 'Pedro de Toledo', 3537206, 11650, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3736, 'Penápolis', 3537305, 63523, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3747, 'Pereira Barreto', 3537404, 24334, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3748, 'Pereiras', 3537503, 9052, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3758, 'Peruíbe', 3537602, 70891, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3768, 'Piacatu', 3537701, 5638, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3776, 'Piedade', 3537800, 54291, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3786, 'Pilar do Sul', 3537909, 28496, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3795, 'Pindamonhangaba', 3538006, 173267, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3799, 'Pindorama', 3538105, 14689, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3810, 'Pinhalzinho', 3538204, 15740, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3824, 'Piquerobi', 3538303, 3279, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3826, 'Piquete', 3538501, 12468, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3827, 'Piracaia', 3538600, 26823, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3830, 'Piracicaba', 3538709, 442635, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3835, 'Piraju', 3538808, 30324, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3837, 'Pirajuí', 3538907, 22726, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3840, 'Pirangi', 3539004, 11093, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3849, 'Pirapora do Bom Jesus', 3539103, 19005, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3850, 'Pirapozinho', 3539202, 26125, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3853, 'Pirassununga', 3539301, 75701, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3855, 'Piratininga', 3539400, 15748, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3867, 'Pitangueiras', 3539509, 34311, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3880, 'Planalto', 3539608, 4449, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3885, 'Platina', 3539707, 3050, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3886, 'Poá', 3539806, 106288, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3903, 'Poloni', 3539905, 5708, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3907, 'Pompéia', 3540002, 20528, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3909, 'Pongaí', 3540101, 3437, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3913, 'Pontal', 3540200, 38206, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3917, 'Pontalinda', 3540259, 4199, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3928, 'Pontes Gestal', 3540309, 2407, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3933, 'Populina', 3540408, 4179, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3935, 'Porangaba', 3540507, 10915, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3963, 'Porto Feliz', 3540606, 58837, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3964, 'Porto Ferreira', 3540705, 54005, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3986, 'Potim', 3540754, 20831, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3988, 'Potirendaba', 3540804, 19189, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3995, 'Pracinha', 3540853, 2581, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (3999, 'Pradópolis', 3540903, 17291, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4001, 'Praia Grande', 3541000, 371190, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4009, 'Pratânia', 3541059, 5280, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4012, 'Presidente Alves', 3541109, 3820, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4013, 'Presidente Bernardes', 3541208, 14830, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4019, 'Presidente Epitácio', 3541307, 40267, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4033, 'Presidente Prudente', 3541406, 235264, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4037, 'Presidente Venceslau', 3541505, 35728, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4048, 'Promissão', 3541604, 35957, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4057, 'Quadra', 3541653, 3482, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4061, 'Quatá', 3541703, 13423, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4074, 'Queiroz', 3541802, 3380, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4075, 'Queluz', 3541901, 9009, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4083, 'Quintana', 3542008, 7291, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4100, 'Rafard', 3542107, 9156, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4102, 'Rancharia', 3542206, 29381, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4116, 'Redenção da Serra', 3542305, 4656, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4121, 'Regente Feijó', 3542404, 20671, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4122, 'Reginópolis', 3542503, 7830, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4123, 'Registro', 3542602, 62101, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4136, 'Restinga', 3542701, 6480, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4162, 'Ribeira', 3542800, 3151, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4167, 'Ribeirão Bonito', 3542909, 11006, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4168, 'Ribeirão Branco', 3543006, 18953, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4171, 'Ribeirão Corrente', 3543105, 4727, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4175, 'Ribeirão do Sul', 3543204, 4783, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4176, 'Ribeirão dos Índios', 3543238, 2035, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4177, 'Ribeirão Grande', 3543253, 7572, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4178, 'Ribeirão Pires', 3543303, 119023, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4179, 'Ribeirão Preto', 3543402, 734538, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4253, 'Riversul', 3543501, 5611, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4184, 'Rifaina', 3543600, 4198, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4185, 'Rincão', 3543709, 9061, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4186, 'Rinópolis', 3543808, 9314, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4200, 'Rio Claro', 3543907, 210794, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4206, 'Rio das Pedras', 3544004, 32386, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4224, 'Rio Grande da Serra', 3544103, 45331, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4249, 'Riolândia', 3544202, 10436, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4278, 'Rosana', 3544251, 17366, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4285, 'Roseira', 3544301, 11174, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4288, 'Rubiácea', 3544400, 2739, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4291, 'Rubinéia', 3544509, 4028, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4298, 'Sabino', 3544608, 5179, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4303, 'Sagres', 3544707, 2524, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4306, 'Sales', 3544806, 6675, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4307, 'Sales Oliveira', 3544905, 11708, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4308, 'Salesópolis', 3545001, 15368, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4320, 'Salmourão', 3545100, 4883, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4322, 'Saltinho', 3545159, 8441, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4324, 'Salto', 3545209, 141994, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4326, 'Salto de Pirapora', 3545308, 45373, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4331, 'Salto Grande', 3545407, 9229, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4342, 'Sandovalina', 3545506, 3696, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4345, 'Santa Adélia', 3545605, 14183, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4346, 'Santa Albertina', 3545704, 6586, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4268, 'Romelândia', 4215208, 4613, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4356, 'Santa Bárbara d''Oeste', 3545803, 189562, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4357, 'Santa Branca', 3546009, 14226, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4365, 'Santa Clara d''Oeste', 3546108, 2710, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4371, 'Santa Cruz da Conceição', 3546207, 4383, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4372, 'Santa Cruz da Esperança', 3546256, 2173, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4374, 'Santa Cruz das Palmeiras', 3546306, 29456, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4383, 'Santa Cruz do Rio Pardo', 3546405, 47833, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4388, 'Santa Ernestina', 3546504, 6291, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4393, 'Santa Fé do Sul', 3546603, 36458, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4397, 'Santa Gertrudes', 3546702, 23249, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4408, 'Santa Isabel', 3546801, 54775, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4417, 'Santa Lúcia', 3546900, 7111, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4433, 'Santa Maria da Serra', 3547007, 5303, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4447, 'Santa Mercedes', 3547106, 3020, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4498, 'Santana da Ponte Pensa', 3547205, 1700, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4502, 'Santana de Parnaíba', 3547304, 165193, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4466, 'Santa Rita d''Oeste', 3547403, 2802, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4462, 'Santa Rita do Passa Quatro', 3547502, 24938, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4472, 'Santa Rosa de Viterbo', 3547601, 23697, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4477, 'Santa Salete', 3547650, 1698, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4534, 'Santo Anastácio', 3547700, 17884, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4535, 'Santo André', 3547809, 784290, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4539, 'Santo Antônio da Alegria', 3547908, 6947, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4549, 'Santo Antônio de Posse', 3548005, 23945, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4551, 'Santo Antônio do Aracanguá', 3548054, 8616, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4559, 'Santo Antônio do Jardim', 3548104, 6248, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4564, 'Santo Antônio do Pinhal', 3548203, 7333, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4575, 'Santo Expedito', 3548302, 3075, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4580, 'Santópolis do Aguapeí', 3548401, 3909, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4581, 'Santos', 3548500, 429528, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4591, 'São Bento do Sapucaí', 3548609, 12025, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4598, 'São Bernardo do Campo', 3548708, 842558, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4605, 'São Caetano do Sul', 3548807, 173216, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4607, 'São Carlos', 3548906, 267441, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4639, 'São Francisco', 3549003, 2617, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4689, 'São João da Boa Vista', 3549102, 96365, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4701, 'São João das Duas Pontes', 3549201, 2623, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4703, 'São João de Iracema', 3549250, 1884, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4722, 'São João do Pau d''Alho', 3549300, 2297, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4735, 'São Joaquim da Barra', 3549409, 49948, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4744, 'São José da Bela Vista', 3549508, 7640, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4764, 'São José do Barreiro', 3549607, 3881, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4788, 'São José do Rio Pardo', 3549706, 53437, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4789, 'São José do Rio Preto', 3549805, 506466, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4797, 'São José dos Campos', 3549904, 729153, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4806, 'São Lourenço da Serra', 3549953, 16541, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4819, 'São Luiz do Paraitinga', 3550001, 10485, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4823, 'São Manuel', 3550100, 38099, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4832, 'São Miguel Arcanjo', 3550209, 32943, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4854, 'São Paulo', 3550308, 11911337, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4859, 'São Pedro', 3550407, 40054, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4874, 'São Pedro do Turvo', 3550506, 7334, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4883, 'São Roque', 3550605, 81387, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4888, 'São Sebastião', 3550704, 84514, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4892, 'São Sebastião da Grama', 3550803, 10378, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4909, 'São Simão', 3550902, 13533, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4920, 'São Vicente', 3551009, 338253, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4939, 'Sarapuí', 3551108, 10718, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4941, 'Sarutaiá', 3551207, 3775, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4953, 'Sebastianópolis do Sul', 3551306, 3194, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (4995, 'Serra Azul', 3551405, 13153, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5015, 'Serrana', 3551504, 45734, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5009, 'Serra Negra', 3551603, 31155, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5034, 'Sertãozinho', 3551702, 132692, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5036, 'Sete Barras', 3551801, 12895, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5043, 'Severínia', 3551900, 14666, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5052, 'Silveiras', 3552007, 6341, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5078, 'Socorro', 3552106, 41633, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5089, 'Sorocaba', 3552205, 766390, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5098, 'Sud Mennucci', 3552304, 7461, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5101, 'Sumaré', 3552403, 292307, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5107, 'Suzano', 3552502, 321600, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5106, 'Suzanápolis', 3552551, 3466, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5110, 'Tabapuã', 3552601, 11497, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5111, 'Tabatinga', 3552700, 15000, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5114, 'Taboão da Serra', 3552809, 286201, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5122, 'Taciba', 3552908, 6434, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5125, 'Taguaí', 3553005, 13124, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5127, 'Taiaçu', 3553104, 5737, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5133, 'Taiúva', 3553203, 6804, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5137, 'Tambaú', 3553302, 21620, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5141, 'Tanabi', 3553401, 26116, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5162, 'Tapiraí', 3553500, 8121, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5164, 'Tapiratiba', 3553609, 11875, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5168, 'Taquaral', 3553658, 2645, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5172, 'Taquaritinga', 3553708, 53212, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5174, 'Taquarituba', 3553807, 24995, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5175, 'Taquarivaí', 3553856, 7223, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5178, 'Tarabai', 3553906, 6631, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5182, 'Tarumã', 3553955, 15375, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5185, 'Tatuí', 3554003, 129640, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5187, 'Taubaté', 3554102, 323380, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5197, 'Tejupá', 3554201, 4098, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5205, 'Teodoro Sampaio', 3554300, 22622, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5224, 'Terra Roxa', 3554409, 7947, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5233, 'Tietê', 3554508, 38749, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5243, 'Timburi', 3554607, 2478, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5265, 'Torre de Pedra', 3554656, 2049, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5267, 'Torrinha', 3554706, 9484, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5269, 'Trabiju', 3554755, 1728, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5279, 'Tremembé', 3554805, 53734, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5288, 'Três Fronteiras', 3554904, 7102, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5315, 'Tuiuti', 3554953, 7002, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5322, 'Tupã', 3555000, 65447, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5331, 'Tupi Paulista', 3555109, 16307, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5336, 'Turiúba', 3555208, 1832, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5337, 'Turmalina', 3555307, 1652, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5355, 'Ubarana', 3555356, 5461, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5357, 'Ubatuba', 3555406, 97541, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5360, 'Ubirajara', 3555505, 5310, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5363, 'Uchoa', 3555604, 10698, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5386, 'União Paulista', 3555703, 1629, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5392, 'Urânia', 3555802, 8973, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5394, 'Uru', 3555901, 1428, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5411, 'Urupês', 3556008, 14104, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5426, 'Valentim Gentil', 3556107, 14727, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5427, 'Valinhos', 3556206, 132862, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5428, 'Valparaíso', 3556305, 24830, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5433, 'Vargem', 3556354, 10915, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5440, 'Vargem Grande do Sul', 3556404, 41283, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5441, 'Vargem Grande Paulista', 3556453, 52574, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5457, 'Várzea Paulista', 3556503, 119923, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5469, 'Vera Cruz', 3556602, 10256, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5520, 'Vinhedo', 3556701, 79477, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5521, 'Viradouro', 3556800, 17689, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5530, 'Vista Alegre do Alto', 3556909, 8405, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5536, 'Vitória Brasil', 3556958, 1830, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5547, 'Votorantim', 3557006, 134103, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5548, 'Votuporanga', 3557105, 100935, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (5569, 'Zacarias', 3557154, 2784, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1263, 'Chavantes', 3557204, 12418, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (1718, 'Estiva Gerbi', 3557303, 11647, 0, 20, NULL);
INSERT INTO public.geo_municipios VALUES (11, 'Abatiá', 4100103, 7201, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (35, 'Adrianópolis', 4100202, 6312, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (79, 'Agudos do Sul', 4100301, 10891, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (126, 'Almirante Tamandaré', 4100400, 127031, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (137, 'Altamira do Paraná', 4100459, 3452, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (169, 'Altônia', 4100509, 18525, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (162, 'Alto Paraná', 4100608, 14198, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (164, 'Alto Piquiri', 4100707, 9744, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (184, 'Alvorada do Sul', 4100806, 10483, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (190, 'Amaporã', 4100905, 4646, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (211, 'Ampére', 4101002, 20479, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (214, 'Anahy', 4101051, 2973, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (229, 'Andirá', 4101101, 19944, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (246, 'Ângulo', 4101150, 3380, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (257, 'Antonina', 4101200, 18091, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (267, 'Antônio Olinto', 4101309, 7027, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (287, 'Apucarana', 4101408, 135481, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (335, 'Arapongas', 4101507, 125767, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (337, 'Arapoti', 4101606, 26321, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (339, 'Arapuã', 4101655, 3571, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (352, 'Araruna', 4101705, 14958, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (359, 'Araucária', 4101804, 164291, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (385, 'Ariranha do Ivaí', 4101853, 2346, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (409, 'Assaí', 4101903, 13320, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (413, 'Assis Chateaubriand', 4102000, 38591, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (418, 'Astorga', 4102109, 26262, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (419, 'Atalaia', 4102208, 4050, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (474, 'Balsa Nova', 4102307, 13994, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (485, 'Bandeirantes', 4102406, 31690, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (502, 'Barbosa Ferraz', 4102505, 10465, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (540, 'Barracão', 4102604, 9904, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (525, 'Barra do Jacaré', 4102703, 2877, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (574, 'Bela Vista da Caroba', 4102752, 4128, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (578, 'Bela Vista do Paraíso', 4102802, 14967, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (632, 'Bituruna', 4102901, 15615, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (634, 'Boa Esperança', 4103008, 4595, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (637, 'Boa Esperança do Iguaçu', 4103024, 2402, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (643, 'Boa Ventura de São Roque', 4103040, 6235, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (647, 'Boa Vista da Aparecida', 4103057, 8022, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (663, 'Bocaiúva do Sul', 4103107, 13541, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (693, 'Bom Jesus do Sul', 4103156, 4083, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (704, 'Bom Sucesso', 4103206, 6675, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (708, 'Bom Sucesso do Sul', 4103222, 3239, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (735, 'Borrazópolis', 4103305, 7809, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (748, 'Braganey', 4103354, 4691, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (754, 'Brasilândia do Sul', 4103370, 3891, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (877, 'Cafeara', 4103404, 2644, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (878, 'Cafelândia', 4103453, 20411, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (880, 'Cafezal do Sul', 4103479, 4591, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (914, 'Califórnia', 4103503, 9002, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (927, 'Cambará', 4103602, 23352, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (929, 'Cambé', 4103701, 111553, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (930, 'Cambira', 4103800, 10182, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (945, 'Campina da Lagoa', 4103909, 16035, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (948, 'Campina do Simão', 4103958, 3945, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (950, 'Campina Grande do Sul', 4104006, 51154, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (967, 'Campo Bonito', 4104055, 3974, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (970, 'Campo do Tenente', 4104105, 7717, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (978, 'Campo Largo', 4104204, 146002, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (982, 'Campo Magro', 4104253, 32227, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (984, 'Campo Mourão', 4104303, 104881, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1022, 'Cândido de Abreu', 4104402, 14995, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1029, 'Candói', 4104428, 15173, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1045, 'Cantagalo', 4104451, 10548, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1052, 'Capanema', 4104501, 21208, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1080, 'Capitão Leônidas Marques', 4104600, 14754, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1096, 'Carambeí', 4104659, 24721, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1126, 'Carlópolis', 4104709, 17985, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1165, 'Cascavel', 4104808, 372026, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1181, 'Castro', 4104907, 76015, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1186, 'Catanduvas', 4105003, 10636, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1221, 'Centenário do Sul', 4105102, 10881, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1233, 'Cerro Azul', 4105201, 15681, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1241, 'Céu Azul', 4105300, 11258, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1267, 'Chopinzinho', 4105409, 21690, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1274, 'Cianorte', 4105508, 83579, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1276, 'Cidade Gaúcha', 4105607, 11730, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1288, 'Clevelândia', 4105706, 14699, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1315, 'Colombo', 4105805, 242698, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1319, 'Colorado', 4105904, 23347, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1366, 'Congonhinhas', 4106001, 8447, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1370, 'Conselheiro Mairinck', 4106100, 3464, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1375, 'Contenda', 4106209, 20205, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1383, 'Corbélia', 4106308, 18004, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1395, 'Cornélio Procópio', 4106407, 45614, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1402, 'Coronel Domingos Soares', 4106456, 5342, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1415, 'Coronel Vivida', 4106506, 24107, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1431, 'Corumbataí do Sul', 4106555, 3755, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1485, 'Cruzeiro do Iguaçu', 4106571, 4120, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1486, 'Cruzeiro do Oeste', 4106605, 25071, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1487, 'Cruzeiro do Sul', 4106704, 4539, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1480, 'Cruz Machado', 4106803, 15632, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1492, 'Cruzmaltina', 4106852, 2854, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1512, 'Curitiba', 4106902, 1832183, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1514, 'Curiúva', 4107009, 13767, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1557, 'Diamante do Norte', 4107108, 5116, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1558, 'Diamante do Sul', 4107124, 3126, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1559, 'Diamante D''Oeste', 4107157, 4484, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1592, 'Dois Vizinhos', 4107207, 48127, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1622, 'Douradina', 4107256, 9737, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1627, 'Doutor Camargo', 4107306, 6547, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1667, 'Enéas Marques', 4107405, 6140, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1668, 'Engenheiro Beltrão', 4107504, 12258, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1700, 'Esperança Nova', 4107520, 1844, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1678, 'Entre Rios do Oeste', 4107538, 4810, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1704, 'Espigão Alto do Iguaçu', 4107546, 4888, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1746, 'Farol', 4107553, 2968, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1753, 'Faxinal', 4107603, 16548, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1758, 'Fazenda Rio Grande', 4107652, 170123, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1774, 'Fênix', 4107702, 4469, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1775, 'Fernandes Pinheiro', 4107736, 6420, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1788, 'Figueira', 4107751, 8115, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1800, 'Floraí', 4107801, 4789, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1797, 'Flor da Serra do Sul', 4107850, 4315, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1808, 'Floresta', 4107900, 11801, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1813, 'Florestópolis', 4108007, 11667, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1817, 'Flórida', 4108106, 2718, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1826, 'Formosa do Oeste', 4108205, 7769, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1842, 'Foz do Iguaçu', 4108304, 299112, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1847, 'Francisco Alves', 4108320, 8677, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1850, 'Francisco Beltrão', 4108403, 103424, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1843, 'Foz do Jordão', 4108452, 4863, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1903, 'General Carneiro', 4108502, 10531, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1922, 'Godoy Moreira', 4108551, 2889, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1937, 'Goioerê', 4108601, 28895, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1938, 'Goioxim', 4108650, 6412, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1964, 'Grandes Rios', 4108700, 5466, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1984, 'Guaíra', 4108809, 33145, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1985, 'Guairaçá', 4108908, 6786, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1991, 'Guamiranga', 4108957, 7913, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1998, 'Guapirama', 4109005, 4902, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2001, 'Guaporema', 4109104, 2208, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2006, 'Guaraci', 4109203, 4719, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2020, 'Guaraniaçu', 4109302, 13718, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2024, 'Guarapuava', 4109401, 190542, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2025, 'Guaraqueçaba', 4109500, 7418, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2031, 'Guaratuba', 4109609, 45529, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2067, 'Honório Serpa', 4109658, 4740, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2083, 'Ibaiti', 4109708, 29465, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2089, 'Ibema', 4109757, 6352, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2106, 'Ibiporã', 4109807, 53486, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2133, 'Icaraíma', 4109906, 9158, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2160, 'Iguaraçu', 4110003, 5777, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2164, 'Iguatu', 4110052, 2150, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2180, 'Imbaú', 4110078, 15235, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2184, 'Imbituva', 4110102, 30940, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2188, 'Inácio Martins', 4110201, 9477, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2190, 'Inajá', 4110300, 2453, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2199, 'Indianópolis', 4110409, 4553, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2237, 'Ipiranga', 4110508, 14321, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2246, 'Iporã', 4110607, 16149, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2261, 'Iracema do Oeste', 4110656, 2314, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2274, 'Irati', 4110706, 61192, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2278, 'Iretama', 4110805, 10836, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2313, 'Itaguajé', 4110904, 4525, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2325, 'Itaipulândia', 4110953, 12267, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2343, 'Itambaracá', 4111001, 5766, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2344, 'Itambé', 4111100, 6236, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2368, 'Itapejara d''Oeste', 4111209, 12980, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2371, 'Itaperuçu', 4111258, 33763, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2430, 'Itaúna do Sul', 4111308, 3606, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2456, 'Ivaí', 4111407, 13501, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2457, 'Ivaiporã', 4111506, 33619, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2458, 'Ivaté', 4111555, 6746, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2459, 'Ivatuba', 4111605, 2666, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2468, 'Jaboti', 4111704, 5687, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2478, 'Jacarezinho', 4111803, 41571, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2492, 'Jaguapitã', 4111902, 16085, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2500, 'Jaguariaíva', 4112009, 36575, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2514, 'Jandaia do Sul', 4112108, 22000, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2520, 'Janiópolis', 4112207, 5766, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2528, 'Japira', 4112306, 5062, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2532, 'Japurá', 4112405, 9430, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2542, 'Jardim Alegre', 4112504, 12118, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2547, 'Jardim Olinda', 4112603, 1345, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2554, 'Jataizinho', 4112702, 11992, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2580, 'Jesuítas', 4112751, 11047, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2605, 'Joaquim Távora', 4112801, 12415, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2644, 'Jundiaí do Sul', 4112900, 3366, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2652, 'Juranda', 4112959, 7906, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2663, 'Jussara', 4113007, 6791, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2670, 'Kaloré', 4113106, 4671, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2741, 'Lapa', 4113205, 45877, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2744, 'Laranjal', 4113254, 5478, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2749, 'Laranjeiras do Sul', 4113304, 33267, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2770, 'Leópolis', 4113403, 3701, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2774, 'Lidianópolis', 4113429, 3985, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2783, 'Lindoeste', 4113452, 5208, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2793, 'Loanda', 4113502, 24090, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2794, 'Lobato', 4113601, 4719, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2796, 'Londrina', 4113700, 584465, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2817, 'Luiziana', 4113734, 6619, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2820, 'Lunardelli', 4113759, 4846, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2822, 'Lupionópolis', 4113809, 4942, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2877, 'Mallet', 4113908, 13698, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2881, 'Mamborê', 4114005, 13519, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2890, 'Mandaguaçu', 4114104, 35253, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2891, 'Mandaguari', 4114203, 38564, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2892, 'Mandirituba', 4114302, 29437, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2894, 'Manfrinópolis', 4114351, 2770, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2897, 'Mangueirinha', 4114401, 16709, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2902, 'Manoel Ribas', 4114500, 14740, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2945, 'Marechal Cândido Rondon', 4114609, 59291, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2952, 'Maria Helena', 4114708, 5921, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2953, 'Marialva', 4114807, 45360, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2963, 'Marilândia do Sul', 4114906, 8750, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2964, 'Marilena', 4115002, 7474, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2966, 'Mariluz', 4115101, 9886, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2967, 'Maringá', 4115200, 432635, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2970, 'Mariópolis', 4115309, 6535, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2971, 'Maripá', 4115358, 6878, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2976, 'Marmeleiro', 4115408, 16728, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2979, 'Marquinho', 4115457, 4465, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (2986, 'Marumbi', 4115507, 4786, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3001, 'Matelândia', 4115606, 19368, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3011, 'Matinhos', 4115705, 42671, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3017, 'Mato Rico', 4115739, 3216, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3029, 'Mauá da Serra', 4115754, 9740, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3039, 'Medianeira', 4115804, 58681, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3047, 'Mercedes', 4115853, 6248, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3082, 'Mirador', 4115903, 2243, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3096, 'Miraselva', 4116000, 2024, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3103, 'Missal', 4116059, 11459, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3176, 'Moreira Sales', 4116109, 10955, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3180, 'Morretes', 4116208, 19248, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3219, 'Munhoz de Melo', 4116307, 4075, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3283, 'Nossa Senhora das Graças', 4116406, 3653, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3290, 'Nova Aliança do Ivaí', 4116505, 1316, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3294, 'Nova América da Colina', 4116604, 3274, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3298, 'Nova Aurora', 4116703, 14448, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3311, 'Nova Cantu', 4116802, 6700, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3318, 'Nova Esperança', 4116901, 27140, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3320, 'Nova Esperança do Sudoeste', 4116950, 5814, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3323, 'Nova Fátima', 4117008, 7083, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3341, 'Nova Laranjeiras', 4117057, 12318, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3343, 'Nova Londrina', 4117107, 13065, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3353, 'Nova Olímpia', 4117206, 6002, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3375, 'Nova Santa Bárbara', 4117214, 4325, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3379, 'Nova Santa Rosa', 4117222, 8624, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3367, 'Nova Prata do Iguaçu', 4117255, 13482, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3382, 'Nova Tebas', 4117271, 6818, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3410, 'Novo Itacolomi', 4117297, 3246, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3469, 'Ortigueira', 4117305, 24808, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3480, 'Ourizona', 4117404, 3181, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3493, 'Ouro Verde do Oeste', 4117453, 7169, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3513, 'Paiçandu', 4117503, 49694, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3532, 'Palmas', 4117602, 50564, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3535, 'Palmeira', 4117701, 35054, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3551, 'Palmital', 4117800, 12766, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3556, 'Palotina', 4117909, 37431, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3582, 'Paraíso do Norte', 4118006, 13819, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3591, 'Paranacity', 4118105, 9506, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3592, 'Paranaguá', 4118204, 150436, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3597, 'Paranapoema', 4118303, 2328, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3601, 'Paranavaí', 4118402, 96870, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3646, 'Pato Bragado', 4118451, 6060, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3647, 'Pato Branco', 4118501, 99041, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3664, 'Paula Freitas', 4118600, 5720, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3676, 'Paulo Frontin', 4118709, 6385, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3684, 'Peabiru', 4118808, 13476, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3754, 'Perobal', 4118857, 7691, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3755, 'Pérola', 4118907, 12493, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3756, 'Pérola d''Oeste', 4119004, 6184, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3781, 'Piên', 4119103, 14557, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3803, 'Pinhais', 4119152, 131857, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3808, 'Pinhalão', 4119202, 6698, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3806, 'Pinhal de São Bento', 4119251, 2813, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3811, 'Pinhão', 4119301, 30431, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3834, 'Piraí do Sul', 4119400, 23991, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3851, 'Piraquara', 4119509, 129035, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3865, 'Pitanga', 4119608, 34583, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3866, 'Pitangueiras', 4119657, 3155, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3876, 'Planaltina do Paraná', 4119707, 4123, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3879, 'Planalto', 4119806, 14766, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3911, 'Ponta Grossa', 4119905, 378527, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3915, 'Pontal do Paraná', 4119954, 33730, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3938, 'Porecatu', 4120002, 11113, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3952, 'Porto Amazonas', 4120101, 4046, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3953, 'Porto Barreiro', 4120150, 3023, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3974, 'Porto Rico', 4120200, 3410, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3980, 'Porto Vitória', 4120309, 3487, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (3998, 'Prado Ferreira', 4120333, 3833, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4005, 'Pranchita', 4120358, 5838, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4016, 'Presidente Castelo Branco', 4120408, 4277, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4043, 'Primeiro de Maio', 4120507, 10018, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4052, 'Prudentópolis', 4120606, 50988, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4060, 'Quarto Centenário', 4120655, 4087, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4062, 'Quatiguá', 4120705, 8491, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4065, 'Quatro Barras', 4120804, 25663, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4067, 'Quatro Pontes', 4120853, 4714, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4069, 'Quedas do Iguaçu', 4120903, 31431, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4078, 'Querência do Norte', 4121000, 10560, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4082, 'Quinta do Sol', 4121109, 5047, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4088, 'Quitandinha', 4121208, 18963, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4101, 'Ramilândia', 4121257, 4284, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4103, 'Rancho Alegre', 4121307, 3445, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4104, 'Rancho Alegre D''Oeste', 4121356, 2609, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4109, 'Realeza', 4121406, 20276, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4110, 'Rebouças', 4121505, 14846, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4127, 'Renascença', 4121604, 6947, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4131, 'Reserva', 4121703, 24856, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4133, 'Reserva do Iguaçu', 4121752, 6447, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4170, 'Ribeirão Claro', 4121802, 12959, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4174, 'Ribeirão do Pinhal', 4121901, 13129, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4188, 'Rio Azul', 4122008, 14174, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4190, 'Rio Bom', 4122107, 3206, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4192, 'Rio Bonito do Iguaçu', 4122156, 14345, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4195, 'Rio Branco do Ivaí', 4122172, 3835, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4196, 'Rio Branco do Sul', 4122206, 40745, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4231, 'Rio Negro', 4122305, 31954, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4264, 'Rolândia', 4122404, 76671, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4269, 'Roncador', 4122503, 11321, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4273, 'Rondon', 4122602, 9261, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4282, 'Rosário do Ivaí', 4122651, 5475, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4297, 'Sabáudia', 4122701, 9678, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4314, 'Salgado Filho', 4122800, 4074, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4328, 'Salto do Itararé', 4122909, 5214, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4330, 'Salto do Lontra', 4123006, 15800, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4347, 'Santa Amélia', 4123105, 3333, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4362, 'Santa Cecília do Pavão', 4123204, 3340, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4377, 'Santa Cruz de Monte Castelo', 4123303, 8872, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4389, 'Santa Fé', 4123402, 11789, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4398, 'Santa Helena', 4123501, 26601, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4404, 'Santa Inês', 4123600, 1739, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4410, 'Santa Isabel do Ivaí', 4123709, 9052, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4412, 'Santa Izabel do Oeste', 4123808, 14519, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4416, 'Santa Lúcia', 4123824, 3621, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4440, 'Santa Maria do Oeste', 4123857, 9786, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4446, 'Santa Mariana', 4123907, 10856, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4448, 'Santa Mônica', 4123956, 3348, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4510, 'Santana do Itararé', 4124004, 5663, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4482, 'Santa Tereza do Oeste', 4124020, 14113, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4489, 'Santa Terezinha de Itaipu', 4124053, 25510, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4542, 'Santo Antônio da Platina', 4124103, 45730, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4553, 'Santo Antônio do Caiuá', 4124202, 2460, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4563, 'Santo Antônio do Paraíso', 4124301, 2070, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4568, 'Santo Antônio do Sudoeste', 4124400, 25273, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4578, 'Santo Inácio', 4124509, 6521, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4609, 'São Carlos do Ivaí', 4124608, 6741, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4681, 'São Jerônimo da Serra', 4124707, 10853, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4682, 'São João', 4124806, 12377, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4709, 'São João do Caiuá', 4124905, 5587, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4713, 'São João do Ivaí', 4125001, 10586, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4730, 'São João do Triunfo', 4125100, 13900, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4741, 'São Jorge d''Oeste', 4125209, 9605, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4739, 'São Jorge do Ivaí', 4125308, 5149, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4740, 'São Jorge do Patrocínio', 4125357, 6718, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4745, 'São José da Boa Vista', 4125407, 5994, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4755, 'São José das Palmeiras', 4125456, 4039, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4799, 'São José dos Pinhais', 4125506, 353874, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4822, 'São Manoel do Paraná', 4125555, 2178, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4830, 'São Mateus do Sul', 4125605, 43558, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4845, 'São Miguel do Iguaçu', 4125704, 30624, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4868, 'São Pedro do Iguaçu', 4125753, 5686, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4869, 'São Pedro do Ivaí', 4125803, 8423, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4870, 'São Pedro do Paraná', 4125902, 2736, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4889, 'São Sebastião da Amoreira', 4126009, 8028, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4912, 'São Tomé', 4126108, 5275, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4931, 'Sapopema', 4126207, 6775, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4938, 'Sarandi', 4126256, 130211, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4947, 'Saudade do Iguaçu', 4126272, 6479, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (4980, 'Sengés', 4126306, 17151, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5020, 'Serranópolis do Iguaçu', 4126355, 5188, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5029, 'Sertaneja', 4126405, 5642, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5031, 'Sertanópolis', 4126504, 16228, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5064, 'Siqueira Campos', 4126603, 24299, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5100, 'Sulina', 4126652, 3501, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5136, 'Tamarana', 4126678, 10444, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5138, 'Tamboara', 4126702, 4999, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5154, 'Tapejara', 4126801, 16404, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5159, 'Tapira', 4126900, 5802, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5193, 'Teixeira Soares', 4127007, 9495, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5198, 'Telêmaco Borba', 4127106, 77798, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5217, 'Terra Boa', 4127205, 18278, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5222, 'Terra Rica', 4127304, 14938, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5223, 'Terra Roxa', 4127403, 18719, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5230, 'Tibagi', 4127502, 20408, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5236, 'Tijucas do Sul', 4127601, 18646, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5256, 'Toledo', 4127700, 162658, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5258, 'Tomazina', 4127809, 8500, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5282, 'Três Barras do Paraná', 4127858, 11115, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5319, 'Tunas do Paraná', 4127882, 6859, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5320, 'Tuneiras do Oeste', 4127908, 8028, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5330, 'Tupãssi', 4127957, 8213, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5343, 'Turvo', 4127965, 14110, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5361, 'Ubiratã', 4128005, 25928, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5376, 'Umuarama', 4128104, 124077, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5381, 'União da Vitória', 4128203, 56701, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5387, 'Uniflor', 4128302, 2086, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5390, 'Uraí', 4128401, 10242, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5554, 'Wenceslau Braz', 4128500, 19392, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5465, 'Ventania', 4128534, 9742, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5472, 'Vera Cruz do Oeste', 4128559, 8131, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5477, 'Verê', 4128609, 8080, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (159, 'Alto Paraíso', 4128625, 3058, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (1632, 'Doutor Ulysses', 4128633, 5742, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5526, 'Virmond', 4128658, 3818, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5543, 'Vitorino', 4128708, 10724, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (5559, 'Xambrê', 4128807, 5822, 0, 21, NULL);
INSERT INTO public.geo_municipios VALUES (12, 'Abdon Batista', 4200051, 2628, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (14, 'Abelardo Luz', 4200101, 17797, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (45, 'Agrolândia', 4200200, 11798, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (46, 'Agronômica', 4200309, 6453, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (55, 'Água Doce', 4200408, 6547, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (68, 'Águas de Chapecó', 4200507, 6118, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (73, 'Águas Frias', 4200556, 3036, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (75, 'Águas Mornas', 4200606, 7301, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (116, 'Alfredo Wagner', 4200705, 11061, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (149, 'Alto Bela Vista', 4200754, 1834, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (226, 'Anchieta', 4200804, 5922, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (239, 'Angelina', 4200903, 5489, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (252, 'Anita Garibaldi', 4201000, 8311, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (253, 'Anitápolis', 4201109, 3792, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (262, 'Antônio Carlos', 4201208, 12803, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (282, 'Apiúna', 4201257, 10061, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (293, 'Arabutã', 4201273, 4522, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (341, 'Araquari', 4201307, 53939, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (343, 'Araranguá', 4201406, 77625, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (387, 'Armazém', 4201505, 9388, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (401, 'Arroio Trinta', 4201604, 3640, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (405, 'Arvoredo', 4201653, 2646, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (407, 'Ascurra', 4201703, 8804, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (422, 'Atalanta', 4201802, 3263, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (434, 'Aurora', 4201901, 7352, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (467, 'Balneário Arroio do Silva', 4201950, 18343, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (469, 'Balneário Camboriú', 4202008, 154525, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (468, 'Balneário Barra do Sul', 4202057, 17533, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (470, 'Balneário Gaivota', 4202073, 18651, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (483, 'Bandeirante', 4202081, 3287, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (509, 'Barra Bonita', 4202099, 1628, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (538, 'Barra Velha', 4202107, 54854, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (580, 'Bela Vista do Toldo', 4202131, 5929, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (592, 'Belmonte', 4202156, 2715, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (602, 'Benedito Novo', 4202206, 10755, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (626, 'Biguaçu', 4202305, 85472, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (633, 'Blumenau', 4202404, 390371, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (661, 'Bocaina do Sul', 4202438, 3660, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (709, 'Bombinhas', 4202453, 29722, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (674, 'Bom Jardim da Serra', 4202503, 3964, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (680, 'Bom Jesus', 4202537, 2919, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (692, 'Bom Jesus do Oeste', 4202578, 2245, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (702, 'Bom Retiro', 4202602, 8378, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (741, 'Botuverá', 4202701, 5786, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (743, 'Braço do Norte', 4202800, 36426, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (744, 'Braço do Trombudo', 4202859, 4308, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (791, 'Brunópolis', 4202875, 2402, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (792, 'Brusque', 4202909, 158593, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (836, 'Caçador', 4203006, 76591, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (885, 'Caibi', 4203105, 6451, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (915, 'Calmon', 4203154, 3525, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (931, 'Camboriú', 4203204, 121040, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1053, 'Capão Alto', 4203253, 2636, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (958, 'Campo Alegre', 4203303, 13007, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (965, 'Campo Belo do Sul', 4203402, 7306, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (971, 'Campo Erê', 4203501, 9884, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (998, 'Campos Novos', 4203600, 39429, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1031, 'Canelinha', 4203709, 13819, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1040, 'Canoinhas', 4203808, 57169, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1072, 'Capinzal', 4203907, 24647, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1084, 'Capivari de Baixo', 4203956, 25226, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1187, 'Catanduvas', 4204004, 11126, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1207, 'Caxambu do Sul', 4204103, 4794, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1218, 'Celso Ramos', 4204152, 2868, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1239, 'Cerro Negro', 4204178, 3280, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1255, 'Chapadão do Lageado', 4204194, 3070, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1258, 'Chapecó', 4204202, 289170, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1293, 'Cocal do Sul', 4204251, 18295, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1351, 'Concórdia', 4204301, 88402, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1387, 'Cordilheira Alta', 4204350, 5305, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1405, 'Coronel Freitas', 4204400, 10626, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1410, 'Coronel Martins', 4204459, 1959, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1433, 'Corupá', 4204509, 16042, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1422, 'Correia Pinto', 4204558, 16341, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1453, 'Criciúma', 4204608, 229333, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1505, 'Cunha Porã', 4204707, 11276, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1506, 'Cunhataí', 4204756, 2078, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1513, 'Curitibanos', 4204806, 41964, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1549, 'Descanso', 4204905, 8610, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1567, 'Dionísio Cerqueira', 4205001, 15337, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1611, 'Dona Emma', 4205100, 4482, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1629, 'Doutor Pedrinho', 4205159, 3721, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1676, 'Entre Rios', 4205175, 3596, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1688, 'Ermo', 4205191, 2342, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1692, 'Erval Velho', 4205209, 5193, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1755, 'Faxinal dos Guedes', 4205308, 11588, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1798, 'Flor do Sertão', 4205357, 1886, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1816, 'Florianópolis', 4205407, 598370, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1828, 'Formosa do Sul', 4205431, 2759, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1834, 'Forquilhinha', 4205456, 35582, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1844, 'Fraiburgo', 4205506, 33969, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1867, 'Frei Rogério', 4205555, 2446, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1881, 'Galvão', 4205605, 3137, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1890, 'Garopaba', 4205704, 35153, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1893, 'Garuva', 4205803, 20313, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1894, 'Gaspar', 4205902, 79645, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1946, 'Governador Celso Ramos', 4206009, 18632, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1969, 'Grão-Pará', 4206108, 6407, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1972, 'Gravatal', 4206207, 13323, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (1977, 'Guabiruba', 4206306, 27195, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2007, 'Guaraciaba', 4206405, 11100, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2014, 'Guaramirim', 4206504, 52093, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2038, 'Guarujá do Sul', 4206603, 4888, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2040, 'Guatambú', 4206652, 9947, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2061, 'Herval d''Oeste', 4206702, 22271, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2094, 'Ibiam', 4206751, 2067, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2099, 'Ibicaré', 4206801, 3287, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2114, 'Ibirama', 4206900, 21132, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2131, 'Içara', 4207007, 64717, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2175, 'Ilhota', 4207106, 19048, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2179, 'Imaruí', 4207205, 12171, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2183, 'Imbituba', 4207304, 58381, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2185, 'Imbuia', 4207403, 6166, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2194, 'Indaial', 4207502, 79523, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2219, 'Iomerê', 4207577, 2981, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2235, 'Ipira', 4207601, 4614, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2247, 'Iporã do Oeste', 4207650, 9846, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2251, 'Ipuaçu', 4207684, 8218, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2257, 'Ipumirim', 4207700, 8177, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2263, 'Iraceminha', 4207759, 3958, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2269, 'Irani', 4207809, 10622, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2275, 'Irati', 4207858, 2096, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2279, 'Irineópolis', 4207908, 10416, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2284, 'Itá', 4208005, 7430, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2322, 'Itaiópolis', 4208104, 23063, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2330, 'Itajaí', 4208203, 302247, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2369, 'Itapema', 4208302, 88842, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2382, 'Itapiranga', 4208401, 17388, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2390, 'Itapoá', 4208450, 37488, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2450, 'Ituporanga', 4208500, 28897, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2465, 'Jaborá', 4208609, 4486, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2482, 'Jacinto Machado', 4208708, 10833, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2506, 'Jaguaruna', 4208807, 21850, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2537, 'Jaraguá do Sul', 4208906, 203204, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2549, 'Jardinópolis', 4208955, 1811, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2586, 'Joaçaba', 4209003, 32103, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2609, 'Joinville', 4209102, 673980, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2612, 'José Boiteux', 4209151, 6539, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2648, 'Jupiá', 4209177, 2744, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2672, 'Lacerdópolis', 4209201, 2307, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2678, 'Lages', 4209300, 173278, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2720, 'Laguna', 4209409, 44126, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2727, 'Lajeado Grande', 4209458, 1804, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2752, 'Laurentino', 4209508, 8764, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2754, 'Lauro Müller', 4209607, 14633, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2762, 'Lebon Régis', 4209706, 11547, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2767, 'Leoberto Leal', 4209805, 3383, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2785, 'Lindóia do Sul', 4209854, 4597, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2798, 'Lontras', 4209904, 14066, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2816, 'Luiz Alves', 4210001, 12363, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2825, 'Luzerna', 4210035, 5970, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2848, 'Macieira', 4210050, 1792, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2858, 'Mafra', 4210100, 57501, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2868, 'Major Gercino', 4210209, 3248, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2871, 'Major Vieira', 4210308, 7540, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2917, 'Maracajá', 4210407, 8478, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2935, 'Maravilha', 4210506, 31318, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2949, 'Marema', 4210555, 2220, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (2992, 'Massaranduba', 4210605, 18344, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3021, 'Matos Costa', 4210704, 2787, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3042, 'Meleiro', 4210803, 7129, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3101, 'Mirim Doce', 4210852, 2546, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3107, 'Modelo', 4210902, 4162, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3122, 'Mondaí', 4211009, 10196, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3148, 'Monte Carlo', 4211058, 9201, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3150, 'Monte Castelo', 4211108, 7708, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3187, 'Morro da Fumaça', 4211207, 19708, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3192, 'Morro Grande', 4211256, 3108, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3248, 'Navegantes', 4211306, 98421, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3317, 'Nova Erechim', 4211405, 5553, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3338, 'Nova Itaberaba', 4211454, 4696, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3384, 'Nova Trento', 4211504, 14536, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3390, 'Nova Veneza', 4211603, 14042, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3404, 'Novo Horizonte', 4211652, 2652, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3465, 'Orleans', 4211702, 24901, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3474, 'Otacílio Costa', 4211751, 17965, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3481, 'Ouro', 4211801, 7033, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3490, 'Ouro Verde', 4211850, 2188, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3512, 'Paial', 4211876, 2022, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3516, 'Painel', 4211892, 2201, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3525, 'Palhoça', 4211900, 261287, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3527, 'Palma Sola', 4212007, 7684, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3536, 'Palmeira', 4212056, 2675, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3554, 'Palmitos', 4212106, 15750, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3565, 'Papanduva', 4212205, 19869, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3580, 'Paraíso', 4212239, 4412, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3639, 'Passo de Torres', 4212254, 15421, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3643, 'Passos Maia', 4212270, 3964, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3678, 'Paulo Lopes', 4212304, 10093, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3708, 'Pedras Grandes', 4212403, 4371, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3739, 'Penha', 4212502, 37775, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3752, 'Peritiba', 4212601, 3041, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3760, 'Pescaria Brava', 4212650, 10696, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3763, 'Petrolândia', 4212700, 7041, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (471, 'Balneário Piçarras', 4212809, 31604, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3809, 'Pinhalzinho', 4212908, 24419, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3817, 'Pinheiro Preto', 4213005, 3662, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3856, 'Piratuba', 4213104, 6233, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3882, 'Planalto Alegre', 4213153, 3085, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3906, 'Pomerode', 4213203, 37602, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3919, 'Ponte Alta', 4213302, 4350, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3921, 'Ponte Alta do Norte', 4213351, 3234, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3926, 'Ponte Serrada', 4213401, 10708, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3954, 'Porto Belo', 4213500, 32615, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3977, 'Porto União', 4213609, 33657, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (3993, 'Pouso Redondo', 4213708, 18270, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4002, 'Praia Grande', 4213807, 8788, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4015, 'Presidente Castello Branco', 4213906, 1700, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4021, 'Presidente Getúlio', 4214003, 22226, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4031, 'Presidente Nereu', 4214102, 2349, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4044, 'Princesa', 4214151, 3080, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4081, 'Quilombo', 4214201, 11502, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4105, 'Rancho Queimado', 4214300, 3533, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4203, 'Rio das Antas', 4214409, 6405, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4210, 'Rio do Campo', 4214508, 6663, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4212, 'Rio do Oeste', 4214607, 8160, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4218, 'Rio dos Cedros', 4214706, 11247, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4215, 'Rio do Sul', 4214805, 78666, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4222, 'Rio Fortuna', 4214904, 5081, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4229, 'Rio Negrinho', 4215000, 40096, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4243, 'Rio Rufino', 4215059, 2426, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4251, 'Riqueza', 4215075, 4821, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4257, 'Rodeio', 4215109, 13665, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4309, 'Salete', 4215307, 7659, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4323, 'Saltinho', 4215356, 3575, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4332, 'Salto Veloso', 4215406, 4508, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4343, 'Sangão', 4215455, 14022, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4360, 'Santa Cecília', 4215505, 15734, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4399, 'Santa Helena', 4215554, 2480, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4470, 'Santa Rosa de Lima', 4215604, 2137, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4475, 'Santa Rosa do Sul', 4215653, 10595, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4485, 'Santa Terezinha', 4215679, 7955, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4490, 'Santa Terezinha do Progresso', 4215687, 2506, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4528, 'Santiago do Sul', 4215695, 1749, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4531, 'Santo Amaro da Imperatriz', 4215703, 30790, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4596, 'São Bernardino', 4215752, 2715, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4592, 'São Bento do Sul', 4215802, 88401, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4599, 'São Bonifácio', 4215901, 2977, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4608, 'São Carlos', 4216008, 10413, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4611, 'São Cristóvão do Sul', 4216057, 6586, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4614, 'São Domingos', 4216107, 9330, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4658, 'São Francisco do Sul', 4216206, 57649, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4717, 'São João do Oeste', 4216255, 6492, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4685, 'São João Batista', 4216305, 35926, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4712, 'São João do Itaperiú', 4216354, 4920, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4728, 'São João do Sul', 4216404, 9428, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4734, 'São Joaquim', 4216503, 27109, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4742, 'São José', 4216602, 301218, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4770, 'São José do Cedro', 4216701, 14597, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4771, 'São José do Cerrito', 4216800, 8658, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4807, 'São Lourenço do Oeste', 4216909, 26340, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4810, 'São Ludgero', 4217006, 14667, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4826, 'São Martinho', 4217105, 3539, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4834, 'São Miguel da Boa Vista', 4217154, 1766, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4846, 'São Miguel do Oeste', 4217204, 48490, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4866, 'São Pedro de Alcântara', 4217253, 6272, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4948, 'Saudades', 4217303, 10922, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4950, 'Schroeder', 4217402, 22098, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4952, 'Seara', 4217501, 19633, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (4994, 'Serra Alta', 4217550, 3374, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5044, 'Siderópolis', 4217600, 14223, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5086, 'Sombrio', 4217709, 32040, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5099, 'Sul Brasil', 4217758, 2907, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5129, 'Taió', 4217808, 19003, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5142, 'Tangará', 4217907, 8100, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5234, 'Tigrinhos', 4217956, 2589, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5235, 'Tijucas', 4218004, 60560, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5239, 'Timbé do Sul', 4218103, 5512, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5241, 'Timbó', 4218202, 50613, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5242, 'Timbó Grande', 4218251, 7536, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5281, 'Três Barras', 4218301, 20674, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5296, 'Treviso', 4218350, 3939, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5297, 'Treze de Maio', 4218400, 7679, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5298, 'Treze Tílias', 4218509, 9749, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5308, 'Trombudo Central', 4218608, 7661, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5309, 'Tubarão', 4218707, 117924, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5317, 'Tunápolis', 4218756, 5108, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5344, 'Turvo', 4218806, 13713, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5383, 'União do Oeste', 4218855, 2784, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5399, 'Urubici', 4218905, 11079, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5410, 'Urupema', 4218954, 2771, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5412, 'Urussanga', 4219002, 21539, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5431, 'Vargeão', 4219101, 3729, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5432, 'Vargem', 4219150, 2595, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5437, 'Vargem Bonita', 4219176, 4579, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5500, 'Vidal Ramos', 4219200, 6263, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5501, 'Videira', 4219309, 59839, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5534, 'Vitor Meireles', 4219358, 5524, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5557, 'Witmarsum', 4219408, 4569, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5561, 'Xanxerê', 4219507, 55573, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5563, 'Xavantina', 4219606, 3462, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5564, 'Xaxim', 4219705, 35058, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (5571, 'Zortéa', 4219853, 4342, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (473, 'Balneário Rincão', 4220000, 18155, 0, 22, NULL);
INSERT INTO public.geo_municipios VALUES (26, 'Aceguá', 4300034, 4251, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (63, 'Água Santa', 4300059, 4003, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (77, 'Agudo', 4300109, 16347, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (87, 'Ajuricaba', 4300208, 6843, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (103, 'Alecrim', 4300307, 6219, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (105, 'Alegrete', 4300406, 74285, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (107, 'Alegria', 4300455, 3705, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (127, 'Almirante Tamandaré do Sul', 4300471, 2007, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (130, 'Alpestre', 4300505, 7235, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (143, 'Alto Alegre', 4300554, 1837, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (153, 'Alto Feliz', 4300570, 3145, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (180, 'Alvorada', 4300604, 194061, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (192, 'Amaral Ferrador', 4300638, 5384, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (204, 'Ametista do Sul', 4300646, 7813, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (233, 'André da Rocha', 4300661, 1156, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (255, 'Anta Gorda', 4300703, 6080, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (268, 'Antônio Prado', 4300802, 13332, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (326, 'Arambaré', 4300851, 4215, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (348, 'Araricá', 4300877, 8831, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (355, 'Aratiba', 4300901, 6618, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (395, 'Arroio do Meio', 4301008, 22524, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (397, 'Arroio do Sal', 4301057, 11419, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (396, 'Arroio do Padre', 4301073, 2650, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (399, 'Arroio dos Ratos', 4301107, 14934, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (398, 'Arroio do Tigre', 4301206, 12290, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (400, 'Arroio Grande', 4301305, 17879, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (406, 'Arvorezinha', 4301404, 10547, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (429, 'Augusto Pestana', 4301503, 7303, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (430, 'Áurea', 4301552, 3458, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (454, 'Bagé', 4301602, 121929, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (472, 'Balneário Pinhal', 4301636, 15413, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (489, 'Barão', 4301651, 6496, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (492, 'Barão de Cotegipe', 4301701, 7320, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (496, 'Barão do Triunfo', 4301750, 5972, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (539, 'Barracão', 4301800, 4915, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (524, 'Barra do Guarita', 4301859, 3231, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (529, 'Barra do Quaraí', 4301875, 4340, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (530, 'Barra do Ribeiro', 4301909, 12476, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (531, 'Barra do Rio Azul', 4301925, 1721, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (535, 'Barra Funda', 4301958, 2557, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (558, 'Barros Cassal', 4302006, 9424, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (605, 'Benjamin Constant do Sul', 4302055, 2118, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (608, 'Bento Gonçalves', 4302105, 127980, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (648, 'Boa Vista das Missões', 4302154, 1968, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (649, 'Boa Vista do Buricá', 4302204, 7129, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (650, 'Boa Vista do Cadeado', 4302220, 2269, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (652, 'Boa Vista do Incra', 4302238, 2314, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (654, 'Boa Vista do Sul', 4302253, 2815, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (681, 'Bom Jesus', 4302303, 11429, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (698, 'Bom Princípio', 4302352, 13665, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (700, 'Bom Progresso', 4302378, 2132, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (703, 'Bom Retiro do Sul', 4302402, 12587, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (724, 'Boqueirão do Leão', 4302451, 6202, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (736, 'Bossoroca', 4302501, 5978, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (742, 'Bozano', 4302584, 2195, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (745, 'Braga', 4302600, 3322, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (785, 'Brochier', 4302659, 5083, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (818, 'Butiá', 4302709, 19421, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (838, 'Caçapava do Sul', 4302808, 33501, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (840, 'Cacequi', 4302907, 11299, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (850, 'Cachoeira do Sul', 4303004, 82222, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (857, 'Cachoeirinha', 4303103, 141506, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (865, 'Cacique Doble', 4303202, 4692, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (884, 'Caibaté', 4303301, 4795, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (886, 'Caiçara', 4303400, 4931, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (924, 'Camaquã', 4303509, 63961, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (926, 'Camargo', 4303558, 3060, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (928, 'Cambará do Sul', 4303608, 6490, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (942, 'Campestre da Serra', 4303673, 3311, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (946, 'Campina das Missões', 4303707, 5999, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (956, 'Campinas do Sul', 4303806, 5388, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (966, 'Campo Bom', 4303905, 64720, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (985, 'Campo Novo', 4304002, 5063, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (992, 'Campos Borges', 4304101, 3695, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1020, 'Candelária', 4304200, 29775, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1023, 'Cândido Godói', 4304309, 6419, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1028, 'Candiota', 4304358, 11012, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1030, 'Canela', 4304408, 50717, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1033, 'Canguçu', 4304507, 50968, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1039, 'Canoas', 4304606, 359845, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1049, 'Canudos do Vale', 4304614, 1686, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1055, 'Capão Bonito do Sul', 4304622, 1769, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1056, 'Capão da Canoa', 4304630, 66237, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1057, 'Capão do Cipó', 4304655, 3187, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1058, 'Capão do Leão', 4304663, 27416, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1085, 'Capivari do Sul', 4304671, 4080, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1062, 'Capela de Santana', 4304689, 11424, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1075, 'Capitão', 4304697, 2994, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1108, 'Carazinho', 4304705, 63671, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1089, 'Caraá', 4304713, 7555, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1127, 'Carlos Barbosa', 4304804, 31586, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1129, 'Carlos Gomes', 4304853, 1384, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1162, 'Casca', 4304903, 9698, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1167, 'Caseiros', 4304952, 3064, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1197, 'Catuípe', 4305009, 8834, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1209, 'Caxias do Sul', 4305108, 479604, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1219, 'Centenário', 4305116, 2777, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1232, 'Cerrito', 4305124, 5909, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1234, 'Cerro Branco', 4305132, 3859, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1236, 'Cerro Grande', 4305157, 2428, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1237, 'Cerro Grande do Sul', 4305173, 9333, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1238, 'Cerro Largo', 4305207, 14015, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1248, 'Chapada', 4305306, 9751, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1260, 'Charqueadas', 4305355, 36110, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1261, 'Charrua', 4305371, 2800, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1266, 'Chiapetta', 4305405, 3991, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1271, 'Chuí', 4305439, 6409, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1273, 'Chuvisca', 4305447, 4682, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1279, 'Cidreira', 4305454, 17584, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1282, 'Ciríaco', 4305504, 4208, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1308, 'Colinas', 4305587, 2474, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1320, 'Colorado', 4305603, 3316, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1358, 'Condor', 4305702, 6538, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1373, 'Constantina', 4305801, 10631, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1378, 'Coqueiro Baixo', 4305835, 1308, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1380, 'Coqueiros do Sul', 4305850, 2248, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1400, 'Coronel Barros', 4305871, 2896, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1401, 'Coronel Bicaco', 4305900, 6214, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1413, 'Coronel Pilar', 4305934, 1637, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1441, 'Cotiporã', 4305959, 3926, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1445, 'Coxilha', 4305975, 2718, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1456, 'Crissiumal', 4306007, 13116, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1459, 'Cristal', 4306056, 7455, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1460, 'Cristal do Sul', 4306072, 2745, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1477, 'Cruz Alta', 4306106, 60453, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1482, 'Cruzaltense', 4306130, 1650, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1488, 'Cruzeiro do Sul', 4306205, 12574, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1536, 'David Canabarro', 4306304, 4400, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1547, 'Derrubadas', 4306320, 2793, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1554, 'Dezesseis de Novembro', 4306353, 2540, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1564, 'Dilermando de Aguiar', 4306379, 2856, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1586, 'Dois Irmãos', 4306403, 31805, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1587, 'Dois Irmãos das Missões', 4306429, 2132, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1590, 'Dois Lajeados', 4306452, 3156, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1600, 'Dom Feliciano', 4306502, 13279, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1606, 'Dom Pedro de Alcântara', 4306551, 2617, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1604, 'Dom Pedrito', 4306601, 38080, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1613, 'Dona Francisca', 4306700, 3133, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1628, 'Doutor Maurício Cardoso', 4306734, 4533, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1630, 'Doutor Ricardo', 4306759, 1924, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1651, 'Eldorado do Sul', 4306767, 41013, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1663, 'Encantado', 4306809, 23521, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1666, 'Encruzilhada do Sul', 4306908, 24275, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1673, 'Engenho Velho', 4306924, 1315, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1680, 'Entre-Ijuís', 4306932, 9368, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1679, 'Entre Rios do Sul', 4306957, 2727, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1684, 'Erebango', 4306973, 3122, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1685, 'Erechim', 4307005, 109610, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1689, 'Ernestina', 4307054, 3097, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2060, 'Herval', 4307104, 6302, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1690, 'Erval Grande', 4307203, 5027, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1691, 'Erval Seco', 4307302, 6891, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1695, 'Esmeralda', 4307401, 3264, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1699, 'Esperança do Sul', 4307450, 3293, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1712, 'Espumoso', 4307500, 15478, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1713, 'Estação', 4307559, 5685, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1715, 'Estância Velha', 4307609, 49500, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1716, 'Esteio', 4307708, 78143, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1720, 'Estrela', 4307807, 33263, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1728, 'Estrela Velha', 4307815, 3115, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1731, 'Eugênio de Castro', 4307831, 2683, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1740, 'Fagundes Varela', 4307864, 2620, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1747, 'Farroupilha', 4307906, 72553, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1754, 'Faxinal do Soturno', 4308003, 6846, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1756, 'Faxinalzinho', 4308052, 2572, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1759, 'Fazenda Vilanova', 4308078, 4405, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1771, 'Feliz', 4308102, 13994, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1804, 'Flores da Cunha', 4308201, 32015, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1815, 'Floriano Peixoto', 4308250, 1690, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1821, 'Fontoura Xavier', 4308300, 9710, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1823, 'Formigueiro', 4308409, 6527, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1832, 'Forquetinha', 4308433, 2441, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1838, 'Fortaleza dos Valos', 4308458, 4569, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1860, 'Frederico Westphalen', 4308508, 33726, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1889, 'Garibaldi', 4308607, 35563, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1892, 'Garruchos', 4308656, 2724, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1897, 'Gaurama', 4308706, 5778, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1901, 'General Câmara', 4308805, 7743, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1907, 'Gentil', 4308854, 1784, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1910, 'Getúlio Vargas', 4308904, 16956, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1913, 'Giruá', 4309001, 16273, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1920, 'Glorinha', 4309050, 7851, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1961, 'Gramado', 4309100, 41706, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1962, 'Gramado dos Loureiros', 4309126, 2047, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1963, 'Gramado Xavier', 4309159, 3350, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1971, 'Gravataí', 4309209, 275432, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1976, 'Guabiju', 4309258, 1441, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (1980, 'Guaíba', 4309308, 95946, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2000, 'Guaporé', 4309407, 26168, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2017, 'Guarani das Missões', 4309506, 7547, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2055, 'Harmonia', 4309555, 5535, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2062, 'Herveiras', 4309571, 2604, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2069, 'Horizontina', 4309605, 19252, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2072, 'Hulha Negra', 4309654, 6102, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2073, 'Humaitá', 4309704, 4772, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2084, 'Ibarama', 4309753, 3787, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2092, 'Ibiaçá', 4309803, 4617, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2112, 'Ibiraiaras', 4309902, 6827, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2117, 'Ibirapuitã', 4309951, 3788, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2121, 'Ibirubá', 4310009, 22106, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2156, 'Igrejinha', 4310108, 34777, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2167, 'Ijuí', 4310207, 87849, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2177, 'Ilópolis', 4310306, 4245, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2181, 'Imbé', 4310330, 28029, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2186, 'Imigrante', 4310363, 3149, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2196, 'Independência', 4310405, 6557, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2208, 'Inhacorá', 4310413, 2047, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2228, 'Ipê', 4310439, 5490, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2241, 'Ipiranga do Sul', 4310462, 1748, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2264, 'Iraí', 4310504, 7631, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2285, 'Itaara', 4310538, 5712, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2305, 'Itacurubi', 4310553, 3038, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2399, 'Itapuca', 4310579, 1963, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2405, 'Itaqui', 4310603, 36811, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2414, 'Itati', 4310652, 2696, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2418, 'Itatiba do Sul', 4310702, 3240, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2462, 'Ivorá', 4310751, 1962, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2463, 'Ivoti', 4310801, 23567, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2469, 'Jaboticaba', 4310850, 3847, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2487, 'Jacuizinho', 4310876, 2066, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2490, 'Jacutinga', 4310900, 3398, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2495, 'Jaguarão', 4311007, 27396, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2499, 'Jaguari', 4311106, 10771, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2535, 'Jaquirana', 4311122, 3751, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2550, 'Jari', 4311130, 3412, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2608, 'Jóia', 4311155, 7294, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2636, 'Júlio de Castilhos', 4311205, 18545, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2685, 'Lagoa Bonita do Sul', 4311239, 2283, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2717, 'Lagoão', 4311254, 5421, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2704, 'Lagoa dos Três Cantos', 4311270, 1781, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2716, 'Lagoa Vermelha', 4311304, 28622, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2724, 'Lajeado', 4311403, 96883, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2726, 'Lajeado do Bugre', 4311429, 2661, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2759, 'Lavras do Sul', 4311502, 7290, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2771, 'Liberato Salzano', 4311601, 4845, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2786, 'Lindolfo Collor', 4311627, 6420, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2787, 'Linha Nova', 4311643, 1721, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2844, 'Machadinho', 4311700, 5867, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2832, 'Maçambará', 4311718, 4485, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2883, 'Mampituba', 4311734, 3203, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2904, 'Manoel Viana', 4311759, 6915, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2909, 'Maquiné', 4311775, 7593, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2930, 'Maratá', 4311791, 2521, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2932, 'Marau', 4311809, 46750, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2939, 'Marcelino Ramos', 4311908, 4382, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2955, 'Mariana Pimentel', 4311981, 4002, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2956, 'Mariano Moro', 4312005, 1884, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2978, 'Marques de Souza', 4312054, 4050, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (2993, 'Mata', 4312104, 4782, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3013, 'Mato Castelhano', 4312138, 2611, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3015, 'Mato Leitão', 4312153, 5001, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3016, 'Mato Queimado', 4312179, 1833, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3035, 'Maximiliano de Almeida', 4312203, 4251, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3070, 'Minas do Leão', 4312252, 7661, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3084, 'Miraguaí', 4312302, 4501, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3133, 'Montauri', 4312351, 1530, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3141, 'Monte Alegre dos Campos', 4312377, 3251, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3147, 'Monte Belo do Sul', 4312385, 2608, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3165, 'Montenegro', 4312401, 66353, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3178, 'Mormaço', 4312427, 2796, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3183, 'Morrinhos do Sul', 4312443, 3133, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3193, 'Morro Redondo', 4312450, 6168, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3194, 'Morro Reuter', 4312476, 6167, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3200, 'Mostardas', 4312500, 12347, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3207, 'Muçum', 4312609, 4692, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3210, 'Muitos Capões', 4312617, 2937, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3211, 'Muliterno', 4312625, 1754, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3238, 'Não-Me-Toque', 4312658, 18335, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3265, 'Nicolau Vergueiro', 4312674, 1982, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3276, 'Nonoai', 4312708, 14074, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3291, 'Nova Alvorada', 4312757, 3229, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3296, 'Nova Araçá', 4312807, 5098, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3300, 'Nova Bassano', 4312906, 9867, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3302, 'Nova Boa Vista', 4312955, 2089, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3305, 'Nova Bréscia', 4313003, 3104, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3310, 'Nova Candelária', 4313011, 3138, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3321, 'Nova Esperança do Sul', 4313037, 4976, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3331, 'Nova Hartz', 4313060, 20559, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3360, 'Nova Pádua', 4313086, 2389, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3361, 'Nova Palma', 4313102, 5676, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3363, 'Nova Petrópolis', 4313201, 23934, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3366, 'Nova Prata', 4313300, 26638, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3368, 'Nova Ramada', 4313334, 2198, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3372, 'Nova Roma do Sul', 4313359, 3545, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3377, 'Nova Santa Rita', 4313375, 30190, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3400, 'Novo Cabrais', 4313391, 3633, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3403, 'Novo Hamburgo', 4313409, 235801, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3413, 'Novo Machado', 4313425, 3238, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3424, 'Novo Tiradentes', 4313441, 2187, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3426, 'Novo Xingu', 4313466, 1677, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3398, 'Novo Barreiro', 4313490, 4375, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3472, 'Osório', 4313508, 49000, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3514, 'Paim Filho', 4313607, 3685, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3530, 'Palmares do Sul', 4313656, 13190, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3537, 'Palmeira das Missões', 4313706, 34227, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3553, 'Palmitinho', 4313805, 8042, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3558, 'Panambi', 4313904, 45103, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3562, 'Pantano Grande', 4313953, 10443, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3574, 'Paraí', 4314001, 7362, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3583, 'Paraíso do Sul', 4314027, 6620, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3612, 'Pareci Novo', 4314035, 4441, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3626, 'Parobé', 4314050, 53569, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3629, 'Passa Sete', 4314068, 4024, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3640, 'Passo do Sobrado', 4314076, 6155, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3641, 'Passo Fundo', 4314100, 214815, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3674, 'Paulo Bento', 4314134, 2188, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3681, 'Paverama', 4314159, 8146, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3705, 'Pedras Altas', 4314175, 2099, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3725, 'Pedro Osório', 4314209, 7631, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3732, 'Pejuçara', 4314308, 3817, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3733, 'Pelotas', 4314407, 336150, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3772, 'Picada Café', 4314423, 5473, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3804, 'Pinhal', 4314456, 3039, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3805, 'Pinhal da Serra', 4314464, 2300, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3807, 'Pinhal Grande', 4314472, 3861, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3814, 'Pinheirinho do Vale', 4314498, 4638, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3816, 'Pinheiro Machado', 4314506, 11394, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3820, 'Pinto Bandeira', 4314548, 2785, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3847, 'Pirapó', 4314555, 2255, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3854, 'Piratini', 4314605, 17770, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3881, 'Planalto', 4314704, 10625, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3892, 'Poço das Antas', 4314753, 2224, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3918, 'Pontão', 4314779, 3345, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3925, 'Ponte Preta', 4314787, 1602, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3940, 'Portão', 4314803, 35274, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3948, 'Porto Alegre', 4314902, 1388791, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3968, 'Porto Lucena', 4315008, 4413, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3969, 'Porto Mauá', 4315057, 2173, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3979, 'Porto Vera Cruz', 4315073, 1582, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3982, 'Porto Xavier', 4315107, 10127, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (3992, 'Pouso Novo', 4315131, 1771, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4028, 'Presidente Lucena', 4315149, 3166, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4047, 'Progresso', 4315156, 5423, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4050, 'Protásio Alves', 4315172, 2070, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4055, 'Putinga', 4315206, 3809, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4058, 'Quaraí', 4315305, 23995, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4066, 'Quatro Irmãos', 4315313, 1577, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4079, 'Quevedos', 4315321, 2553, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4084, 'Quinze de Novembro', 4315354, 4003, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4118, 'Redentora', 4315404, 9931, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4124, 'Relvado', 4315453, 1825, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4137, 'Restinga Sêca', 4315503, 15205, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4219, 'Rio dos Índios', 4315552, 2866, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4223, 'Rio Grande', 4315602, 198935, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4235, 'Rio Pardo', 4315701, 35641, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4250, 'Riozinho', 4315750, 4574, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4254, 'Roca Sales', 4315800, 10646, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4258, 'Rodeio Bonito', 4315909, 6831, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4263, 'Rolador', 4315958, 2330, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4265, 'Rolante', 4316006, 21753, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4270, 'Ronda Alta', 4316105, 9969, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4271, 'Rondinha', 4316204, 5078, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4276, 'Roque Gonzales', 4316303, 6692, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4283, 'Rosário do Sul', 4316402, 37673, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4302, 'Sagrada Família', 4316428, 2528, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4305, 'Saldanha Marinho', 4316436, 2619, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4329, 'Salto do Jacuí', 4316451, 10357, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4334, 'Salvador das Missões', 4316477, 2955, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4335, 'Salvador do Sul', 4316501, 7184, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4339, 'Sananduva', 4316600, 16770, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4354, 'Santa Bárbara do Sul', 4316709, 8268, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4363, 'Santa Cecília do Sul', 4316733, 1710, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4364, 'Santa Clara do Sul', 4316758, 7080, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4384, 'Santa Cruz do Sul', 4316808, 138273, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4430, 'Santa Maria', 4316907, 282397, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4439, 'Santa Maria do Herval', 4316956, 6486, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4429, 'Santa Margarida do Sul', 4316972, 2661, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4497, 'Santana da Boa Vista', 4317004, 7128, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4512, 'Sant''Ana do Livramento', 4317103, 87330, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4467, 'Santa Rosa', 4317202, 79489, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4480, 'Santa Tereza', 4317251, 1529, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4493, 'Santa Vitória do Palmar', 4317301, 31965, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4527, 'Santiago', 4317400, 50336, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4537, 'Santo Ângelo', 4317509, 79146, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4562, 'Santo Antônio do Palma', 4317558, 2134, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4541, 'Santo Antônio da Patrulha', 4317608, 44431, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4543, 'Santo Antônio das Missões', 4317707, 10485, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4565, 'Santo Antônio do Planalto', 4317756, 2138, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4572, 'Santo Augusto', 4317806, 14196, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4573, 'Santo Cristo', 4317905, 15667, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4576, 'Santo Expedito do Sul', 4317954, 2395, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4600, 'São Borja', 4318002, 61311, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4626, 'São Domingos do Sul', 4318051, 2806, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4643, 'São Francisco de Assis', 4318101, 17934, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4648, 'São Francisco de Paula', 4318200, 22388, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4659, 'São Gabriel', 4318309, 60090, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4680, 'São Jerônimo', 4318408, 21412, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4698, 'São João da Urtiga', 4318424, 4546, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4724, 'São João do Polêsine', 4318432, 2708, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4738, 'São Jorge', 4318440, 2976, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4754, 'São José das Missões', 4318457, 2399, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4776, 'São José do Herval', 4318465, 1931, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4777, 'São José do Hortêncio', 4318481, 4555, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4778, 'São José do Inhacorá', 4318499, 2466, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4782, 'São José do Norte', 4318507, 26248, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4783, 'São José do Ouro', 4318606, 6978, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4792, 'São José do Sul', 4318614, 2443, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4795, 'São José dos Ausentes', 4318622, 4295, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4803, 'São Leopoldo', 4318705, 225738, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4809, 'São Lourenço do Sul', 4318804, 43278, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4820, 'São Luiz Gonzaga', 4318903, 35865, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4824, 'São Marcos', 4319000, 21549, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4825, 'São Martinho', 4319109, 5587, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4827, 'São Martinho da Serra', 4319125, 2908, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4836, 'São Miguel das Missões', 4319158, 7193, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4852, 'São Nicolau', 4319208, 5243, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4855, 'São Paulo das Missões', 4319307, 5943, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4863, 'São Pedro da Serra', 4319356, 3618, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4865, 'São Pedro das Missões', 4319364, 1790, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4867, 'São Pedro do Butiá', 4319372, 3142, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4873, 'São Pedro do Sul', 4319406, 15863, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4897, 'São Sebastião do Caí', 4319505, 24898, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4907, 'São Sepé', 4319604, 21551, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4915, 'São Valentim', 4319703, 3320, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4916, 'São Valentim do Sul', 4319711, 2255, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4918, 'São Valério do Sul', 4319737, 2593, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4919, 'São Vendelino', 4319752, 2309, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4924, 'São Vicente do Sul', 4319802, 8257, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4930, 'Sapiranga', 4319901, 77935, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4934, 'Sapucaia do Sul', 4320008, 136573, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4937, 'Sarandi', 4320107, 23374, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4957, 'Seberi', 4320206, 12325, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4958, 'Sede Nova', 4320230, 2750, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4959, 'Segredo', 4320263, 6098, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4960, 'Selbach', 4320305, 5223, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4979, 'Senador Salgado Filho', 4320321, 2725, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4985, 'Sentinela do Sul', 4320354, 5424, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4987, 'Serafina Corrêa', 4320404, 17407, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (4990, 'Sério', 4320453, 2089, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5032, 'Sertão', 4320503, 5630, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5033, 'Sertão Santana', 4320552, 5989, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5037, 'Sete de Setembro', 4320578, 1881, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5041, 'Severiano de Almeida', 4320602, 3463, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5050, 'Silveira Martins', 4320651, 2056, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5062, 'Sinimbu', 4320677, 8684, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5074, 'Sobradinho', 4320701, 14512, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5082, 'Soledade', 4320800, 30958, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5108, 'Tabaí', 4320859, 4569, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5153, 'Tapejara', 4320909, 25257, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5155, 'Tapera', 4321006, 10824, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5158, 'Tapes', 4321105, 14919, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5166, 'Taquara', 4321204, 54353, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5171, 'Taquari', 4321303, 25963, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5176, 'Taquaruçu do Sul', 4321329, 3192, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5188, 'Tavares', 4321352, 5319, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5202, 'Tenente Portela', 4321402, 14820, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5218, 'Terra de Areia', 4321436, 10575, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5227, 'Teutônia', 4321451, 34024, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5246, 'Tio Hugo', 4321469, 3363, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5248, 'Tiradentes do Sul', 4321477, 5188, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5264, 'Toropi', 4321493, 2594, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5266, 'Torres', 4321501, 43346, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5276, 'Tramandaí', 4321600, 56432, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5277, 'Travesseiro', 4321626, 2192, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5280, 'Três Arroios', 4321634, 2636, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5283, 'Três Cachoeiras', 4321667, 11224, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5285, 'Três Coroas', 4321709, 24428, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5286, 'Três de Maio', 4321808, 25466, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5287, 'Três Forquilhas', 4321832, 2813, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5291, 'Três Palmeiras', 4321857, 4829, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5292, 'Três Passos', 4321907, 26304, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5301, 'Trindade do Sul', 4321956, 7785, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5302, 'Triunfo', 4322004, 28435, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5312, 'Tucunduva', 4322103, 5646, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5318, 'Tunas', 4322152, 3732, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5325, 'Tupanci do Sul', 4322186, 1396, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5326, 'Tupanciretã', 4322202, 20324, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5327, 'Tupandi', 4322251, 5172, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5328, 'Tuparendi', 4322301, 8535, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5339, 'Turuçu', 4322327, 3488, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5362, 'Ubiretama', 4322343, 2025, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5380, 'União da Serra', 4322350, 1183, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5388, 'Unistalda', 4322376, 2047, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5407, 'Uruguaiana', 4322400, 120818, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5415, 'Vacaria', 4322509, 66147, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5421, 'Vale Verde', 4322525, 3213, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5419, 'Vale do Sol', 4322533, 10069, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5420, 'Vale Real', 4322541, 6223, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5430, 'Vanini', 4322558, 2047, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5462, 'Venâncio Aires', 4322608, 70842, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5468, 'Vera Cruz', 4322707, 27671, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5474, 'Veranópolis', 4322806, 24554, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5485, 'Vespasiano Corrêa', 4322855, 1851, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5486, 'Viadutos', 4322905, 4847, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5487, 'Viamão', 4323002, 231994, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5492, 'Vicente Dutra', 4323101, 4741, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5499, 'Victor Graeff', 4323200, 2825, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5508, 'Vila Flores', 4323309, 3741, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5509, 'Vila Lângaro', 4323358, 2121, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5510, 'Vila Maria', 4323408, 4515, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5512, 'Vila Nova do Sul', 4323457, 3932, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5529, 'Vista Alegre', 4323507, 2710, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5531, 'Vista Alegre do Prata', 4323606, 1624, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5532, 'Vista Gaúcha', 4323705, 2843, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5538, 'Vitória das Missões', 4323754, 3316, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5556, 'Westfália', 4323770, 3223, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (5560, 'Xangri-lá', 4323804, 16949, 0, 23, NULL);
INSERT INTO public.geo_municipios VALUES (53, 'Água Clara', 5000203, 18143, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (100, 'Alcinópolis', 5000252, 4651, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (187, 'Amambai', 5000609, 42071, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (224, 'Anastácio', 5000708, 24820, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (225, 'Anaurilândia', 5000807, 7643, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (237, 'Angélica', 5000856, 11408, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (265, 'Antônio João', 5000906, 9790, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (275, 'Aparecida do Taboado', 5001003, 30189, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (291, 'Aquidauana', 5001102, 48810, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (324, 'Aral Moreira', 5001243, 11163, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (484, 'Bandeirantes', 5001508, 8406, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (562, 'Bataguassu', 5001904, 24430, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (566, 'Batayporã', 5002001, 10935, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (573, 'Bela Vista', 5002100, 21800, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (666, 'Bodoquena', 5002159, 8923, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (719, 'Bonito', 5002209, 25294, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (752, 'Brasilândia', 5002308, 11826, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (821, 'Caarapó', 5002407, 33074, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (923, 'Camapuã', 5002605, 13935, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (976, 'Campo Grande', 5002704, 970843, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (1092, 'Caracol', 5002803, 5078, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (1173, 'Cassilândia', 5002902, 21581, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (1256, 'Chapadão do Sul', 5002951, 35384, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (1392, 'Corguinho', 5003108, 4890, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (1414, 'Coronel Sapucaia', 5003157, 14708, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (1427, 'Corumbá', 5003207, 96334, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (1438, 'Costa Rica', 5003256, 29292, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (1446, 'Coxim', 5003306, 33488, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (1545, 'Deodápolis', 5003454, 14419, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (1588, 'Dois Irmãos do Buriti', 5003488, 11570, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (1623, 'Douradina', 5003504, 5785, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (1626, 'Dourados', 5003702, 266950, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (1648, 'Eldorado', 5003751, 11612, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (1752, 'Fátima do Sul', 5003801, 21615, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (1789, 'Figueirão', 5003900, 3790, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (1917, 'Glória de Dourados', 5004007, 10856, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (2043, 'Guia Lopes da Laguna', 5004106, 10097, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (2163, 'Iguatemi', 5004304, 13906, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (2217, 'Inocência', 5004403, 8814, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (2392, 'Itaporã', 5004502, 25732, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (2406, 'Itaquiraí', 5004601, 20122, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (2460, 'Ivinhema', 5004700, 30371, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (2531, 'Japorã', 5004809, 8472, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (2538, 'Jaraguari', 5004908, 7533, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (2541, 'Jardim', 5005004, 24499, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (2556, 'Jateí', 5005103, 3573, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (2668, 'Juti', 5005152, 7122, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (2674, 'Ladário', 5005202, 24631, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (2721, 'Laguna Carapã', 5005251, 7060, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (2918, 'Maracaju', 5005400, 48564, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (3087, 'Miranda', 5005608, 26535, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (3216, 'Mundo Novo', 5005681, 20229, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (3249, 'Naviraí', 5005707, 53307, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (3270, 'Nioaque', 5005806, 13298, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (3292, 'Nova Alvorada do Sul', 5006002, 23747, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (3295, 'Nova Andradina', 5006200, 51081, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (3409, 'Novo Horizonte do Sul', 5006259, 4791, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (3581, 'Paraíso das Águas', 5006275, 5904, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (3593, 'Paranaíba', 5006309, 42728, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (3602, 'Paranhos', 5006358, 13412, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (3721, 'Pedro Gomes', 5006408, 6850, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (3912, 'Ponta Porã', 5006606, 99572, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (3970, 'Porto Murtinho', 5006903, 12584, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (4161, 'Ribas do Rio Pardo', 5007109, 24300, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (4197, 'Rio Brilhante', 5007208, 40880, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (4230, 'Rio Negro', 5007307, 4911, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (4247, 'Rio Verde de Mato Grosso', 5007406, 20513, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (4255, 'Rochedo', 5007505, 5494, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (4461, 'Santa Rita do Pardo', 5007554, 7156, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (4663, 'São Gabriel do Oeste', 5007695, 32696, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (5039, 'Sete Quedas', 5007703, 11343, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (4961, 'Selvíria', 5007802, 8834, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (5045, 'Sidrolândia', 5007901, 50079, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (5087, 'Sonora', 5007935, 14804, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (5124, 'Tacuru', 5007950, 11248, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (5177, 'Taquarussu', 5007976, 3748, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (5210, 'Terenos', 5008008, 18223, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (5289, 'Três Lagoas', 5008305, 145514, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (5493, 'Vicentina', 5008404, 6534, 0, 24, NULL);
INSERT INTO public.geo_municipios VALUES (28, 'Acorizal', 5100102, 4907, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (49, 'Água Boa', 5100201, 32876, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (132, 'Alta Floresta', 5100250, 63017, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (148, 'Alto Araguaia', 5100300, 17888, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (150, 'Alto Boa Vista', 5100359, 5966, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (154, 'Alto Garças', 5100409, 14201, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (158, 'Alto Paraguai', 5100508, 7335, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (168, 'Alto Taquari', 5100607, 12136, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (279, 'Apiacás', 5100805, 8693, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (315, 'Araguaiana', 5101001, 4059, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (317, 'Araguainha', 5101209, 989, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (340, 'Araputanga', 5101258, 14756, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (376, 'Arenápolis', 5101308, 10791, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (382, 'Aripuanã', 5101407, 27101, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (494, 'Barão de Melgaço', 5101605, 7071, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (519, 'Barra do Bugres', 5101704, 29238, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (523, 'Barra do Garças', 5101803, 75524, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (638, 'Boa Esperança do Norte', 5101837, 5983, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (688, 'Bom Jesus do Araguaia', 5101852, 8091, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (760, 'Brasnorte', 5101902, 17793, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (841, 'Cáceres', 5102504, 91908, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (953, 'Campinápolis', 5102603, 15902, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (987, 'Campo Novo do Parecis', 5102637, 53393, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (989, 'Campo Verde', 5102678, 51969, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (993, 'Campos de Júlio', 5102686, 10281, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1006, 'Canabrava do Norte', 5102694, 4422, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1012, 'Canarana', 5102702, 28985, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1125, 'Carlinda', 5102793, 10196, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1175, 'Castanheira', 5102850, 7325, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1252, 'Chapada dos Guimarães', 5103007, 19541, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1285, 'Cláudia', 5103056, 9168, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1295, 'Cocalinho', 5103106, 6560, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1306, 'Colíder', 5103205, 32099, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1313, 'Colniza', 5103254, 25963, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1327, 'Comodoro', 5103304, 18477, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1361, 'Confresa', 5103353, 39368, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1368, 'Conquista D''Oeste', 5103361, 3941, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1442, 'Cotriguaçu', 5103379, 9665, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1495, 'Cuiabá', 5103403, 698917, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1526, 'Curvelândia', 5103437, 4972, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1544, 'Denise', 5103452, 6536, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1561, 'Diamantino', 5103502, 22766, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1594, 'Dom Aquino', 5103601, 7865, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1773, 'Feliz Natal', 5103700, 10482, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1791, 'Figueirópolis D''Oeste', 5103809, 3000, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1896, 'Gaúcha do Norte', 5103858, 9610, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1902, 'General Carneiro', 5103908, 5913, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (1919, 'Glória D''Oeste', 5103957, 2858, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (2022, 'Guarantã do Norte', 5104104, 31092, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (2047, 'Guiratinga', 5104203, 9975, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (2204, 'Indiavaí', 5104500, 2150, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (2239, 'Ipiranga do Norte', 5104526, 8904, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (2353, 'Itanhangá', 5104542, 8463, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (2425, 'Itaúba', 5104559, 5241, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (2434, 'Itiquira', 5104609, 12654, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (2480, 'Jaciara', 5104807, 30044, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (2519, 'Jangada', 5104906, 7380, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (2564, 'Jauru', 5105002, 7522, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (2621, 'Juara', 5105101, 36276, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (2633, 'Juína', 5105150, 48987, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (2659, 'Juruena', 5105176, 9965, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (2661, 'Juscimeira', 5105200, 11728, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (2738, 'Lambari D''Oeste', 5105234, 4602, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (2803, 'Lucas do Rio Verde', 5105259, 99291, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (2807, 'Luciara', 5105309, 2642, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (5505, 'Vila Bela da Santíssima Trindade', 5105507, 17798, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (2938, 'Marcelândia', 5105580, 11298, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3025, 'Matupá', 5105606, 22497, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3098, 'Mirassol d''Oeste', 5105622, 27763, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3275, 'Nobres', 5105903, 15838, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3279, 'Nortelândia', 5106000, 5845, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3286, 'Nossa Senhora do Livramento', 5106109, 11659, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3299, 'Nova Bandeirantes', 5106158, 14519, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3351, 'Nova Nazaré', 5106174, 4681, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3340, 'Nova Lacerda', 5106182, 7178, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3376, 'Nova Santa Helena', 5106190, 4572, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3303, 'Nova Brasilândia', 5106208, 3730, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3308, 'Nova Canaã do Norte', 5106216, 11697, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3350, 'Nova Mutum', 5106224, 65663, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3354, 'Nova Olímpia', 5106232, 16094, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3385, 'Nova Ubiratã', 5106240, 9929, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3392, 'Nova Xavantina', 5106257, 26340, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3414, 'Novo Mundo', 5106265, 6292, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3407, 'Novo Horizonte do Norte', 5106273, 3227, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3423, 'Novo São Joaquim', 5106281, 7317, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3595, 'Paranaíta', 5106299, 12167, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3600, 'Paranatinga', 5106307, 29528, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3422, 'Novo Santo Antônio', 5106315, 2041, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3701, 'Pedra Preta', 5106372, 19168, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3731, 'Peixoto de Azevedo', 5106422, 33907, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3883, 'Planalto da Serra', 5106455, 3369, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3899, 'Poconé', 5106505, 31138, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3914, 'Pontal do Araguaia', 5106653, 7580, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3923, 'Ponte Branca', 5106703, 2119, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3927, 'Pontes e Lacerda', 5106752, 56720, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3949, 'Porto Alegre do Norte', 5106778, 12774, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3960, 'Porto dos Gaúchos', 5106802, 5720, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3961, 'Porto Esperidião', 5106828, 10011, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3962, 'Porto Estrela', 5106851, 3102, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3994, 'Poxoréu', 5107008, 25614, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4041, 'Primavera do Leste', 5107040, 99053, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4077, 'Querência', 5107065, 32368, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4800, 'São José dos Quatro Marcos', 5107107, 17613, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4132, 'Reserva do Cabaçal', 5107156, 1978, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4169, 'Ribeirão Cascalheira', 5107180, 10650, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4181, 'Ribeirãozinho', 5107198, 2768, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4193, 'Rio Branco', 5107206, 4391, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4359, 'Santa Carmem', 5107248, 5912, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4529, 'Santo Afonso', 5107263, 2372, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4786, 'São José do Povo', 5107297, 2653, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4787, 'São José do Rio Claro', 5107305, 14250, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4794, 'São José do Xingu', 5107354, 6299, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4862, 'São Pedro da Cipa', 5107404, 4253, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4272, 'Rondolândia', 5107578, 3508, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4275, 'Rondonópolis', 5107602, 268202, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4284, 'Rosário Oeste', 5107701, 14848, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4385, 'Santa Cruz do Xingu', 5107743, 2974, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4327, 'Salto do Céu', 5107750, 3636, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4465, 'Santa Rita do Trivelato', 5107768, 3609, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4486, 'Santa Terezinha', 5107776, 7754, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4560, 'Santo Antônio do Leste', 5107792, 4275, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4546, 'Santo Antônio de Leverger', 5107800, 16882, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4632, 'São Félix do Araguaia', 5107859, 14873, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (4929, 'Sapezal', 5107875, 33520, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (5011, 'Serra Nova Dourada', 5107883, 1981, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (5063, 'Sinop', 5107909, 231452, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (5090, 'Sorriso', 5107925, 128727, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (5109, 'Tabaporã', 5107941, 9882, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (5144, 'Tangará da Serra', 5107958, 116637, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (5165, 'Tapurah', 5108006, 16001, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (5221, 'Terra Nova do Norte', 5108055, 10541, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (5226, 'Tesouro', 5108105, 2893, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (5263, 'Torixoréu', 5108204, 4245, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (5384, 'União do Sul', 5108303, 3910, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (5416, 'Vale de São Domingos', 5108352, 3043, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (5455, 'Várzea Grande', 5108402, 323172, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (5467, 'Vera', 5108501, 10930, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (5516, 'Vila Rica', 5108600, 19545, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3329, 'Nova Guarita', 5108808, 4513, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3346, 'Nova Marilândia', 5108857, 3784, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3347, 'Nova Maringá', 5108907, 5636, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (3349, 'Nova Monte Verde', 5108956, 8489, 0, 25, NULL);
INSERT INTO public.geo_municipios VALUES (5, 'Abadiânia', 5200100, 17835, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (30, 'Acreúna', 5200134, 22161, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (33, 'Adelândia', 5200159, 2268, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (59, 'Água Fria de Goiás', 5200175, 4967, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (60, 'Água Limpa', 5200209, 1831, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (74, 'Águas Lindas de Goiás', 5200258, 249978, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (111, 'Alexânia', 5200308, 28474, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (128, 'Aloândia', 5200506, 1971, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (155, 'Alto Horizonte', 5200555, 6595, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (161, 'Alto Paraíso de Goiás', 5200605, 11421, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (183, 'Alvorada do Norte', 5200803, 8640, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (193, 'Amaralina', 5200829, 3254, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (201, 'Americano do Brasil', 5200852, 5239, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (206, 'Amorinópolis', 5200902, 2861, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (221, 'Anápolis', 5201108, 424647, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (247, 'Anhanguera', 5201207, 906, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (250, 'Anicuns', 5201306, 18172, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (272, 'Aparecida de Goiânia', 5201405, 560996, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (273, 'Aparecida do Rio Doce', 5201454, 3078, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (285, 'Aporé', 5201504, 4524, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (308, 'Araçu', 5201603, 3838, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (310, 'Aragarças', 5201702, 18599, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (311, 'Aragoiânia', 5201801, 13053, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (320, 'Araguapaz', 5202155, 7122, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (377, 'Arenópolis', 5202353, 2879, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (403, 'Aruanã', 5202502, 8623, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (433, 'Aurilândia', 5202601, 3209, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (444, 'Avelinópolis', 5202809, 3021, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (466, 'Baliza', 5203104, 3279, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (552, 'Barro Alto', 5203203, 10967, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (575, 'Bela Vista de Goiás', 5203302, 38010, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (675, 'Bom Jardim de Goiás', 5203401, 7727, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (686, 'Bom Jesus de Goiás', 5203500, 25145, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (713, 'Bonfinópolis', 5203559, 11218, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (722, 'Bonópolis', 5203575, 3273, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (763, 'Brazabrantes', 5203609, 4252, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (784, 'Britânia', 5203807, 5808, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (804, 'Buriti Alegre', 5203906, 11028, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (806, 'Buriti de Goiás', 5203939, 2811, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (811, 'Buritinópolis', 5203962, 3126, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (826, 'Cabeceiras', 5204003, 7700, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (843, 'Cachoeira Alta', 5204102, 11917, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (845, 'Cachoeira de Goiás', 5204201, 1415, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (853, 'Cachoeira Dourada', 5204250, 7724, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (868, 'Caçu', 5204300, 14062, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (883, 'Caiapônia', 5204409, 16602, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (910, 'Caldas Novas', 5204508, 108805, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (911, 'Caldazinha', 5204557, 4901, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (943, 'Campestre de Goiás', 5204607, 3904, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (952, 'Campinaçu', 5204656, 3761, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (957, 'Campinorte', 5204706, 13084, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (960, 'Campo Alegre de Goiás', 5204805, 7901, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (980, 'Campo Limpo de Goiás', 5204854, 8707, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (991, 'Campos Belos', 5204904, 18196, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1001, 'Campos Verdes', 5204953, 3747, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1138, 'Carmo do Rio Verde', 5205000, 10039, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1177, 'Castelândia', 5205059, 2823, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1184, 'Catalão', 5205109, 124683, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1200, 'Caturaí', 5205208, 5385, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1205, 'Cavalcante', 5205307, 9739, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1229, 'Ceres', 5205406, 22655, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1242, 'Cezarina', 5205455, 8336, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1254, 'Chapadão do Céu', 5205471, 14735, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1277, 'Cidade Ocidental', 5205497, 104114, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1296, 'Cocalzinho de Goiás', 5205513, 27741, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1310, 'Colinas do Sul', 5205521, 4222, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1419, 'Córrego do Ouro', 5205703, 2427, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1428, 'Corumbá de Goiás', 5205802, 10733, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1429, 'Corumbaíba', 5205901, 9549, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1464, 'Cristalina', 5206206, 67922, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1466, 'Cristianópolis', 5206305, 3709, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1471, 'Crixás', 5206404, 17616, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1474, 'Cromínia', 5206503, 4020, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1500, 'Cumari', 5206602, 2947, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1530, 'Damianópolis', 5206701, 3950, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1532, 'Damolândia', 5206800, 2752, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1537, 'Davinópolis', 5206909, 1877, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1568, 'Diorama', 5207105, 1960, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1633, 'Doverlândia', 5207253, 6752, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1645, 'Edealina', 5207352, 4121, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1646, 'Edéia', 5207402, 12010, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1724, 'Estrela do Norte', 5207501, 3204, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1741, 'Faina', 5207535, 7169, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1757, 'Fazenda Nova', 5207600, 5807, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1795, 'Firminópolis', 5207808, 10185, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1805, 'Flores de Goiás', 5207907, 14388, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1824, 'Formosa', 5208004, 122613, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1829, 'Formoso', 5208103, 4643, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1883, 'Gameleira de Goiás', 5208152, 3584, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1579, 'Divinópolis de Goiás', 5208301, 4370, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1926, 'Goianápolis', 5208400, 14956, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1927, 'Goiandira', 5208509, 4938, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1928, 'Goianésia', 5208608, 78980, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1932, 'Goianira', 5208806, 84170, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1934, 'Goiás', 5208905, 24113, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1936, 'Goiatuba', 5209101, 37187, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1944, 'Gouvelândia', 5209150, 4271, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (1999, 'Guapó', 5209200, 21373, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2012, 'Guaraíta', 5209291, 2156, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2018, 'Guarani de Goiás', 5209408, 4076, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2036, 'Guarinos', 5209457, 2143, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2056, 'Heitoraí', 5209606, 3325, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2063, 'Hidrolândia', 5209705, 31328, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2065, 'Hidrolina', 5209804, 3441, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2077, 'Iaciara', 5209903, 10151, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2189, 'Inaciolândia', 5209937, 6091, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2202, 'Indiara', 5209952, 18217, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2215, 'Inhumas', 5210000, 54133, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2221, 'Ipameri', 5210109, 26282, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2238, 'Ipiranga de Goiás', 5210158, 2972, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2245, 'Iporá', 5210208, 37575, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2283, 'Israelândia', 5210307, 2490, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2292, 'Itaberaí', 5210406, 48247, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2315, 'Itaguari', 5210562, 5150, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2316, 'Itaguaru', 5210604, 4796, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2329, 'Itajá', 5210802, 4225, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2359, 'Itapaci', 5210901, 22068, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2384, 'Itapirapuã', 5211008, 8142, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2402, 'Itapuranga', 5211206, 26532, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2413, 'Itarumã', 5211305, 6106, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2427, 'Itauçu', 5211404, 7573, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2446, 'Itumbiara', 5211503, 114331, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2461, 'Ivolândia', 5211602, 2732, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2513, 'Jandaia', 5211701, 6369, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2536, 'Jaraguá', 5211800, 46835, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2553, 'Jataí', 5211909, 112835, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2563, 'Jaupaci', 5212006, 2932, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2581, 'Jesúpolis', 5212055, 2100, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2620, 'Joviânia', 5212105, 7246, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2662, 'Jussara', 5212204, 19949, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2714, 'Lagoa Santa', 5212253, 1444, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2769, 'Leopoldo de Bulhões', 5212303, 9210, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2826, 'Luziânia', 5212501, 223596, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2867, 'Mairipotaba', 5212600, 2643, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2880, 'Mambaí', 5212709, 8579, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2912, 'Mara Rosa', 5212808, 10797, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (2987, 'Marzagão', 5212907, 2990, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3023, 'Matrinchã', 5212956, 3975, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3031, 'Maurilândia', 5213004, 10052, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3066, 'Mimoso de Goiás', 5213053, 2619, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3068, 'Minaçu', 5213087, 26301, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3073, 'Mineiros', 5213103, 76188, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3114, 'Moiporá', 5213400, 1680, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3136, 'Monte Alegre de Goiás', 5213509, 6456, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3168, 'Montes Claros de Goiás', 5213707, 9074, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3170, 'Montividiu', 5213756, 13227, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3171, 'Montividiu do Norte', 5213772, 3717, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3181, 'Morrinhos', 5213806, 54995, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3185, 'Morro Agudo de Goiás', 5213855, 2511, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3198, 'Mossâmedes', 5213905, 4599, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3202, 'Mozarlândia', 5214002, 15287, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3217, 'Mundo Novo', 5214051, 6181, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3233, 'Mutunópolis', 5214101, 3517, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3258, 'Nazário', 5214408, 8367, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3261, 'Nerópolis', 5214507, 34826, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3272, 'Niquelândia', 5214606, 33329, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3293, 'Nova América', 5214705, 2384, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3297, 'Nova Aurora', 5214804, 2133, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3314, 'Nova Crixás', 5214838, 13210, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3327, 'Nova Glória', 5214861, 8337, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3334, 'Nova Iguaçu de Goiás', 5214879, 3096, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3371, 'Nova Roma', 5214903, 2992, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3389, 'Nova Veneza', 5215009, 9973, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3399, 'Novo Brasil', 5215207, 3566, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3402, 'Novo Gama', 5215231, 108219, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3418, 'Novo Planalto', 5215256, 3684, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3463, 'Orizona', 5215306, 17177, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3491, 'Ouro Verde de Goiás', 5215405, 4109, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3496, 'Ouvidor', 5215504, 7785, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3506, 'Padre Bernardo', 5215603, 37709, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3522, 'Palestina de Goiás', 5215652, 3094, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3545, 'Palmeiras de Goiás', 5215702, 34985, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3549, 'Palmelo', 5215801, 2260, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3550, 'Palminópolis', 5215900, 3978, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3557, 'Panamá', 5216007, 2414, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3594, 'Paranaiguara', 5216304, 7245, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3609, 'Paraúna', 5216403, 10706, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3757, 'Perolândia', 5216452, 2999, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3765, 'Petrolina de Goiás', 5216809, 9464, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3785, 'Pilar de Goiás', 5216908, 2221, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3828, 'Piracanjuba', 5217104, 25436, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3843, 'Piranhas', 5217203, 11965, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3858, 'Pirenópolis', 5217302, 28292, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3859, 'Pires do Rio', 5217401, 33974, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3875, 'Planaltina', 5217609, 113950, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3916, 'Pontalina', 5217708, 18838, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3936, 'Porangatu', 5218003, 45620, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3941, 'Porteirão', 5218052, 4325, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3945, 'Portelândia', 5218102, 3149, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (3983, 'Posse', 5218300, 36517, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4046, 'Professor Jamil', 5218391, 3768, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4086, 'Quirinópolis', 5218508, 50665, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4158, 'Rialma', 5218607, 12776, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4159, 'Rianápolis', 5218706, 3849, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4241, 'Rio Quente', 5218789, 4072, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4246, 'Rio Verde', 5218805, 244881, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4289, 'Rubiataba', 5218904, 20239, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4340, 'Sanclerlândia', 5219001, 8107, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4350, 'Santa Bárbara de Goiás', 5219100, 6332, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4375, 'Santa Cruz de Goiás', 5219209, 2993, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4390, 'Santa Fé de Goiás', 5219258, 5058, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4402, 'Santa Helena de Goiás', 5219308, 39719, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4409, 'Santa Isabel', 5219357, 3531, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4458, 'Santa Rita do Araguaia', 5219407, 5690, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4460, 'Santa Rita do Novo Destino', 5219456, 2575, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4469, 'Santa Rosa de Goiás', 5219506, 2819, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4481, 'Santa Tereza de Goiás', 5219605, 3120, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4488, 'Santa Terezinha de Goiás', 5219704, 10856, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4540, 'Santo Antônio da Barra', 5219712, 4266, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4544, 'Santo Antônio de Goiás', 5219738, 8254, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4554, 'Santo Antônio do Descoberto', 5219753, 75814, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4615, 'São Domingos', 5219803, 9336, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4645, 'São Francisco de Goiás', 5219902, 6522, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4700, 'São João d''Aliança', 5220009, 15290, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4694, 'São João da Paraúna', 5220058, 1817, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4812, 'São Luís de Montes Belos', 5220108, 35539, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4818, 'São Luiz do Norte', 5220157, 4953, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4840, 'São Miguel do Araguaia', 5220207, 22001, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4847, 'São Miguel do Passa Quatro', 5220264, 4719, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4853, 'São Patrício', 5220280, 2210, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4908, 'São Simão', 5220405, 17167, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (4966, 'Senador Canedo', 5220454, 180111, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5018, 'Serranópolis', 5220504, 8272, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5048, 'Silvânia', 5220603, 23356, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5059, 'Simolândia', 5220686, 5576, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5067, 'Sítio d''Abadia', 5220702, 2982, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5169, 'Taquaral de Goiás', 5221007, 4213, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5212, 'Teresina de Goiás', 5221080, 2636, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5215, 'Terezópolis de Goiás', 5221197, 8435, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5294, 'Três Ranchos', 5221304, 2981, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5299, 'Trindade', 5221403, 156197, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5307, 'Trombas', 5221452, 3054, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5341, 'Turvânia', 5221502, 4422, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5342, 'Turvelândia', 5221551, 5210, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5366, 'Uirapuru', 5221577, 2786, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5395, 'Uruaçu', 5221601, 44907, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5396, 'Uruana', 5221700, 13843, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5413, 'Urutaí', 5221809, 3733, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5429, 'Valparaíso de Goiás', 5221858, 223210, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5443, 'Varjão', 5221908, 3772, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5490, 'Vianópolis', 5222005, 15808, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5494, 'Vicentinópolis', 5222054, 9271, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5506, 'Vila Boa', 5222203, 4106, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (5515, 'Vila Propício', 5222302, 6073, 0, 26, NULL);
INSERT INTO public.geo_municipios VALUES (758, 'Brasília', 5300108, 3009996, 0, 27, NULL);


--
-- Data for Name: geo_regiao_zonas; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.geo_regiao_zonas VALUES (1, 1, 'Zona Sul', 'ZS', 'Compreende bairros densos como Cidade Nova e adjacências', true, 1);
INSERT INTO public.geo_regiao_zonas VALUES (2, 1, 'Zona Norte', 'ZN', 'Compreende Rio Verde e bairros em expansão norte', true, 1);
INSERT INTO public.geo_regiao_zonas VALUES (4, 1, 'Zona Oeste', 'ZO', 'Nova Carajás e núcleos residenciais planejados', true, 1);
INSERT INTO public.geo_regiao_zonas VALUES (5, 1, 'Zona Rural', 'ZR', 'Assentamentos, vilas agrícolas e zonas de transição', true, 1);
INSERT INTO public.geo_regiao_zonas VALUES (3, 1, 'Zona Nordeste', 'ZL', 'Bairro Cidade Jardim e Bairro Minérios', true, 1);
INSERT INTO public.geo_regiao_zonas VALUES (6, 1, 'Zona Central', 'CENTRAL', 'Bairros Cidade Jardim, Da Paz, Rio Verde, Primavera, Liberdade I, Liberdade II, União, Paraíso e Linha Verde', true, 1);
INSERT INTO public.geo_regiao_zonas VALUES (7, 1, 'Zona Sudeste', 'SUDESTE', 'Bairros Amazônia, Novo Brasil, Alvorá e Apoena', true, 1);
INSERT INTO public.geo_regiao_zonas VALUES (8, 1, 'Zona de Expansão Urbana', 'EXPANSAO', 'Plano Diretor Municipal', true, 1);
INSERT INTO public.geo_regiao_zonas VALUES (13, 2, 'Região Urbana Geral', 'URB', 'Zona padrão criada para estratificação de bairros', true, 1);


--
-- Data for Name: pesq_amostras; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.pesq_amostras VALUES (2, 2, 'Amostra 2ª Rodada - Disco Digital', 95.00, 3.50, 0.50, 293344, 1.960, 782, 'proporcional', '2026-11-12 08:50:56.444195-03', 12, 1);
INSERT INTO public.pesq_amostras VALUES (1, 1, 'Plano Amostral Oficial - Eleições 2026', 95.00, 3.50, 0.50, 312427, 1.960, 781, 'proporcional', '2026-11-10 12:57:32.531717-03', 13, 1);
INSERT INTO public.pesq_amostras VALUES (15, 1, 'Amostra Municipal TSE 2026', 95.00, 2.80, 0.50, 312427, 1.960, 1221, 'hare_niemeyer', '2026-11-21 00:12:08.0529-03', 13, 1);


--
-- Data for Name: pesq_amostras_cotas; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.pesq_amostras_cotas VALUES (303, 46, 26, 'Total Bairro Zona Oeste', 12.40, 97, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (304, 46, 22, 'Total Bairro Centro', 28.10, 220, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (305, 46, 23, 'Total Bairro Zona Norte', 23.55, 184, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (306, 46, 24, 'Total Bairro Zona Sul', 19.83, 155, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (307, 46, 25, 'Total Bairro Zona Leste', 16.12, 126, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (308, 47, 22, 'Masculino', 13.49, 106, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (309, 47, 22, 'Feminino', 14.61, 114, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (310, 47, 23, 'Feminino', 12.25, 96, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (311, 47, 23, 'Masculino', 11.31, 88, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (312, 47, 24, 'Feminino', 10.31, 81, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (313, 47, 24, 'Masculino', 9.52, 74, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (314, 47, 25, 'Feminino', 8.38, 66, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (315, 47, 25, 'Masculino', 7.74, 60, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (316, 47, 26, 'Masculino', 5.95, 47, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (317, 47, 26, 'Feminino', 6.45, 50, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (318, 48, 22, '45 a 59 anos', 6.74, 53, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (319, 48, 22, '25 a 34 anos', 6.18, 49, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (320, 48, 22, '35 a 44 anos', 6.18, 48, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (321, 48, 22, '16 a 24 anos', 4.50, 35, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (322, 48, 22, '60 anos ou mais', 4.50, 35, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (323, 48, 23, '25 a 34 anos', 5.18, 41, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (324, 48, 23, '35 a 44 anos', 5.18, 41, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (325, 48, 23, '16 a 24 anos', 3.77, 29, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (326, 48, 23, '60 anos ou mais', 3.77, 29, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (327, 48, 23, '45 a 59 anos', 5.65, 44, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (328, 48, 24, '16 a 24 anos', 3.17, 25, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (329, 48, 24, '60 anos ou mais', 3.17, 25, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (330, 48, 24, '45 a 59 anos', 4.76, 37, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (331, 48, 24, '25 a 34 anos', 4.36, 34, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (332, 48, 24, '35 a 44 anos', 4.36, 34, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (333, 48, 25, '25 a 34 anos', 3.55, 28, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (334, 48, 25, '35 a 44 anos', 3.55, 28, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (335, 48, 25, '45 a 59 anos', 3.87, 30, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (336, 48, 25, '16 a 24 anos', 2.58, 20, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (337, 48, 25, '60 anos ou mais', 2.58, 20, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (338, 48, 26, '16 a 24 anos', 1.98, 16, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (339, 48, 26, '60 anos ou mais', 1.98, 16, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (340, 48, 26, '25 a 34 anos', 2.73, 21, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (341, 48, 26, '35 a 44 anos', 2.73, 21, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (342, 48, 26, '45 a 59 anos', 2.98, 23, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (343, 49, 22, 'Até Fundamental', 9.83, 77, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (344, 49, 22, 'Ensino Médio', 12.64, 99, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (345, 49, 22, 'Ensino Superior', 5.62, 44, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (346, 49, 23, 'Ensino Médio', 10.60, 83, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (347, 49, 23, 'Ensino Superior', 4.71, 37, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (348, 49, 23, 'Até Fundamental', 8.24, 64, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (349, 49, 24, 'Ensino Médio', 8.93, 70, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (350, 49, 24, 'Até Fundamental', 6.94, 54, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (351, 49, 24, 'Ensino Superior', 3.97, 31, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (352, 49, 25, 'Ensino Médio', 7.25, 57, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (353, 49, 25, 'Ensino Superior', 3.22, 25, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (354, 49, 25, 'Até Fundamental', 5.64, 44, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (355, 49, 26, 'Até Fundamental', 4.34, 34, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (356, 49, 26, 'Ensino Médio', 5.58, 44, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (357, 49, 26, 'Ensino Superior', 2.48, 19, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (358, 50, 22, 'Até 2 SM', 13.49, 106, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (359, 50, 22, 'De 2 a 5 SM', 10.40, 81, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (360, 50, 22, 'Acima de 5 SM', 4.21, 33, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (361, 50, 23, 'Acima de 5 SM', 3.53, 28, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (362, 50, 23, 'Até 2 SM', 11.31, 88, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (363, 50, 23, 'De 2 a 5 SM', 8.71, 68, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (364, 50, 24, 'Até 2 SM', 9.52, 75, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (365, 50, 24, 'De 2 a 5 SM', 7.34, 57, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (366, 50, 24, 'Acima de 5 SM', 2.98, 23, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (367, 50, 25, 'Acima de 5 SM', 2.42, 19, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (368, 50, 25, 'De 2 a 5 SM', 5.96, 47, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (369, 50, 25, 'Até 2 SM', 7.74, 60, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (370, 50, 26, 'De 2 a 5 SM', 4.59, 36, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (371, 50, 26, 'Até 2 SM', 5.95, 47, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (372, 50, 26, 'Acima de 5 SM', 1.86, 14, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (373, 51, 22, 'Urbana', 24.73, 194, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (374, 51, 22, 'Rural', 3.37, 26, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (375, 51, 23, 'Urbana', 20.73, 162, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (376, 51, 23, 'Rural', 2.83, 22, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (377, 51, 24, 'Rural', 2.38, 19, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (378, 51, 24, 'Urbana', 17.45, 136, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (379, 51, 25, 'Urbana', 14.18, 111, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (380, 51, 25, 'Rural', 1.93, 15, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (381, 51, 26, 'Rural', 1.49, 12, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (382, 51, 26, 'Urbana', 10.91, 85, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (383, 52, 22, 'Católica', 13.49, 106, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (384, 52, 22, 'Evangélica', 10.12, 79, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (385, 52, 22, 'Outras / Sem Religião', 4.50, 35, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (386, 52, 23, 'Outras / Sem Religião', 3.77, 30, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (387, 52, 23, 'Católica', 11.31, 88, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (388, 52, 23, 'Evangélica', 8.48, 66, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (389, 52, 24, 'Evangélica', 7.14, 56, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (390, 52, 24, 'Outras / Sem Religião', 3.17, 25, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (391, 52, 24, 'Católica', 9.52, 74, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (392, 52, 25, 'Católica', 7.74, 61, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (393, 52, 25, 'Evangélica', 5.80, 45, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (394, 52, 25, 'Outras / Sem Religião', 2.58, 20, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (395, 52, 26, 'Evangélica', 4.46, 35, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (396, 52, 26, 'Católica', 5.95, 47, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (397, 52, 26, 'Outras / Sem Religião', 1.98, 15, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (398, 53, 22, 'Preta', 3.93, 31, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (399, 53, 22, 'Branca', 7.87, 62, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (400, 53, 22, 'Amarela / Indígena', 0.56, 4, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (401, 53, 22, 'Parda', 15.74, 123, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (402, 53, 23, 'Preta', 3.30, 26, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (403, 53, 23, 'Amarela / Indígena', 0.47, 4, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (404, 53, 23, 'Branca', 6.60, 51, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (405, 53, 23, 'Parda', 13.19, 103, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (406, 53, 24, 'Parda', 11.11, 87, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (407, 53, 24, 'Preta', 2.78, 22, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (408, 53, 24, 'Branca', 5.55, 43, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (409, 53, 24, 'Amarela / Indígena', 0.40, 3, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (410, 53, 25, 'Preta', 2.26, 18, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (411, 53, 25, 'Parda', 9.02, 71, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (412, 53, 25, 'Amarela / Indígena', 0.32, 2, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (413, 53, 25, 'Branca', 4.51, 35, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (414, 53, 26, 'Amarela / Indígena', 0.25, 2, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (415, 53, 26, 'Preta', 1.74, 14, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (416, 53, 26, 'Parda', 6.94, 54, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (417, 53, 26, 'Branca', 3.47, 27, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (418, 54, 22, 'Empregado Formal (CLT / Servidor)', 9.55, 75, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (419, 54, 22, 'Fora da Força / Aposentado / Est.', 6.74, 53, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (420, 54, 22, 'Autônomo / Informal', 8.99, 70, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (421, 54, 22, 'Desempregado', 2.81, 22, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (422, 54, 23, 'Autônomo / Informal', 7.54, 59, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (423, 54, 23, 'Empregado Formal (CLT / Servidor)', 8.01, 63, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (424, 54, 23, 'Desempregado', 2.36, 18, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (425, 54, 23, 'Fora da Força / Aposentado / Est.', 5.65, 44, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (426, 54, 24, 'Empregado Formal (CLT / Servidor)', 6.74, 53, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (427, 54, 24, 'Autônomo / Informal', 6.35, 50, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (428, 54, 24, 'Desempregado', 1.98, 15, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (429, 54, 24, 'Fora da Força / Aposentado / Est.', 4.76, 37, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (430, 54, 25, 'Empregado Formal (CLT / Servidor)', 5.48, 43, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (431, 54, 25, 'Desempregado', 1.61, 13, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (432, 54, 25, 'Autônomo / Informal', 5.16, 40, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (433, 54, 25, 'Fora da Força / Aposentado / Est.', 3.87, 30, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (434, 54, 26, 'Empregado Formal (CLT / Servidor)', 4.21, 33, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (435, 54, 26, 'Desempregado', 1.24, 10, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (436, 54, 26, 'Fora da Força / Aposentado / Est.', 2.98, 23, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (437, 54, 26, 'Autônomo / Informal', 3.97, 31, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (438, 55, 22, 'Distritos / Interior', 4.21, 33, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (439, 55, 22, 'Sede Municipal', 23.88, 187, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (440, 55, 23, 'Distritos / Interior', 3.53, 28, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (441, 55, 23, 'Sede Municipal', 20.02, 156, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (442, 55, 24, 'Sede Municipal', 16.86, 132, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (443, 55, 24, 'Distritos / Interior', 2.98, 23, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (444, 55, 25, 'Distritos / Interior', 2.42, 19, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (445, 55, 25, 'Sede Municipal', 13.70, 107, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (446, 55, 26, 'Distritos / Interior', 1.86, 15, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (447, 55, 26, 'Sede Municipal', 10.54, 82, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (448, 56, 1, 'Feminino', 52.80, 140, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (449, 56, 2, 'Feminino', 52.80, 120, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (450, 56, 3, 'Feminino', 52.80, 78, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (451, 56, 4, 'Feminino', 52.80, 68, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (452, 56, 5, 'Feminino', 52.80, 55, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (453, 56, 6, 'Feminino', 52.80, 184, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (454, 56, 1, 'Masculino', 47.20, 125, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (455, 56, 2, 'Masculino', 47.20, 107, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (456, 56, 3, 'Masculino', 47.20, 70, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (457, 56, 4, 'Masculino', 47.20, 61, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (458, 56, 5, 'Masculino', 47.20, 49, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (459, 56, 6, 'Masculino', 47.20, 164, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (460, 57, 1, '16 a 24 anos', 14.50, 38, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (461, 57, 2, '16 a 24 anos', 14.50, 33, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (462, 57, 3, '16 a 24 anos', 14.50, 21, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (463, 57, 4, '16 a 24 anos', 14.50, 19, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (464, 57, 5, '16 a 24 anos', 14.50, 15, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (465, 57, 6, '16 a 24 anos', 14.50, 51, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (466, 57, 1, '25 a 34 anos', 21.20, 56, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (467, 57, 2, '25 a 34 anos', 21.20, 48, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (468, 57, 3, '25 a 34 anos', 21.20, 31, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (469, 57, 4, '25 a 34 anos', 21.20, 28, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (470, 57, 5, '25 a 34 anos', 21.20, 22, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (471, 57, 6, '25 a 34 anos', 21.20, 74, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (472, 57, 1, '35 a 44 anos', 21.00, 55, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (473, 57, 2, '35 a 44 anos', 21.00, 48, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (474, 57, 3, '35 a 44 anos', 21.00, 31, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (475, 57, 4, '35 a 44 anos', 21.00, 27, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (476, 57, 5, '35 a 44 anos', 21.00, 22, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (477, 57, 6, '35 a 44 anos', 21.00, 73, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (478, 57, 1, '45 a 59 anos', 24.80, 66, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (479, 57, 2, '45 a 59 anos', 24.80, 56, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (480, 57, 3, '45 a 59 anos', 24.80, 37, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (481, 57, 4, '45 a 59 anos', 24.80, 32, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (482, 57, 5, '45 a 59 anos', 24.80, 26, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (483, 57, 6, '45 a 59 anos', 24.80, 86, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (484, 57, 1, '60 anos ou mais', 18.50, 49, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (485, 57, 2, '60 anos ou mais', 18.50, 42, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (486, 57, 3, '60 anos ou mais', 18.50, 27, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (487, 57, 4, '60 anos ou mais', 18.50, 24, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (488, 57, 5, '60 anos ou mais', 18.50, 19, 0, 1);
INSERT INTO public.pesq_amostras_cotas VALUES (489, 57, 6, '60 anos ou mais', 18.50, 65, 0, 1);


--
-- Data for Name: pesq_amostras_dimensao; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.pesq_amostras_dimensao VALUES (46, 2, 'Distribuição Territorial por Bairro', 'Estatísticas do Eleitorado TSE 2026', true, 1, 1);
INSERT INTO public.pesq_amostras_dimensao VALUES (47, 2, 'Sexo', 'Estatísticas do Eleitorado TSE 2026', true, 2, 1);
INSERT INTO public.pesq_amostras_dimensao VALUES (48, 2, 'Faixa Etária', 'Estatísticas do Eleitorado TSE 2026', true, 3, 1);
INSERT INTO public.pesq_amostras_dimensao VALUES (49, 2, 'Escolaridade (Grau de Instrução)', 'Estatísticas do Eleitorado TSE 2026', true, 4, 1);
INSERT INTO public.pesq_amostras_dimensao VALUES (50, 2, 'Nível Econômico / Renda Familiar', 'Censo IBGE 2022 / PNAD Contínua / ABEP', true, 5, 1);
INSERT INTO public.pesq_amostras_dimensao VALUES (51, 2, 'Situação do Domicílio (Urbano/Rural)', 'Censo Demográfico IBGE 2022', false, 6, 1);
INSERT INTO public.pesq_amostras_dimensao VALUES (52, 2, 'Religião / Matriz Religiosa', 'Censo Demográfico IBGE 2022', false, 7, 1);
INSERT INTO public.pesq_amostras_dimensao VALUES (53, 2, 'Cor / Raça (Autodeclaração)', 'Censo Demográfico IBGE 2022', false, 8, 1);
INSERT INTO public.pesq_amostras_dimensao VALUES (54, 2, 'Condição de Ocupação / PEA', 'PNAD Contínua IBGE', false, 9, 1);
INSERT INTO public.pesq_amostras_dimensao VALUES (55, 2, 'Porte / Tamanho do Município', 'Censo Demográfico IBGE 2022 / TSE', false, 10, 1);
INSERT INTO public.pesq_amostras_dimensao VALUES (56, 15, 'Sexo', 'TSE', true, 1, 1);
INSERT INTO public.pesq_amostras_dimensao VALUES (57, 15, 'Faixa Etária', 'TSE', true, 2, 1);


--
-- Data for Name: pesq_candidatos_produtos; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.pesq_candidatos_produtos VALUES (17, 'Rafael Ribeiro', 'Rafael Ribeiro', 'candidato', 15, 'MDB', 'Prefeito', true, 'https://storage.googleapis.com/pesquisas_candidatos/candidatos/a85bc3a1-18ed-4cf1-9aee-7b35f2f43217.jpg?X-Goog-Algorithm=GOOG4-RSA-SHA256&X-Goog-Credential=pesquisas-armazena%40pesquisas-515602.iam.gserviceaccount.com%2F20261123%2Fauto%2Fstorage%2Fgoog4_request&X-Goog-Date=20261123T035827Z&X-Goog-Expires=3600&X-Goog-SignedHeaders=host&X-Goog-Signature=c30506786de702ad405d921d3d6050f9332b2ef661ed8276af590f36c59fc05a5fea69c5d87c4326573e05feaea7bb5dad3078483a56787c0d47a0431bdda7df5981cc4a1c0182a2309ba7007aa4ee94dc22132062c6056e289ea8938def779f7bd82810448ce0f4c06f4f53e271012ecb3add65de6a53c2fc2b8ba6a93a2c613f186fe74b1b861515f25e77dd0d31776076ff2604a11428c00f1b5af4c65374939a243a1c381068c357aa37bd43b1e8f15a1325215b85a1fca8d04f23fc9becd038bdf93ee3538adee4187bbe507bb42bcfd8a52a97f27e31ec58df337f94fcdb757811620c5be2daf0c8554bf8b6f62167b203e784d7c1cd9c17c0723462ea', '#8f8f8f', 1);
INSERT INTO public.pesq_candidatos_produtos VALUES (1, 'Dr. Felipe', 'Dr. Felipe', 'candidato', 20, 'PODE', 'Prefeito', true, 'https://storage.googleapis.com/pesquisas_candidatos/candidatos/387b077d-de43-499e-93b2-d476a8483e04.png?X-Goog-Algorithm=GOOG4-RSA-SHA256&X-Goog-Credential=pesquisas-armazena%40pesquisas-515602.iam.gserviceaccount.com%2F20261123%2Fauto%2Fstorage%2Fgoog4_request&X-Goog-Date=20261123T034922Z&X-Goog-Expires=3600&X-Goog-SignedHeaders=host&X-Goog-Signature=2e9fb47875ded00614e7377b66f03b1ce4475557efab263c8d5306ad489b23968f3d593a29f332482a9333d88e42fc01a54f68a6082aaa79150804229961781cb0afb4f72f9568e1d8453078afc45c1669fc3461615ce84387732de2973fcee31b9026d2af7ebfc8879e00f02768f7670f6df09c206bd87c2674360794d86b23c12e2c99e954c9c5f5d414b4c1e31d935863c989e7d62ab71ed486643e82b09c6bfa39de3c31827c5264407a7c2f17d7ebef9adc08741ae6271388309f2f5785736676da02dd295b4ec4c617783a97d50c288aaa0ecc4a29c7caf5e401d55f8952b5d476f1cd46302cf0a326b4d66ab821f920c1addcee4d49ae30101f644da2', '#1E40AF', 1);
INSERT INTO public.pesq_candidatos_produtos VALUES (2, 'Beto Faro', 'Beto Faro', 'candidato', 13, 'PT', 'Prefeito', true, 'https://storage.googleapis.com/pesquisas_candidatos/candidatos/48dbaefa-fa58-48cb-9b1d-5dbb46b37fdd.jpg?X-Goog-Algorithm=GOOG4-RSA-SHA256&X-Goog-Credential=pesquisas-armazena%40pesquisas-515602.iam.gserviceaccount.com%2F20261123%2Fauto%2Fstorage%2Fgoog4_request&X-Goog-Date=20261123T035528Z&X-Goog-Expires=3600&X-Goog-SignedHeaders=host&X-Goog-Signature=bc4d4cbf05b68c6452f490a07771b4c0bc0d426f825e1b54ce6529b3997587187897161c69db62b8d9be53bb3e4514aef388c9cdc6ca7ea475fcaf0bd0c350e3de7b4bd7f62c196365fe53b0ace96cb076f38808eaa89f79d33cf8b8b3661ec8edcc5e8894d792521e24ad1c4a475b92b0d15b4499cc63a442a5e22792c8daf5cbdceafceec5b76bbfabcb1b083cf6cbd87b33eab6d7985a1c88f85e755aaaefa3bbf07957f7a285cab2d5e2ad502b5b139fd7e9c7ed49f87e8e167e87548da3fec33265ccbe0636b280cea28b11e1dca38e4b5a0f82666e55964bd785dfc9d98ce98cce35a4d35246bf8119a94306bfba7d26a38bbce5cd11c516ae524a8179', '#c81e1e', 1);
INSERT INTO public.pesq_candidatos_produtos VALUES (3, 'Jader Barbalho', 'Jader Barbalho', 'candidato', 15, 'MDB', 'Prefeito', true, 'https://storage.googleapis.com/pesquisas_candidatos/candidatos/1efd23b4-4ea4-4d05-935c-563b9d7900cf.jpg?X-Goog-Algorithm=GOOG4-RSA-SHA256&X-Goog-Credential=pesquisas-armazena%40pesquisas-515602.iam.gserviceaccount.com%2F20261123%2Fauto%2Fstorage%2Fgoog4_request&X-Goog-Date=20261123T035624Z&X-Goog-Expires=3600&X-Goog-SignedHeaders=host&X-Goog-Signature=a11ffb4e6f4735c1cb2a607a6e72b04235dfed5994e953727c28b06b05487b0a43903a81b41bd9e9df0056b016e58b7a267799719c16da0bfdad0f1b29dac5eac42189008b2b20c39ae5beddd90ae9bcbc562857eeb3b71bf6c7756d7250dc9a06ae3bbc7d5cd708eedb46c49ef50f6997f74565c7d1e68bd3319e2a963a9b35db753f39c240a5e2699ffe0806f1216d3addaaef54959599008ab9d0da5e453391617b8665cafaaf0737fa75a442e0afba1a71ae5f46588f907cf5c220743422f51af237fe509c92f748f84f3d032b202d09b766006e0e920b6f843429aaa59b3a5ccdeb82ff6ad7404a71bef969075282f6a43de607bfc1ef6b3952430eec7d', '#ffffff', 1);
INSERT INTO public.pesq_candidatos_produtos VALUES (4, 'Zequinha Marinho', 'Zequinha Marinho', 'candidato', 22, 'PL', 'Prefeito', true, 'https://storage.googleapis.com/pesquisas_candidatos/candidatos/132fa9d8-d24a-4a19-b4a7-83ad4933fc65.jpg?X-Goog-Algorithm=GOOG4-RSA-SHA256&X-Goog-Credential=pesquisas-armazena%40pesquisas-515602.iam.gserviceaccount.com%2F20261123%2Fauto%2Fstorage%2Fgoog4_request&X-Goog-Date=20261123T035659Z&X-Goog-Expires=3600&X-Goog-SignedHeaders=host&X-Goog-Signature=784f2710f058e4b801579a37c1b001def2f3db0e96d32748cc728fe48e123121f050268f5b5da6480131e64746ec4f704a00a689c88d9ac3a7225f0f4f37e4c55adc1eda346208b52dbed4edc98fdf56d231949df3a80cebdc1be1f20513e41c3a6f20a1be6804bbbe3968586bcb07f3fc053fcae86a085e0d54b2fe2c1b354a17d4e7a4913e2e1cb51dfaf1db5d096ecaa55d5b46f43d0b518395e30d5f6ed549f30e1a658b4290dd0cab470691e0eb0cbd2a5abd2774040b1271e99a96629b85ea3daf7495fc06e2f3d62a1aa280f818f5587d0d5bd86825741c004119aa2898d6a1ac39f719a493e73ab3fff6f24bc2e8a5dab9833b0f4bef672861f78b22', '#009e35', 1);


--
-- Data for Name: pesq_cenario_candidatos; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.pesq_cenario_candidatos VALUES (20, 1, 1, 1, 1);
INSERT INTO public.pesq_cenario_candidatos VALUES (21, 1, 3, 2, 1);
INSERT INTO public.pesq_cenario_candidatos VALUES (22, 1, 17, 3, 1);


--
-- Data for Name: pesq_cenarios_pesquisa; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.pesq_cenarios_pesquisa VALUES (1, 1, 'Estimulada 1º Turno - Todos os Candidatos', 'estimulado', 1, true);
INSERT INTO public.pesq_cenarios_pesquisa VALUES (4, 2, '1º Turno - Espontânea', 'espontaneo', 1, true);
INSERT INTO public.pesq_cenarios_pesquisa VALUES (5, 2, '1º Turno - Estimulada (Disco Digital)', 'estimulado', 1, true);
INSERT INTO public.pesq_cenarios_pesquisa VALUES (6, 2, '1º Turno - Rejeição Múltipla', 'rejeicao', 1, true);


--
-- Data for Name: pesq_pesquisas; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.pesq_pesquisas VALUES (1, 'Pesquisa de Opinião Pública e Intenção de Voto - Outubro 2026', '2026-10-15', '2026-10-19', 'processando', 'registrada', 'PA-00124/2026', '2026-10-10', '2026-10-16', 1, 1, 1, 1, '2026-11-10 12:54:13.475485-03', '2026-11-22 06:55:59.962744-03', false, NULL, NULL, NULL, NULL, 1, 1);
INSERT INTO public.pesq_pesquisas VALUES (2, 'Eleições 2026 - 2ª Rodada (Disco Digital)', '2026-11-12', '2026-11-16', 'processando', 'registrada', 'PA-01142/2026', '2026-11-07', '2026-11-17', 2, 15, 1, 1, '2026-11-12 08:50:56.444195-03', '2026-11-22 07:05:17.9908-03', false, NULL, NULL, NULL, NULL, 1, 1);


--
-- Data for Name: pesq_relatorios_tabulacao; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.pesq_relatorios_tabulacao VALUES (1, 1, 2, 'Relatório Final Consolidado — Parauapebas/PA (PA-04821/2026)', '{"amostra_n": 1062, "resultados": [{"votos": 148, "cor_hex": "#1E40AF", "partido": "PODE", "candidato": "Dr. Felipe (PODE)", "percentual": 37.0, "id_candidato_produto": 1}, {"votos": 116, "cor_hex": "#2563EB", "partido": "MDB", "candidato": "Jader Barbalho (MDB)", "percentual": 29.0, "id_candidato_produto": 3}, {"votos": 76, "cor_hex": "#64748B", "partido": "MDB", "candidato": "Rafael Ribeiro (MDB)", "percentual": 19.0, "id_candidato_produto": 17}, {"votos": 36, "cor_hex": "#009e35", "partido": "PL", "candidato": "Zequinha Marinho (PL)", "percentual": 9.0, "id_candidato_produto": 4}, {"votos": 24, "cor_hex": "#94a3b8", "partido": "NS/NR", "candidato": "Branco / Nulo / Indeciso", "percentual": 6.0}], "total_entrevistas": 400}', '2026-11-18 13:07:43.601995-03', '2026-11-27 11:53:37.770588-03', 1);
INSERT INTO public.pesq_relatorios_tabulacao VALUES (2, 2, 2, 'Relatório Consolidado TSE — Marabá/PA (PA-07914/2026) — 3 Cenários & Rejeição', '{"cenarios": 3, "rejeicao": [{"votos": 276, "cor_hex": "#c81e1e", "partido": "PT", "candidato": "Beto Faro (PT)", "percentual": 25.99, "id_candidato_produto": 2}, {"votos": 234, "cor_hex": "#2563EB", "partido": "MDB", "candidato": "Jader Barbalho (MDB)", "percentual": 22.03, "id_candidato_produto": 3}, {"votos": 202, "cor_hex": "#009e35", "partido": "PL", "candidato": "Zequinha Marinho (PL)", "percentual": 19.02, "id_candidato_produto": 4}, {"votos": 180, "cor_hex": "#1E40AF", "partido": "PODE", "candidato": "Dr. Felipe (PODE)", "percentual": 16.95, "id_candidato_produto": 1}, {"votos": 127, "cor_hex": "#64748B", "partido": "MDB", "candidato": "Rafael Ribeiro (MDB)", "percentual": 11.96, "id_candidato_produto": 17}, {"votos": 43, "cor_hex": "#94a3b8", "partido": "NS/NR", "candidato": "Não rejeita / Não sabe", "percentual": 4.05}], "perguntas": 6, "candidatos": 5, "margem_erro": 3.0, "nivel_confianca": 95.0, "total_entrevistas": 1062, "populacao_universo": 192000, "resultados_cenario_2": [{"votos": 350, "cor_hex": "#009e35", "partido": "PL", "candidato": "Zequinha Marinho (PL)", "percentual": 32.96, "id_candidato_produto": 4}, {"votos": 308, "cor_hex": "#2563EB", "partido": "MDB", "candidato": "Jader Barbalho (MDB)", "percentual": 29.0, "id_candidato_produto": 3}, {"votos": 191, "cor_hex": "#c81e1e", "partido": "PT", "candidato": "Beto Faro (PT)", "percentual": 17.98, "id_candidato_produto": 2}, {"votos": 117, "cor_hex": "#1E40AF", "partido": "PODE", "candidato": "Dr. Felipe (PODE)", "percentual": 11.02, "id_candidato_produto": 1}, {"votos": 53, "cor_hex": "#64748B", "partido": "MDB", "candidato": "Rafael Ribeiro (MDB)", "percentual": 4.99, "id_candidato_produto": 17}, {"votos": 43, "cor_hex": "#94a3b8", "partido": "NS/NR", "candidato": "Branco / Nulo", "percentual": 4.05}]}', '2026-11-18 13:43:59.239757-03', '2026-11-27 11:53:37.770588-03', 1);


--
-- Data for Name: saas_billing_profiles; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.saas_billing_profiles VALUES (1, 1, 'PJ', '12345678000195', 'Instituto PesquisaMaster Teste LTDA', '123456', 'fiscal@pesquisamaster.com.br', '94999990000', '68500000', 'Av. VP8', '100', 'Sala 1', 'Nova Maraba', 'Maraba', '1504208', 'PA', '2026-12-02 09:49:43.067674-03');


--
-- Data for Name: saas_invoices; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.saas_invoices VALUES (1, 1, 1, 'FAT-202612-1D1318', 'pro', 2490.00, 'PIX', 'paga', '2026-12-05', '2026-12-02 09:49:43.096711-03', NULL, NULL, '2026-12-02 09:49:43.07599-03', 'RECORRENTE_MENSAL', 'pronta_emissao', NULL, NULL);
INSERT INTO public.saas_invoices VALUES (2, 1, 1, 'FAT-202612-53C6DD', 'starter', 890.00, 'PIX', 'cancelada', '2026-12-05', NULL, NULL, NULL, '2026-12-02 12:22:28.476993-03', 'RECORRENTE_MENSAL', 'pronta_emissao', NULL, NULL);
INSERT INTO public.saas_invoices VALUES (3, 1, 1, 'FAT-202612-C308C0', 'starter', 890.00, 'PIX', 'cancelada', '2026-12-05', NULL, NULL, NULL, '2026-12-02 13:27:31.995001-03', 'RECORRENTE_MENSAL', 'pronta_emissao', NULL, NULL);
INSERT INTO public.saas_invoices VALUES (4, 1, 1, 'FAT-202612-0B6CF5', 'starter', 890.00, 'PIX', 'paga', '2026-12-05', '2026-12-02 13:42:36.070156-03', NULL, NULL, '2026-12-02 13:27:59.778136-03', 'RECORRENTE_MENSAL', 'pronta_emissao', NULL, NULL);
INSERT INTO public.saas_invoices VALUES (5, 1, 1, 'FAT-202612-092796', 'pro', 2490.00, 'PIX', 'paga', '2026-12-05', '2026-12-02 13:44:25.514554-03', NULL, NULL, '2026-12-02 13:44:11.394627-03', 'RECORRENTE_MENSAL', 'pronta_emissao', NULL, NULL);
INSERT INTO public.saas_invoices VALUES (6, 1, 1, 'FAT-202612-6A4FED', 'enterprise', 5990.00, 'PIX', 'paga', '2026-12-05', '2026-12-02 13:44:43.28819-03', NULL, NULL, '2026-12-02 13:44:40.395821-03', 'RECORRENTE_MENSAL', 'pronta_emissao', NULL, NULL);


--
-- Data for Name: saas_payment_methods; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.saas_payment_methods VALUES (1, 'PIX', 'Pix (Aprovação Imediata)', 'Transferência instantânea via QR Code / Copia e Cola com emissão de NFS-e.', true, true, 1);
INSERT INTO public.saas_payment_methods VALUES (2, 'BOLETO', 'Boleto Bancário', 'Compensação bancária em até 2 dias úteis com emissão de NFS-e.', true, true, 2);
INSERT INTO public.saas_payment_methods VALUES (3, 'CREDIT_CARD', 'Cartão de Crédito', 'Cobrança imediata ou recorrente no cartão com emissão de NFS-e.', true, true, 3);
INSERT INTO public.saas_payment_methods VALUES (4, 'TRANSFERENCIA', 'Transferência Bancária (TED)', 'Transferência direta para conta corporativa com conciliação e NFS-e.', true, true, 4);


--
-- Data for Name: saas_payment_types; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.saas_payment_types VALUES (1, 'RECORRENTE_MENSAL', 'Assinatura Recorrente Mensal', 'Cobrança automática mensal com renovação contínua.', false, true, 1);
INSERT INTO public.saas_payment_types VALUES (2, 'RECORRENTE_ANUAL', 'Assinatura Recorrente Anual', 'Cobrança anual com faturamento consolidado.', true, true, 2);
INSERT INTO public.saas_payment_types VALUES (3, 'AVISTA', 'Pagamento Avulso (À Vista)', 'Liquidação imediata de fatura única sem recorrência.', false, true, 3);
INSERT INTO public.saas_payment_types VALUES (4, 'PARCELADO', 'Pagamento Parcelado', 'Parcelamento em cartão de crédito conforme política comercial.', true, true, 4);


--
-- Data for Name: saas_plans; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.saas_plans VALUES (1, 'starter', 'Starter Municipal', 'Ideal para campanhas municipais e institutos em início de operação.', 890.00, 'MONTHLY', 3, 2500, '["Até 3 pesquisas ativas simultâneas", "Até 2.500 entrevistas/mês", "Coleta PWA Offline (IndexedDB)", "Exportação CSV/Excel"]', false, true, 1, '2026-12-02 09:49:42.914677-03');
INSERT INTO public.saas_plans VALUES (2, 'pro', 'Profissional Estadual', 'Para institutos com operações estaduais, raking IPF e auditoria TSE.', 2490.00, 'MONTHLY', 10, 10000, '["Até 10 pesquisas ativas simultâneas", "Até 10.000 entrevistas/mês", "Ponderação Raking (IPF) & Auditoria GPS", "Clone de ondas & Relatórios executivos"]', true, true, 2, '2026-12-02 09:49:42.914677-03');
INSERT INTO public.saas_plans VALUES (3, 'enterprise', 'Enterprise Nacional TSE', 'Operação de larga escala multi-equipe com SLA dedicado e API completa.', 5990.00, 'MONTHLY', 100, 100000, '["Até 100 pesquisas ativas simultâneas", "Até 100.000 entrevistas/mês", "White-label completo (Logo & Branding)", "Suporte prioritário & Conformidade LGPD"]', false, true, 3, '2026-12-02 09:49:42.914677-03');


--
-- Data for Name: saas_subscriptions; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.saas_subscriptions VALUES (1, 1, 'enterprise', 'ativa', 'PIX', 'asaas', NULL, NULL, '2026-12-02 13:44:43.28819-03', '2027-01-01 13:44:43.28819-03', '2026-12-02 13:44:43.28819-03');


--
-- Data for Name: sys_historico_desbloqueio_pesquisas; Type: TABLE DATA; Schema: public; Owner: postgres
--



--
-- Data for Name: sys_logs_autenticacao; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.sys_logs_autenticacao VALUES (1, 1, 1, 'admin@dataopinion.com.br', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT; Windows NT 10.0; pt-BR) WindowsPowerShell/5.1.26100.9818', '2026-11-13 10:05:00.565726-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (2, 1, 1, 'admin@dataopinion.com.br', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-13 10:05:24.277243-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (3, 1, 2, 'estatistico@dataopinion.com.br', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-13 11:13:28.423409-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (5, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Microsoft Windows 10.0.26200; pt-BR) PowerShell/7.6.10', '2026-11-17 20:13:35.40457-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (6, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-17 20:15:28.239532-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (7, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-17 20:15:34.857698-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (41, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-19 15:27:31.992881-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (43, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-19 15:36:49.293857-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (45, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-19 22:02:36.760562-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (47, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-20 16:41:00.798401-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (48, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Microsoft Windows 10.0.26200; pt-BR) PowerShell/7.6.10', '2026-11-20 16:56:09.726387-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (49, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-20 16:57:19.43189-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (50, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-20 17:15:49.971872-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (51, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-20 23:33:50.029627-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (52, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-21 00:01:32.695797-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (53, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-21 00:27:39.056491-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (54, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-21 00:43:28.407045-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (55, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-21 00:45:02.055744-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (56, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-21 01:22:34.084084-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (57, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-21 01:55:00.084974-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (58, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-21 02:05:35.037245-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (60, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-21 17:04:38.182862-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (61, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-21 17:51:08.743679-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (62, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 00:36:28.667889-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (63, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 01:47:15.976796-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (64, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 01:59:25.649306-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (65, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 02:16:15.569271-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (66, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 02:40:24.524435-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (67, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 02:40:57.566807-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (68, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 02:45:31.347008-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (69, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 02:50:48.847942-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (70, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 03:00:25.083849-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (71, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 03:11:57.39575-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (72, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 03:51:29.698664-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (121, 2, 4, 'admin@institutoveritas.com.br', true, NULL, '127.0.0.1', 'verify-script', '2026-11-26 16:19:16.705352-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (73, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 03:55:47.216729-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (74, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 03:55:52.063192-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (75, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 03:58:23.628688-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (76, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 04:19:28.72935-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (77, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 04:23:42.41008-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (78, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 04:42:17.300712-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (79, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 04:48:10.400904-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (80, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 07:04:00.388104-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (81, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 07:04:58.456966-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (82, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 07:06:37.21943-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (83, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 07:09:03.502891-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (84, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 11:09:00.271184-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (85, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 12:19:41.736349-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (86, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 12:22:43.391425-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (87, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 12:42:44.255761-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (88, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 13:04:17.944098-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (89, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 20:04:49.56813-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (90, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 20:10:37.955392-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (91, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-22 20:54:40.129139-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (92, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-23 00:21:17.976711-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (93, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-23 00:30:25.908585-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (94, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-23 00:38:41.489241-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (95, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-23 00:40:34.528018-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (96, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-23 00:47:50.331545-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (97, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-23 01:12:32.849347-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (98, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-23 14:20:23.557243-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (99, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-23 14:26:27.324545-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (100, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-23 14:29:37.499015-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (101, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-23 14:33:56.91875-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (102, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-23 14:42:36.069755-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (103, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-23 14:59:21.509354-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (104, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-23 15:07:04.315035-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (105, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-23 15:16:03.043331-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (106, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-23 15:32:15.52283-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (107, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-23 15:35:02.073517-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (108, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-23 15:40:14.71209-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (109, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-23 15:43:44.207916-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (110, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-23 15:53:05.878117-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (111, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-23 16:20:03.468277-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (112, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-23 18:29:10.546828-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (113, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-24 07:52:17.473859-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (114, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-24 07:58:46.438214-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (115, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-24 07:59:27.279831-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (116, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36', '2026-11-24 08:18:06.895191-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (117, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-24 14:34:16.11789-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (118, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-24 14:34:50.084088-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (119, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-24 15:12:20.699503-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (120, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-24 20:37:23.796381-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (122, 2, 4, 'admin@institutoveritas.com.br', true, NULL, '127.0.0.1', 'python-httpx/0.28.1', '2026-11-26 16:24:23.116174-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (123, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 16:32:43.107938-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (124, 2, 4, 'admin@institutoveritas.com.br', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 16:42:44.080253-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (125, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 16:42:55.718075-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (126, 2, 4, 'admin@institutoveritas.com.br', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 16:43:00.763906-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (127, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 16:44:05.112118-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (128, 2, 4, 'admin@institutoveritas.com.br', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 16:44:45.108626-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (129, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 16:45:33.484184-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (130, 2, 4, 'admin@institutoveritas.com.br', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 16:46:43.578806-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (131, 2, 4, 'admin@institutoveritas.com.br', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 16:58:55.572365-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (132, 2, 4, 'admin@institutoveritas.com.br', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 16:59:23.497104-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (133, 1, 5, 'visitante@dataopinion.com.br', true, NULL, '127.0.0.1', 'verify-rbac', '2026-11-26 17:00:15.277465-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (134, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 17:02:58.829054-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (135, 2, 4, 'admin@institutoveritas.com.br', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 17:03:18.906577-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (136, 1, 5, 'visitante@dataopinion.com.br', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 17:03:34.547592-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (137, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 17:04:10.437699-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (138, 2, 4, 'admin@institutoveritas.com.br', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 17:20:12.388443-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (139, 2, 4, 'admin@institutoveritas.com.br', true, NULL, '127.0.0.1', 'python-httpx/0.28.1', '2026-11-26 17:40:39.474934-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (140, 2, 4, 'admin@institutoveritas.com.br', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 17:42:34.002595-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (141, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 17:54:04.281674-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (142, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'python-httpx/0.28.1', '2026-11-26 18:05:20.575599-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (143, 2, 4, 'admin@institutoveritas.com.br', true, NULL, '127.0.0.1', 'python-httpx/0.28.1', '2026-11-26 18:05:20.721271-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (144, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 18:07:20.876727-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (145, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 18:10:10.877983-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (146, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 18:32:10.387846-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (147, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 18:39:08.707391-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (148, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 18:41:01.708062-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (149, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 18:53:34.888673-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (150, 2, 4, 'admin@institutoveritas.com.br', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 18:55:17.685009-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (151, 2, 4, 'admin@institutoveritas.com.br', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 18:56:16.733074-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (152, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 19:00:04.945656-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (153, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 23:43:43.47237-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (154, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-26 23:47:00.602993-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (155, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Python-urllib/3.14', '2026-11-27 11:48:23.071708-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (156, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-27 11:49:16.384461-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (157, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-27 12:42:52.033546-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (158, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-11-30 13:30:46.583074-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (159, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-12-01 12:19:49.483844-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (160, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-12-01 13:16:17.512183-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (161, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-12-01 13:40:59.33577-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (162, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-12-01 13:55:43.934854-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (163, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-12-02 09:38:24.127235-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (164, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-12-02 09:46:36.195319-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (165, NULL, NULL, 'master@pesquisamaster.com.br', false, 'USUARIO_INEXISTENTE', '127.0.0.1', 'Python-urllib/3.14', '2026-12-02 09:49:15.066749-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (166, NULL, NULL, 'admin@pesquisamaster.com.br', false, 'USUARIO_INEXISTENTE', '127.0.0.1', 'Python-urllib/3.14', '2026-12-02 09:49:15.07221-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (167, NULL, NULL, 'master@dataopinion.com.br', false, 'USUARIO_INEXISTENTE', '127.0.0.1', 'Python-urllib/3.14', '2026-12-02 09:49:15.077-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (168, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Python-urllib/3.14', '2026-12-02 09:49:42.900175-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (169, 1, 3, 'iwcosta@gmail.com', false, 'SENHA_INCORRETA', '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-12-02 13:03:57.098576-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (170, NULL, NULL, 'admin@liderancas.com', false, 'USUARIO_INEXISTENTE', '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-12-02 13:04:01.874227-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (171, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-12-02 13:05:05.847287-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (172, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-12-02 13:07:06.459549-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (173, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-12-02 13:07:16.137765-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (174, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-12-02 13:26:15.680163-03', NULL, NULL);
INSERT INTO public.sys_logs_autenticacao VALUES (175, 1, 3, 'iwcosta@gmail.com', true, NULL, '127.0.0.1', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36', '2026-12-02 13:27:18.729096-03', NULL, NULL);


--
-- Data for Name: sys_niveis_acesso; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.sys_niveis_acesso VALUES (1, 'master', 'Administrador Master', 100, 'Acesso irrestrito a todos os módulos, auditoria, desbloqueio e gestão de organizações.', true);
INSERT INTO public.sys_niveis_acesso VALUES (2, 'administrador', 'Administrador do Sistema', 80, 'Gestão completa da organização, usuários, RBAC, pesquisas e relatórios.', true);
INSERT INTO public.sys_niveis_acesso VALUES (3, 'estatistico', 'Estatístico Responsável CONRE', 60, 'Planejamento amostral, cotas Hare-Niemeyer, ponderação Raking (IPF) e assinatura técnica.', true);
INSERT INTO public.sys_niveis_acesso VALUES (4, 'coordenador', 'Coordenador de Campo', 40, 'Distribuição de lotes, supervisão de pesquisadores e reatribuição de entrevistas.', true);
INSERT INTO public.sys_niveis_acesso VALUES (5, 'analista', 'Analista de Tabulação', 30, 'Consulta de dashboards, tabulações cruzadas e exportação de relatórios.', true);
INSERT INTO public.sys_niveis_acesso VALUES (6, 'pesquisador', 'Pesquisador de Campo', 20, 'Coleta de entrevistas em campo (CAPI) e sincronização de lotes atribuídos.', true);
INSERT INTO public.sys_niveis_acesso VALUES (7, 'visitante', 'Visualizador / Acesso Mínimo', 10, 'Acesso somente leitura restrito à visão geral, sem permissões administrativas ou de edição.', true);


--
-- Data for Name: sys_organizacoes; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.sys_organizacoes VALUES (2, 'Instituto Veritas Pesquisas Ltda', 'Instituto Veritas Pesquisas', '11.222.333/0001-44', 'veritas', 'enterprise', 'ativa', 50, 50000, true, '2026-11-26 16:19:16.705352-03', 'https://storage.googleapis.com/pesquisas_candidatos/organizacoes/d80f378a-3036-44ae-8eed-2401fabd5e84.webp');
INSERT INTO public.sys_organizacoes VALUES (1, 'Instituto Matriz de Pesquisas Ltda', 'DataOpinion Matriz', '00.000.000/0001-00', 'matriz', 'enterprise', 'ativa', 100, 100000, true, '2026-11-12 15:55:46.772116-03', 'https://storage.googleapis.com/pesquisas_candidatos/organizacoes/b94d9f30-092c-4d85-847d-79f8279a2191.png');


--
-- Data for Name: sys_papeis_rbac; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.sys_papeis_rbac VALUES ('pesquisador', 'Pesquisador de Campo', 'app_capi', 10, 'Autentica-se no aplicativo CAPI e executa exclusivamente a coleta de entrevistas atribuídas.');
INSERT INTO public.sys_papeis_rbac VALUES ('auditor', 'Auditor de Conformidade', 'painel_web', 20, 'Acessa pesquisas, logs e entrevistas coletadas em modo de inspeção e emite relatórios.');
INSERT INTO public.sys_papeis_rbac VALUES ('estatistico', 'Estatístico Responsável', 'painel_web', 30, 'Analisa dados coletados, aplica ponderação amostral, realiza tabulações e aprova entrevistas.');
INSERT INTO public.sys_papeis_rbac VALUES ('administrador', 'Administrador Geral', 'ambos', 100, 'Acesso irrestrito na organização: gerencia usuários, revoga acessos, aprova e despacha pesquisas ao TSE.');


--
-- Data for Name: sys_papel_permissoes; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.sys_papel_permissoes VALUES ('pesquisador', 'coleta.executar');
INSERT INTO public.sys_papel_permissoes VALUES ('auditor', 'pesquisas.visualizar');
INSERT INTO public.sys_papel_permissoes VALUES ('auditor', 'dados.analisar');
INSERT INTO public.sys_papel_permissoes VALUES ('auditor', 'relatorios.emitir');
INSERT INTO public.sys_papel_permissoes VALUES ('estatistico', 'pesquisas.visualizar');
INSERT INTO public.sys_papel_permissoes VALUES ('estatistico', 'dados.analisar');
INSERT INTO public.sys_papel_permissoes VALUES ('estatistico', 'dados.tabular');
INSERT INTO public.sys_papel_permissoes VALUES ('estatistico', 'coleta.aprovar');
INSERT INTO public.sys_papel_permissoes VALUES ('estatistico', 'relatorios.emitir');
INSERT INTO public.sys_papel_permissoes VALUES ('administrador', 'coleta.executar');
INSERT INTO public.sys_papel_permissoes VALUES ('administrador', 'pesquisas.visualizar');
INSERT INTO public.sys_papel_permissoes VALUES ('administrador', 'pesquisas.gerenciar');
INSERT INTO public.sys_papel_permissoes VALUES ('administrador', 'dados.analisar');
INSERT INTO public.sys_papel_permissoes VALUES ('administrador', 'dados.tabular');
INSERT INTO public.sys_papel_permissoes VALUES ('administrador', 'coleta.aprovar');
INSERT INTO public.sys_papel_permissoes VALUES ('administrador', 'relatorios.emitir');
INSERT INTO public.sys_papel_permissoes VALUES ('administrador', 'usuarios.gerenciar');
INSERT INTO public.sys_papel_permissoes VALUES ('administrador', 'usuarios.revogar');
INSERT INTO public.sys_papel_permissoes VALUES ('administrador', 'tse.despachar');


--
-- Data for Name: sys_permissoes_rbac; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.sys_permissoes_rbac VALUES ('coleta.executar', 'Campo CAPI', 'Baixar questionários atribuídos e enviar entrevistas coletadas');
INSERT INTO public.sys_permissoes_rbac VALUES ('pesquisas.visualizar', 'Pesquisas', 'Visualizar cadastro de pesquisas, cenários e questionários');
INSERT INTO public.sys_permissoes_rbac VALUES ('pesquisas.gerenciar', 'Pesquisas', 'Criar e editar pesquisas, amostras, cenários e questionários');
INSERT INTO public.sys_permissoes_rbac VALUES ('dados.analisar', 'Analytics', 'Consultar microdados coletados, demografia e telemetria GPS');
INSERT INTO public.sys_permissoes_rbac VALUES ('dados.tabular', 'Analytics', 'Gerar cruzamentos (crosstabs), aplicar pesos amostrais e atualizar cubo');
INSERT INTO public.sys_permissoes_rbac VALUES ('coleta.aprovar', 'Auditoria', 'Aprovar, marcar como suspeita ou descartar entrevistas coletadas');
INSERT INTO public.sys_permissoes_rbac VALUES ('relatorios.emitir', 'Relatórios', 'Criar, salvar e exportar relatórios de tabulação e auditoria');
INSERT INTO public.sys_permissoes_rbac VALUES ('usuarios.gerenciar', 'Administração', 'Cadastrar e editar usuários do painel e pesquisadores de campo');
INSERT INTO public.sys_permissoes_rbac VALUES ('usuarios.revogar', 'Administração', 'Revogar permissões, bloquear contas e encerrar sessões ativas');
INSERT INTO public.sys_permissoes_rbac VALUES ('tse.despachar', 'Governança TSE', 'Aprovar pesquisa, registrar protocolo PesqEle, lacrar e despachar ao TSE');


--
-- Data for Name: sys_sessoes_refresh_tokens; Type: TABLE DATA; Schema: public; Owner: postgres
--



--
-- Data for Name: sys_usuarios; Type: TABLE DATA; Schema: public; Owner: postgres
--

INSERT INTO public.sys_usuarios VALUES (4, 'Marina Veritas', 'admin@institutoveritas.com.br', '$2a$06$9YY6bKbqlkX4y5uaKsHRL.CjYLoc2qO8mRwG76BjgZylL6s2Xxyzi', 'master', NULL, true, 2, 0, NULL, '2026-11-26 18:56:16.733074-03', false, false, 1, 'https://storage.googleapis.com/pesquisas_candidatos/usuarios/6970deff-369c-4c90-9858-3c308fc06349.jpg');
INSERT INTO public.sys_usuarios VALUES (1, 'Carlos Eduardo Rocha', 'carlos.rocha@dataopinion.com.br', '$2b$12$e8YkFhD0sPzR6vUvF1z9TeHq5C2K3uK9nL0wE8vN4uH6qK0yT2X7y', 'Diretor de Projetos', NULL, true, 1, 0, NULL, NULL, false, false, 2, NULL);
INSERT INTO public.sys_usuarios VALUES (2, 'Aline Ferreira Lima', 'aline.lima@dataopinion.com.br', '$2b$12$w2L9eK0sPzR6vUvF1z9TeHq5C2K3uK9nL0wE8vN4uH6qK0yT2X8z', 'Coordenadora de Campo', NULL, true, 1, 0, NULL, NULL, false, false, 4, NULL);
INSERT INTO public.sys_usuarios VALUES (99, 'Administrador Master Geral', 'master.seguranca@dataopinion.com.br', '$2a$10$yPPyr61yZeHVgMbkoILQ2OjVa66AZGfxFxLk3Se3MrxrECde3m.86', 'master', '$2a$10$egFqNIbx.6cVv4E1ky8rxe/xySwNgeeesy79BAafsZxmaN.z1xyUu', true, 1, 0, NULL, NULL, false, false, 1, NULL);
INSERT INTO public.sys_usuarios VALUES (5, 'Lucas Visitante', 'visitante@dataopinion.com.br', '$2a$06$hMIt3rqQl0T5VxbCWH1V9eibrfiS1RM.36KUFobkPP8RDiPBjzWba', 'visitante', NULL, true, 1, 0, NULL, '2026-11-26 17:03:34.547592-03', false, false, 7, NULL);
INSERT INTO public.sys_usuarios VALUES (3, 'Igor W. Costa', 'iwcosta@gmail.com', '$2a$06$AoA/uQVRWlqDTn4NSIVlJudTO2uv3AnDeYxxr6qm5T3S1Ky8k3xUq', 'master', NULL, true, 1, 0, NULL, '2026-12-02 13:27:18.729096-03', false, false, 1, 'https://storage.googleapis.com/pesquisas_candidatos/usuarios/3786df1c-b6f7-4f77-8432-fdffa202bc9c.jpg');


--
-- Name: amostras_cotas_id_cota_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.amostras_cotas_id_cota_seq', 489, true);


--
-- Name: amostras_dimensao_id_amostra_dimensao_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.amostras_dimensao_id_amostra_dimensao_seq', 57, true);


--
-- Name: amostras_id_amostra_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.amostras_id_amostra_seq', 15, true);


--
-- Name: atribuicao_pesquisadores_id_atribuicao_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.atribuicao_pesquisadores_id_atribuicao_seq', 17, true);


--
-- Name: bairros_ibge_id_bairro_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.bairros_ibge_id_bairro_seq', 26, true);


--
-- Name: candidatos_produtos_id_candidato_produto_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.candidatos_produtos_id_candidato_produto_seq', 17, true);


--
-- Name: cenario_candidatos_id_cenario_candidato_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.cenario_candidatos_id_cenario_candidato_seq', 22, true);


--
-- Name: cenarios_pesquisa_id_cenario_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.cenarios_pesquisa_id_cenario_seq', 7, true);


--
-- Name: demografia_ibge_id_demografia_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.demografia_ibge_id_demografia_seq', 10, true);


--
-- Name: eleitorado_tse_id_eleitorado_tse_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.eleitorado_tse_id_eleitorado_tse_seq', 24, true);


--
-- Name: estados_id_estado_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.estados_id_estado_seq', 55, true);


--
-- Name: grupos_opcoes_id_grupo_opcao_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.grupos_opcoes_id_grupo_opcao_seq', 3, true);


--
-- Name: historico_desbloqueio_pesquisas_id_historico_desbloqueio_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.historico_desbloqueio_pesquisas_id_historico_desbloqueio_seq', 1, false);


--
-- Name: historico_reatribuicao_questionar_id_historico_reatribuicao_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.historico_reatribuicao_questionar_id_historico_reatribuicao_seq', 3, true);


--
-- Name: itens_bateria_id_item_bateria_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.itens_bateria_id_item_bateria_seq', 3, true);


--
-- Name: logs_autenticacao_id_log_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.logs_autenticacao_id_log_seq', 175, true);


--
-- Name: municipios_id_municipio_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.municipios_id_municipio_seq', 5571, true);


--
-- Name: niveis_acesso_id_nivel_acesso_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.niveis_acesso_id_nivel_acesso_seq', 7, true);


--
-- Name: opcoes_resposta_id_opcao_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.opcoes_resposta_id_opcao_seq', 14, true);


--
-- Name: organizacoes_id_organizacao_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.organizacoes_id_organizacao_seq', 2, true);


--
-- Name: perguntas_id_pergunta_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.perguntas_id_pergunta_seq', 11, true);


--
-- Name: pesquisas_id_pesquisa_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.pesquisas_id_pesquisa_seq', 2, true);


--
-- Name: pessoas_id_pessoa_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.pessoas_id_pessoa_seq', 3, true);


--
-- Name: profissionais_id_profissional_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.profissionais_id_profissional_seq', 64, true);


--
-- Name: questionario_perguntas_id_questionario_pergunta_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.questionario_perguntas_id_questionario_pergunta_seq', 25, true);


--
-- Name: questionarios_id_questionario_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.questionarios_id_questionario_seq', 2, true);


--
-- Name: questionarios_pessoas_id_questionario_pessoa_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.questionarios_pessoas_id_questionario_pessoa_seq', 1462, true);


--
-- Name: regiao_zonas_id_regiao_zona_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.regiao_zonas_id_regiao_zona_seq', 13, true);


--
-- Name: relatorios_tabulacao_id_relatorio_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.relatorios_tabulacao_id_relatorio_seq', 2, true);


--
-- Name: respostas_id_resposta_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.respostas_id_resposta_seq', 6772, true);


--
-- Name: saas_billing_profiles_id_billing_profile_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.saas_billing_profiles_id_billing_profile_seq', 1, true);


--
-- Name: saas_invoices_id_invoice_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.saas_invoices_id_invoice_seq', 6, true);


--
-- Name: saas_payment_methods_id_payment_method_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.saas_payment_methods_id_payment_method_seq', 16, true);


--
-- Name: saas_payment_types_id_payment_type_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.saas_payment_types_id_payment_type_seq', 16, true);


--
-- Name: saas_plans_id_plan_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.saas_plans_id_plan_seq', 12, true);


--
-- Name: saas_subscriptions_id_subscription_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.saas_subscriptions_id_subscription_seq', 1, true);


--
-- Name: transferencias_atribuicao_id_transferencia_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.transferencias_atribuicao_id_transferencia_seq', 1, false);


--
-- Name: usuarios_id_usuario_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.usuarios_id_usuario_seq', 5, true);


--
-- Name: pesq_amostras_cotas amostras_cotas_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_amostras_cotas
    ADD CONSTRAINT amostras_cotas_pkey PRIMARY KEY (id_cota);


--
-- Name: pesq_amostras_dimensao amostras_dimensao_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_amostras_dimensao
    ADD CONSTRAINT amostras_dimensao_pkey PRIMARY KEY (id_amostra_dimensao);


--
-- Name: pesq_amostras amostras_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_amostras
    ADD CONSTRAINT amostras_pkey PRIMARY KEY (id_amostra);


--
-- Name: campo_atribuicao_pesquisadores atribuicao_pesquisadores_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_atribuicao_pesquisadores
    ADD CONSTRAINT atribuicao_pesquisadores_pkey PRIMARY KEY (id_atribuicao);


--
-- Name: geo_bairros_ibge bairros_ibge_codigo_bairro_ibge_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_bairros_ibge
    ADD CONSTRAINT bairros_ibge_codigo_bairro_ibge_key UNIQUE (codigo_bairro_ibge);


--
-- Name: geo_bairros_ibge bairros_ibge_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_bairros_ibge
    ADD CONSTRAINT bairros_ibge_pkey PRIMARY KEY (id_bairro);


--
-- Name: pesq_candidatos_produtos candidatos_produtos_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_candidatos_produtos
    ADD CONSTRAINT candidatos_produtos_pkey PRIMARY KEY (id_candidato_produto);


--
-- Name: pesq_cenario_candidatos cenario_candidatos_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_cenario_candidatos
    ADD CONSTRAINT cenario_candidatos_pkey PRIMARY KEY (id_cenario_candidato);


--
-- Name: pesq_cenarios_pesquisa cenarios_pesquisa_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_cenarios_pesquisa
    ADD CONSTRAINT cenarios_pesquisa_pkey PRIMARY KEY (id_cenario);


--
-- Name: geo_demografia_ibge demografia_ibge_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_demografia_ibge
    ADD CONSTRAINT demografia_ibge_pkey PRIMARY KEY (id_demografia);


--
-- Name: geo_eleitorado_tse eleitorado_tse_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_eleitorado_tse
    ADD CONSTRAINT eleitorado_tse_pkey PRIMARY KEY (id_eleitorado_tse);


--
-- Name: geo_estados estados_codigo_ibge_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_estados
    ADD CONSTRAINT estados_codigo_ibge_key UNIQUE (codigo_ibge);


--
-- Name: geo_estados estados_nome_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_estados
    ADD CONSTRAINT estados_nome_key UNIQUE (nome);


--
-- Name: geo_estados estados_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_estados
    ADD CONSTRAINT estados_pkey PRIMARY KEY (id_estado);


--
-- Name: geo_estados estados_sigla_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_estados
    ADD CONSTRAINT estados_sigla_key UNIQUE (sigla);


--
-- Name: form_perguntas_grupos_opcoes grupos_opcoes_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_perguntas_grupos_opcoes
    ADD CONSTRAINT grupos_opcoes_pkey PRIMARY KEY (id_grupo_opcao);


--
-- Name: sys_historico_desbloqueio_pesquisas historico_desbloqueio_pesquisas_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_historico_desbloqueio_pesquisas
    ADD CONSTRAINT historico_desbloqueio_pesquisas_pkey PRIMARY KEY (id_historico_desbloqueio);


--
-- Name: campo_historico_reatribuicao_questionarios historico_reatribuicao_questionarios_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_historico_reatribuicao_questionarios
    ADD CONSTRAINT historico_reatribuicao_questionarios_pkey PRIMARY KEY (id_historico_reatribuicao);


--
-- Name: form_perguntas_itens_bateria itens_bateria_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_perguntas_itens_bateria
    ADD CONSTRAINT itens_bateria_pkey PRIMARY KEY (id_item_bateria);


--
-- Name: sys_logs_autenticacao logs_autenticacao_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_logs_autenticacao
    ADD CONSTRAINT logs_autenticacao_pkey PRIMARY KEY (id_log);


--
-- Name: geo_municipios municipios_codigo_ibge_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_municipios
    ADD CONSTRAINT municipios_codigo_ibge_key UNIQUE (codigo_ibge);


--
-- Name: geo_municipios municipios_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_municipios
    ADD CONSTRAINT municipios_pkey PRIMARY KEY (id_municipio);


--
-- Name: sys_niveis_acesso niveis_acesso_codigo_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_niveis_acesso
    ADD CONSTRAINT niveis_acesso_codigo_key UNIQUE (codigo);


--
-- Name: sys_niveis_acesso niveis_acesso_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_niveis_acesso
    ADD CONSTRAINT niveis_acesso_pkey PRIMARY KEY (id_nivel_acesso);


--
-- Name: form_opcoes_resposta opcoes_resposta_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_opcoes_resposta
    ADD CONSTRAINT opcoes_resposta_pkey PRIMARY KEY (id_opcao);


--
-- Name: sys_organizacoes organizacoes_cnpj_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_organizacoes
    ADD CONSTRAINT organizacoes_cnpj_key UNIQUE (cnpj);


--
-- Name: sys_organizacoes organizacoes_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_organizacoes
    ADD CONSTRAINT organizacoes_pkey PRIMARY KEY (id_organizacao);


--
-- Name: sys_organizacoes organizacoes_slug_subdominio_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_organizacoes
    ADD CONSTRAINT organizacoes_slug_subdominio_key UNIQUE (slug_subdominio);


--
-- Name: sys_papeis_rbac papeis_rbac_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_papeis_rbac
    ADD CONSTRAINT papeis_rbac_pkey PRIMARY KEY (codigo_papel);


--
-- Name: sys_papel_permissoes papel_permissoes_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_papel_permissoes
    ADD CONSTRAINT papel_permissoes_pkey PRIMARY KEY (codigo_papel, codigo_permissao);


--
-- Name: form_perguntas perguntas_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_perguntas
    ADD CONSTRAINT perguntas_pkey PRIMARY KEY (id_pergunta);


--
-- Name: sys_permissoes_rbac permissoes_rbac_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_permissoes_rbac
    ADD CONSTRAINT permissoes_rbac_pkey PRIMARY KEY (codigo_permissao);


--
-- Name: pesq_pesquisas pesquisas_numero_registro_tse_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_pesquisas
    ADD CONSTRAINT pesquisas_numero_registro_tse_key UNIQUE (numero_registro_tse);


--
-- Name: pesq_pesquisas pesquisas_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_pesquisas
    ADD CONSTRAINT pesquisas_pkey PRIMARY KEY (id_pesquisa);


--
-- Name: campo_pessoas pessoas_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_pessoas
    ADD CONSTRAINT pessoas_pkey PRIMARY KEY (id_pessoa);


--
-- Name: campo_profissionais profissionais_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_profissionais
    ADD CONSTRAINT profissionais_pkey PRIMARY KEY (id_profissional);


--
-- Name: campo_profissionais profissionais_registro_profissional_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_profissionais
    ADD CONSTRAINT profissionais_registro_profissional_key UNIQUE (registro_profissional);


--
-- Name: form_questionario_perguntas questionario_perguntas_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_questionario_perguntas
    ADD CONSTRAINT questionario_perguntas_pkey PRIMARY KEY (id_questionario_pergunta);


--
-- Name: campo_questionarios_pessoas questionarios_pessoas_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_questionarios_pessoas
    ADD CONSTRAINT questionarios_pessoas_pkey PRIMARY KEY (id_questionario_pessoa);


--
-- Name: form_questionarios questionarios_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_questionarios
    ADD CONSTRAINT questionarios_pkey PRIMARY KEY (id_questionario);


--
-- Name: geo_regiao_zonas regiao_zonas_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_regiao_zonas
    ADD CONSTRAINT regiao_zonas_pkey PRIMARY KEY (id_regiao_zona);


--
-- Name: pesq_relatorios_tabulacao relatorios_tabulacao_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_relatorios_tabulacao
    ADD CONSTRAINT relatorios_tabulacao_pkey PRIMARY KEY (id_relatorio);


--
-- Name: campo_respostas respostas_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_respostas
    ADD CONSTRAINT respostas_pkey PRIMARY KEY (id_resposta);


--
-- Name: saas_billing_profiles saas_billing_profiles_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.saas_billing_profiles
    ADD CONSTRAINT saas_billing_profiles_pkey PRIMARY KEY (id_billing_profile);


--
-- Name: saas_billing_profiles saas_billing_profiles_tenant_id_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.saas_billing_profiles
    ADD CONSTRAINT saas_billing_profiles_tenant_id_key UNIQUE (tenant_id);


--
-- Name: saas_invoices saas_invoices_invoice_number_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.saas_invoices
    ADD CONSTRAINT saas_invoices_invoice_number_key UNIQUE (invoice_number);


--
-- Name: saas_invoices saas_invoices_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.saas_invoices
    ADD CONSTRAINT saas_invoices_pkey PRIMARY KEY (id_invoice);


--
-- Name: saas_payment_methods saas_payment_methods_code_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.saas_payment_methods
    ADD CONSTRAINT saas_payment_methods_code_key UNIQUE (code);


--
-- Name: saas_payment_methods saas_payment_methods_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.saas_payment_methods
    ADD CONSTRAINT saas_payment_methods_pkey PRIMARY KEY (id_payment_method);


--
-- Name: saas_payment_types saas_payment_types_code_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.saas_payment_types
    ADD CONSTRAINT saas_payment_types_code_key UNIQUE (code);


--
-- Name: saas_payment_types saas_payment_types_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.saas_payment_types
    ADD CONSTRAINT saas_payment_types_pkey PRIMARY KEY (id_payment_type);


--
-- Name: saas_plans saas_plans_code_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.saas_plans
    ADD CONSTRAINT saas_plans_code_key UNIQUE (code);


--
-- Name: saas_plans saas_plans_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.saas_plans
    ADD CONSTRAINT saas_plans_pkey PRIMARY KEY (id_plan);


--
-- Name: saas_subscriptions saas_subscriptions_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.saas_subscriptions
    ADD CONSTRAINT saas_subscriptions_pkey PRIMARY KEY (id_subscription);


--
-- Name: saas_subscriptions saas_subscriptions_tenant_id_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.saas_subscriptions
    ADD CONSTRAINT saas_subscriptions_tenant_id_key UNIQUE (tenant_id);


--
-- Name: sys_sessoes_refresh_tokens sessoes_refresh_tokens_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_sessoes_refresh_tokens
    ADD CONSTRAINT sessoes_refresh_tokens_pkey PRIMARY KEY (id_sessao);


--
-- Name: sys_sessoes_refresh_tokens sessoes_refresh_tokens_token_hash_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_sessoes_refresh_tokens
    ADD CONSTRAINT sessoes_refresh_tokens_token_hash_key UNIQUE (token_hash);


--
-- Name: campo_transferencias_atribuicao transferencias_atribuicao_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_transferencias_atribuicao
    ADD CONSTRAINT transferencias_atribuicao_pkey PRIMARY KEY (id_transferencia);


--
-- Name: pesq_amostras_dimensao uq_amostra_dimensao; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_amostras_dimensao
    ADD CONSTRAINT uq_amostra_dimensao UNIQUE (id_amostra, nome_dimensao);


--
-- Name: pesq_cenario_candidatos uq_cenario_candidato; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_cenario_candidatos
    ADD CONSTRAINT uq_cenario_candidato UNIQUE (id_cenario, id_candidato_produto);


--
-- Name: pesq_amostras_cotas uq_cota_dimensao_bairro_categoria; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_amostras_cotas
    ADD CONSTRAINT uq_cota_dimensao_bairro_categoria UNIQUE (id_amostra_dimensao, id_bairro, categoria);


--
-- Name: geo_demografia_ibge uq_demografia_estrato; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_demografia_ibge
    ADD CONSTRAINT uq_demografia_estrato UNIQUE NULLS NOT DISTINCT (id_municipio, id_bairro, dimensao, categoria);


--
-- Name: geo_eleitorado_tse uq_eleitorado_corte; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_eleitorado_tse
    ADD CONSTRAINT uq_eleitorado_corte UNIQUE NULLS NOT DISTINCT (id_municipio, id_bairro, ano_referencia, mes_referencia, zona_eleitoral, secao_eleitoral);


--
-- Name: form_opcoes_resposta uq_grupo_ordem; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_opcoes_resposta
    ADD CONSTRAINT uq_grupo_ordem UNIQUE (id_grupo_opcao, ordem_exibicao);


--
-- Name: form_opcoes_resposta uq_grupo_rotulo; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_opcoes_resposta
    ADD CONSTRAINT uq_grupo_rotulo UNIQUE (id_grupo_opcao, rotulo);


--
-- Name: geo_bairros_ibge uq_municipio_bairro; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_bairros_ibge
    ADD CONSTRAINT uq_municipio_bairro UNIQUE (id_municipio, nome_bairro);


--
-- Name: form_perguntas_grupos_opcoes uq_org_grupo_opcao; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_perguntas_grupos_opcoes
    ADD CONSTRAINT uq_org_grupo_opcao UNIQUE (id_organizacao, nome_grupo);


--
-- Name: geo_regiao_zonas uq_org_municipio_regiao; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_regiao_zonas
    ADD CONSTRAINT uq_org_municipio_regiao UNIQUE (id_organizacao, id_municipio, nome_regiao);


--
-- Name: form_perguntas uq_org_pergunta_identificador; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_perguntas
    ADD CONSTRAINT uq_org_pergunta_identificador UNIQUE (id_organizacao, identificador_tecnico);


--
-- Name: campo_profissionais uq_org_profissional_cpf; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_profissionais
    ADD CONSTRAINT uq_org_profissional_cpf UNIQUE (id_organizacao, cpf_cnpj);


--
-- Name: campo_atribuicao_pesquisadores uq_pesquisa_pesquisador_bairro_lote; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_atribuicao_pesquisadores
    ADD CONSTRAINT uq_pesquisa_pesquisador_bairro_lote UNIQUE (id_pesquisa, id_profissional, id_bairro, lote_setor);


--
-- Name: form_questionario_perguntas uq_questionario_ordem; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_questionario_perguntas
    ADD CONSTRAINT uq_questionario_ordem UNIQUE (id_questionario, ordem);


--
-- Name: sys_usuarios usuarios_email_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_usuarios
    ADD CONSTRAINT usuarios_email_key UNIQUE (email);


--
-- Name: sys_usuarios usuarios_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_usuarios
    ADD CONSTRAINT usuarios_pkey PRIMARY KEY (id_usuario);


--
-- Name: idx_amostras_cotas_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_amostras_cotas_org ON public.pesq_amostras_cotas USING btree (id_organizacao);


--
-- Name: idx_amostras_dimensao_amostra; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_amostras_dimensao_amostra ON public.pesq_amostras_dimensao USING btree (id_amostra);


--
-- Name: idx_amostras_dimensao_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_amostras_dimensao_org ON public.pesq_amostras_dimensao USING btree (id_organizacao);


--
-- Name: idx_amostras_eleitorado_tse; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_amostras_eleitorado_tse ON public.pesq_amostras USING btree (id_eleitorado_tse);


--
-- Name: idx_amostras_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_amostras_org ON public.pesq_amostras USING btree (id_organizacao);


--
-- Name: idx_atrib_pesquisa_bairro; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_atrib_pesquisa_bairro ON public.campo_atribuicao_pesquisadores USING btree (id_pesquisa, id_bairro);


--
-- Name: idx_atrib_pesquisador; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_atrib_pesquisador ON public.campo_atribuicao_pesquisadores USING btree (id_profissional);


--
-- Name: idx_atribuicao_pesquisadores_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_atribuicao_pesquisadores_org ON public.campo_atribuicao_pesquisadores USING btree (id_organizacao);


--
-- Name: idx_bairros_municipio; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_bairros_municipio ON public.geo_bairros_ibge USING btree (id_municipio);


--
-- Name: idx_bairros_regiao_zona; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_bairros_regiao_zona ON public.geo_bairros_ibge USING btree (id_regiao_zona);


--
-- Name: idx_candidatos_produtos_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_candidatos_produtos_org ON public.pesq_candidatos_produtos USING btree (id_organizacao);


--
-- Name: idx_cenario_cand_candidato; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_cenario_cand_candidato ON public.pesq_cenario_candidatos USING btree (id_candidato_produto);


--
-- Name: idx_cenario_cand_cenario; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_cenario_cand_cenario ON public.pesq_cenario_candidatos USING btree (id_cenario);


--
-- Name: idx_cenario_candidatos_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_cenario_candidatos_org ON public.pesq_cenario_candidatos USING btree (id_organizacao);


--
-- Name: idx_cenarios_pesquisa; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_cenarios_pesquisa ON public.pesq_cenarios_pesquisa USING btree (id_pesquisa);


--
-- Name: idx_cenarios_pesquisa_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_cenarios_pesquisa_org ON public.pesq_cenarios_pesquisa USING btree (id_organizacao);


--
-- Name: idx_cotas_amostra_dimensao; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_cotas_amostra_dimensao ON public.pesq_amostras_cotas USING btree (id_amostra_dimensao);


--
-- Name: idx_cotas_bairro; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_cotas_bairro ON public.pesq_amostras_cotas USING btree (id_bairro);


--
-- Name: idx_cubo_demografia; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_cubo_demografia ON public.mv_cubo_analitico_pesquisas USING btree (sexo, faixa_etaria, escolaridade);


--
-- Name: idx_cubo_org_pesquisa_cenario; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_cubo_org_pesquisa_cenario ON public.mv_cubo_analitico_pesquisas USING btree (id_organizacao, id_pesquisa, id_cenario);


--
-- Name: idx_demografia_bairro; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_demografia_bairro ON public.geo_demografia_ibge USING btree (id_bairro);


--
-- Name: idx_demografia_dimensao; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_demografia_dimensao ON public.geo_demografia_ibge USING btree (dimensao, categoria);


--
-- Name: idx_demografia_ibge_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_demografia_ibge_org ON public.geo_demografia_ibge USING btree (id_organizacao);


--
-- Name: idx_eleitorado_tse_bairro; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_eleitorado_tse_bairro ON public.geo_eleitorado_tse USING btree (id_bairro);


--
-- Name: idx_eleitorado_tse_captura; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_eleitorado_tse_captura ON public.geo_eleitorado_tse USING btree (tipo_captura);


--
-- Name: idx_eleitorado_tse_mun_ano; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_eleitorado_tse_mun_ano ON public.geo_eleitorado_tse USING btree (id_municipio, ano_referencia);


--
-- Name: idx_eleitorado_tse_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_eleitorado_tse_org ON public.geo_eleitorado_tse USING btree (id_organizacao);


--
-- Name: idx_estados_regiao; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_estados_regiao ON public.geo_estados USING btree (regiao);


--
-- Name: idx_grupos_opcoes_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_grupos_opcoes_org ON public.form_perguntas_grupos_opcoes USING btree (id_organizacao);


--
-- Name: idx_hist_desbloqueio_master; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_hist_desbloqueio_master ON public.sys_historico_desbloqueio_pesquisas USING btree (id_usuario_master);


--
-- Name: idx_hist_desbloqueio_pesquisa; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_hist_desbloqueio_pesquisa ON public.sys_historico_desbloqueio_pesquisas USING btree (id_pesquisa);


--
-- Name: idx_historico_desbloqueio_pesquisas_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_historico_desbloqueio_pesquisas_org ON public.sys_historico_desbloqueio_pesquisas USING btree (id_organizacao);


--
-- Name: idx_historico_reatribuicao_questionarios_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_historico_reatribuicao_questionarios_org ON public.campo_historico_reatribuicao_questionarios USING btree (id_organizacao);


--
-- Name: idx_itens_bateria_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_itens_bateria_org ON public.form_perguntas_itens_bateria USING btree (id_organizacao);


--
-- Name: idx_itens_bateria_pergunta; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_itens_bateria_pergunta ON public.form_perguntas_itens_bateria USING btree (id_pergunta);


--
-- Name: idx_logs_auth_org_data; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_logs_auth_org_data ON public.sys_logs_autenticacao USING btree (id_organizacao, data_evento DESC);


--
-- Name: idx_municipios_estado; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_municipios_estado ON public.geo_municipios USING btree (id_estado);


--
-- Name: idx_opcoes_grupo; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_opcoes_grupo ON public.form_opcoes_resposta USING btree (id_grupo_opcao);


--
-- Name: idx_opcoes_resposta_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_opcoes_resposta_org ON public.form_opcoes_resposta USING btree (id_organizacao);


--
-- Name: idx_perguntas_grupo; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_perguntas_grupo ON public.form_perguntas USING btree (id_grupo_opcao);


--
-- Name: idx_perguntas_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_perguntas_org ON public.form_perguntas USING btree (id_organizacao);


--
-- Name: idx_pesquisas_amostra; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_pesquisas_amostra ON public.pesq_pesquisas USING btree (id_amostra);


--
-- Name: idx_pesquisas_bloqueada; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_pesquisas_bloqueada ON public.pesq_pesquisas USING btree (is_bloqueada);


--
-- Name: idx_pesquisas_fechada_por; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_pesquisas_fechada_por ON public.pesq_pesquisas USING btree (fechada_por);


--
-- Name: idx_pesquisas_municipio; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_pesquisas_municipio ON public.pesq_pesquisas USING btree (id_municipio);


--
-- Name: idx_pesquisas_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_pesquisas_org ON public.pesq_pesquisas USING btree (id_organizacao);


--
-- Name: idx_pesquisas_profissional; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_pesquisas_profissional ON public.pesq_pesquisas USING btree (id_profissional);


--
-- Name: idx_pesquisas_usuario; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_pesquisas_usuario ON public.pesq_pesquisas USING btree (id_usuario);


--
-- Name: idx_pessoas_bairro; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_pessoas_bairro ON public.campo_pessoas USING btree (id_bairro);


--
-- Name: idx_pessoas_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_pessoas_org ON public.campo_pessoas USING btree (id_organizacao);


--
-- Name: idx_profissionais_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_profissionais_org ON public.campo_profissionais USING btree (id_organizacao);


--
-- Name: idx_qp_perg_cenario; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_qp_perg_cenario ON public.form_questionario_perguntas USING btree (id_cenario);


--
-- Name: idx_qp_perg_pergunta; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_qp_perg_pergunta ON public.form_questionario_perguntas USING btree (id_pergunta);


--
-- Name: idx_qp_perg_questionario; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_qp_perg_questionario ON public.form_questionario_perguntas USING btree (id_questionario);


--
-- Name: idx_qp_pesquisa_pessoa; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_qp_pesquisa_pessoa ON public.campo_questionarios_pessoas USING btree (id_pesquisa, id_pessoa);


--
-- Name: idx_qp_pesquisador; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_qp_pesquisador ON public.campo_questionarios_pessoas USING btree (id_pesquisador);


--
-- Name: idx_qp_pessoa; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_qp_pessoa ON public.campo_questionarios_pessoas USING btree (id_pessoa);


--
-- Name: idx_qp_questionario; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_qp_questionario ON public.campo_questionarios_pessoas USING btree (id_questionario);


--
-- Name: idx_questionario_perguntas_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_questionario_perguntas_org ON public.form_questionario_perguntas USING btree (id_organizacao);


--
-- Name: idx_questionarios_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_questionarios_org ON public.form_questionarios USING btree (id_organizacao);


--
-- Name: idx_questionarios_pesquisa; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_questionarios_pesquisa ON public.form_questionarios USING btree (id_pesquisa);


--
-- Name: idx_questionarios_pessoas_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_questionarios_pessoas_org ON public.campo_questionarios_pessoas USING btree (id_organizacao);


--
-- Name: idx_reatrib_questionario; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_reatrib_questionario ON public.campo_historico_reatribuicao_questionarios USING btree (id_questionario_pessoa);


--
-- Name: idx_regiao_zonas_municipio; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_regiao_zonas_municipio ON public.geo_regiao_zonas USING btree (id_municipio);


--
-- Name: idx_regiao_zonas_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_regiao_zonas_org ON public.geo_regiao_zonas USING btree (id_organizacao);


--
-- Name: idx_relatorios_pesquisa; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_relatorios_pesquisa ON public.pesq_relatorios_tabulacao USING btree (id_pesquisa);


--
-- Name: idx_relatorios_tabulacao_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_relatorios_tabulacao_org ON public.pesq_relatorios_tabulacao USING btree (id_organizacao);


--
-- Name: idx_respostas_candidato; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_respostas_candidato ON public.campo_respostas USING btree (id_candidato_produto);


--
-- Name: idx_respostas_cenario; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_respostas_cenario ON public.campo_respostas USING btree (id_cenario);


--
-- Name: idx_respostas_item_bateria; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_respostas_item_bateria ON public.campo_respostas USING btree (id_item_bateria);


--
-- Name: idx_respostas_opcao; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_respostas_opcao ON public.campo_respostas USING btree (id_opcao);


--
-- Name: idx_respostas_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_respostas_org ON public.campo_respostas USING btree (id_organizacao);


--
-- Name: idx_respostas_pergunta_cenario; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_respostas_pergunta_cenario ON public.campo_respostas USING btree (id_questionario_pergunta, id_cenario);


--
-- Name: idx_respostas_questionario_pessoa; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_respostas_questionario_pessoa ON public.campo_respostas USING btree (id_questionario_pessoa);


--
-- Name: idx_saas_invoices_tenant; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_saas_invoices_tenant ON public.saas_invoices USING btree (tenant_id, created_at DESC);


--
-- Name: idx_sessoes_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_sessoes_org ON public.sys_sessoes_refresh_tokens USING btree (id_organizacao);


--
-- Name: idx_sessoes_usuario; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_sessoes_usuario ON public.sys_sessoes_refresh_tokens USING btree (id_usuario, revogado);


--
-- Name: idx_transf_destino; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_transf_destino ON public.campo_transferencias_atribuicao USING btree (id_pesquisador_destino);


--
-- Name: idx_transf_origem; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_transf_origem ON public.campo_transferencias_atribuicao USING btree (id_pesquisador_origem);


--
-- Name: idx_transf_pesquisa; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_transf_pesquisa ON public.campo_transferencias_atribuicao USING btree (id_pesquisa);


--
-- Name: idx_transferencias_atribuicao_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_transferencias_atribuicao_org ON public.campo_transferencias_atribuicao USING btree (id_organizacao);


--
-- Name: idx_usuarios_cargo; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_usuarios_cargo ON public.sys_usuarios USING btree (cargo);


--
-- Name: idx_usuarios_org; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_usuarios_org ON public.sys_usuarios USING btree (id_organizacao);


--
-- Name: uq_resposta_candidato_unico; Type: INDEX; Schema: public; Owner: postgres
--

CREATE UNIQUE INDEX uq_resposta_candidato_unico ON public.campo_respostas USING btree (id_questionario_pessoa, id_questionario_pergunta, id_candidato_produto) WHERE (id_candidato_produto IS NOT NULL);


--
-- Name: uq_resposta_especial_unica; Type: INDEX; Schema: public; Owner: postgres
--

CREATE UNIQUE INDEX uq_resposta_especial_unica ON public.campo_respostas USING btree (id_questionario_pessoa, id_questionario_pergunta, codigo_especial) WHERE (codigo_especial IS NOT NULL);


--
-- Name: campo_questionarios_pessoas trg_auditar_troca_pesquisador; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auditar_troca_pesquisador AFTER UPDATE OF id_pesquisador ON public.campo_questionarios_pessoas FOR EACH ROW EXECUTE FUNCTION public.trg_auditoria_reatribuicao_entrevista();


--
-- Name: pesq_amostras trg_auto_tenant_amostras; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_amostras BEFORE INSERT ON public.pesq_amostras FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: pesq_amostras_cotas trg_auto_tenant_amostras_cotas; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_amostras_cotas BEFORE INSERT ON public.pesq_amostras_cotas FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: pesq_amostras_dimensao trg_auto_tenant_amostras_dimensao; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_amostras_dimensao BEFORE INSERT ON public.pesq_amostras_dimensao FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: campo_atribuicao_pesquisadores trg_auto_tenant_atribuicao_pesquisadores; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_atribuicao_pesquisadores BEFORE INSERT ON public.campo_atribuicao_pesquisadores FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: pesq_candidatos_produtos trg_auto_tenant_candidatos_produtos; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_candidatos_produtos BEFORE INSERT ON public.pesq_candidatos_produtos FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: pesq_cenario_candidatos trg_auto_tenant_cenario_candidatos; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_cenario_candidatos BEFORE INSERT ON public.pesq_cenario_candidatos FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: pesq_cenarios_pesquisa trg_auto_tenant_cenarios_pesquisa; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_cenarios_pesquisa BEFORE INSERT ON public.pesq_cenarios_pesquisa FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: form_perguntas_grupos_opcoes trg_auto_tenant_grupos_opcoes; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_grupos_opcoes BEFORE INSERT ON public.form_perguntas_grupos_opcoes FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: sys_historico_desbloqueio_pesquisas trg_auto_tenant_historico_desbloqueio_pesquisas; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_historico_desbloqueio_pesquisas BEFORE INSERT ON public.sys_historico_desbloqueio_pesquisas FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: campo_historico_reatribuicao_questionarios trg_auto_tenant_historico_reatribuicao_questionarios; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_historico_reatribuicao_questionarios BEFORE INSERT ON public.campo_historico_reatribuicao_questionarios FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: form_perguntas_itens_bateria trg_auto_tenant_itens_bateria; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_itens_bateria BEFORE INSERT ON public.form_perguntas_itens_bateria FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: form_opcoes_resposta trg_auto_tenant_opcoes_resposta; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_opcoes_resposta BEFORE INSERT ON public.form_opcoes_resposta FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: form_perguntas trg_auto_tenant_perguntas; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_perguntas BEFORE INSERT ON public.form_perguntas FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: pesq_pesquisas trg_auto_tenant_pesquisas; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_pesquisas BEFORE INSERT ON public.pesq_pesquisas FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: campo_pessoas trg_auto_tenant_pessoas; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_pessoas BEFORE INSERT ON public.campo_pessoas FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: campo_profissionais trg_auto_tenant_profissionais; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_profissionais BEFORE INSERT ON public.campo_profissionais FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: form_questionario_perguntas trg_auto_tenant_questionario_perguntas; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_questionario_perguntas BEFORE INSERT ON public.form_questionario_perguntas FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: form_questionarios trg_auto_tenant_questionarios; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_questionarios BEFORE INSERT ON public.form_questionarios FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: campo_questionarios_pessoas trg_auto_tenant_questionarios_pessoas; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_questionarios_pessoas BEFORE INSERT ON public.campo_questionarios_pessoas FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: geo_regiao_zonas trg_auto_tenant_regiao_zonas; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_regiao_zonas BEFORE INSERT ON public.geo_regiao_zonas FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: pesq_relatorios_tabulacao trg_auto_tenant_relatorios_tabulacao; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_relatorios_tabulacao BEFORE INSERT ON public.pesq_relatorios_tabulacao FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: campo_respostas trg_auto_tenant_respostas; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_respostas BEFORE INSERT ON public.campo_respostas FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: campo_transferencias_atribuicao trg_auto_tenant_transferencias_atribuicao; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_transferencias_atribuicao BEFORE INSERT ON public.campo_transferencias_atribuicao FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: sys_usuarios trg_auto_tenant_usuarios; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auto_tenant_usuarios BEFORE INSERT ON public.sys_usuarios FOR EACH ROW EXECUTE FUNCTION public.fn_auto_set_tenant();


--
-- Name: pesq_pesquisas trg_bloqueio_imutavel_pesquisas; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_bloqueio_imutavel_pesquisas BEFORE DELETE OR UPDATE ON public.pesq_pesquisas FOR EACH ROW EXECUTE FUNCTION public.trg_proibir_alteracao_pesquisa_fechada();


--
-- Name: pesq_pesquisas trg_pesquisas_atualizado_em; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_pesquisas_atualizado_em BEFORE UPDATE ON public.pesq_pesquisas FOR EACH ROW EXECUTE FUNCTION public.trg_set_atualizado_em();


--
-- Name: campo_respostas trg_proteger_respostas_pesquisa_fechada; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_proteger_respostas_pesquisa_fechada BEFORE INSERT OR DELETE OR UPDATE ON public.campo_respostas FOR EACH ROW EXECUTE FUNCTION public.trg_proibir_adulteracao_respostas_pesquisa_fechada();


--
-- Name: pesq_pesquisas trg_rbac_despacho_tse; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_rbac_despacho_tse BEFORE UPDATE ON public.pesq_pesquisas FOR EACH ROW EXECUTE FUNCTION public.trg_validar_despacho_tse();


--
-- Name: pesq_relatorios_tabulacao trg_relatorios_atualizado_em; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_relatorios_atualizado_em BEFORE UPDATE ON public.pesq_relatorios_tabulacao FOR EACH ROW EXECUTE FUNCTION public.trg_set_atualizado_em();


--
-- Name: geo_eleitorado_tse trg_sync_eleitorado_tse; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_sync_eleitorado_tse AFTER INSERT OR UPDATE ON public.geo_eleitorado_tse FOR EACH ROW EXECUTE FUNCTION public.trg_sincronizar_dados_eleitorado_base();


--
-- Name: campo_respostas trg_valida_cardinalidade_respostas; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_valida_cardinalidade_respostas BEFORE INSERT OR UPDATE ON public.campo_respostas FOR EACH ROW EXECUTE FUNCTION public.trg_validar_cardinalidade_respostas();


--
-- Name: pesq_amostras trg_valida_eleitorado_amostra; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_valida_eleitorado_amostra BEFORE INSERT OR UPDATE OF id_eleitorado_tse ON public.pesq_amostras FOR EACH ROW EXECUTE FUNCTION public.trg_validar_eleitorado_amostra();


--
-- Name: pesq_amostras_cotas amostras_cotas_id_amostra_dimensao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_amostras_cotas
    ADD CONSTRAINT amostras_cotas_id_amostra_dimensao_fkey FOREIGN KEY (id_amostra_dimensao) REFERENCES public.pesq_amostras_dimensao(id_amostra_dimensao) ON DELETE CASCADE;


--
-- Name: pesq_amostras_cotas amostras_cotas_id_bairro_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_amostras_cotas
    ADD CONSTRAINT amostras_cotas_id_bairro_fkey FOREIGN KEY (id_bairro) REFERENCES public.geo_bairros_ibge(id_bairro) ON DELETE CASCADE;


--
-- Name: pesq_amostras_cotas amostras_cotas_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_amostras_cotas
    ADD CONSTRAINT amostras_cotas_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: pesq_amostras_dimensao amostras_dimensao_id_amostra_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_amostras_dimensao
    ADD CONSTRAINT amostras_dimensao_id_amostra_fkey FOREIGN KEY (id_amostra) REFERENCES public.pesq_amostras(id_amostra) ON DELETE CASCADE;


--
-- Name: pesq_amostras_dimensao amostras_dimensao_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_amostras_dimensao
    ADD CONSTRAINT amostras_dimensao_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: pesq_amostras amostras_id_eleitorado_tse_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_amostras
    ADD CONSTRAINT amostras_id_eleitorado_tse_fkey FOREIGN KEY (id_eleitorado_tse) REFERENCES public.geo_eleitorado_tse(id_eleitorado_tse) ON DELETE RESTRICT;


--
-- Name: pesq_amostras amostras_id_municipio_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_amostras
    ADD CONSTRAINT amostras_id_municipio_fkey FOREIGN KEY (id_municipio) REFERENCES public.geo_municipios(id_municipio);


--
-- Name: pesq_amostras amostras_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_amostras
    ADD CONSTRAINT amostras_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: campo_atribuicao_pesquisadores atribuicao_pesquisadores_id_bairro_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_atribuicao_pesquisadores
    ADD CONSTRAINT atribuicao_pesquisadores_id_bairro_fkey FOREIGN KEY (id_bairro) REFERENCES public.geo_bairros_ibge(id_bairro);


--
-- Name: campo_atribuicao_pesquisadores atribuicao_pesquisadores_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_atribuicao_pesquisadores
    ADD CONSTRAINT atribuicao_pesquisadores_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: campo_atribuicao_pesquisadores atribuicao_pesquisadores_id_pesquisa_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_atribuicao_pesquisadores
    ADD CONSTRAINT atribuicao_pesquisadores_id_pesquisa_fkey FOREIGN KEY (id_pesquisa) REFERENCES public.pesq_pesquisas(id_pesquisa) ON DELETE CASCADE;


--
-- Name: campo_atribuicao_pesquisadores atribuicao_pesquisadores_id_profissional_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_atribuicao_pesquisadores
    ADD CONSTRAINT atribuicao_pesquisadores_id_profissional_fkey FOREIGN KEY (id_profissional) REFERENCES public.campo_profissionais(id_profissional);


--
-- Name: geo_bairros_ibge bairros_ibge_id_municipio_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_bairros_ibge
    ADD CONSTRAINT bairros_ibge_id_municipio_fkey FOREIGN KEY (id_municipio) REFERENCES public.geo_municipios(id_municipio) ON DELETE CASCADE;


--
-- Name: geo_bairros_ibge bairros_ibge_id_regiao_zona_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_bairros_ibge
    ADD CONSTRAINT bairros_ibge_id_regiao_zona_fkey FOREIGN KEY (id_regiao_zona) REFERENCES public.geo_regiao_zonas(id_regiao_zona) ON DELETE RESTRICT;


--
-- Name: pesq_candidatos_produtos candidatos_produtos_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_candidatos_produtos
    ADD CONSTRAINT candidatos_produtos_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: pesq_cenario_candidatos cenario_candidatos_id_candidato_produto_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_cenario_candidatos
    ADD CONSTRAINT cenario_candidatos_id_candidato_produto_fkey FOREIGN KEY (id_candidato_produto) REFERENCES public.pesq_candidatos_produtos(id_candidato_produto);


--
-- Name: pesq_cenario_candidatos cenario_candidatos_id_cenario_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_cenario_candidatos
    ADD CONSTRAINT cenario_candidatos_id_cenario_fkey FOREIGN KEY (id_cenario) REFERENCES public.pesq_cenarios_pesquisa(id_cenario) ON DELETE CASCADE;


--
-- Name: pesq_cenario_candidatos cenario_candidatos_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_cenario_candidatos
    ADD CONSTRAINT cenario_candidatos_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: pesq_cenarios_pesquisa cenarios_pesquisa_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_cenarios_pesquisa
    ADD CONSTRAINT cenarios_pesquisa_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: pesq_cenarios_pesquisa cenarios_pesquisa_id_pesquisa_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_cenarios_pesquisa
    ADD CONSTRAINT cenarios_pesquisa_id_pesquisa_fkey FOREIGN KEY (id_pesquisa) REFERENCES public.pesq_pesquisas(id_pesquisa) ON DELETE CASCADE;


--
-- Name: geo_demografia_ibge demografia_ibge_id_bairro_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_demografia_ibge
    ADD CONSTRAINT demografia_ibge_id_bairro_fkey FOREIGN KEY (id_bairro) REFERENCES public.geo_bairros_ibge(id_bairro) ON DELETE CASCADE;


--
-- Name: geo_demografia_ibge demografia_ibge_id_municipio_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_demografia_ibge
    ADD CONSTRAINT demografia_ibge_id_municipio_fkey FOREIGN KEY (id_municipio) REFERENCES public.geo_municipios(id_municipio) ON DELETE CASCADE;


--
-- Name: geo_demografia_ibge demografia_ibge_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_demografia_ibge
    ADD CONSTRAINT demografia_ibge_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: geo_eleitorado_tse eleitorado_tse_id_bairro_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_eleitorado_tse
    ADD CONSTRAINT eleitorado_tse_id_bairro_fkey FOREIGN KEY (id_bairro) REFERENCES public.geo_bairros_ibge(id_bairro) ON DELETE CASCADE;


--
-- Name: geo_eleitorado_tse eleitorado_tse_id_municipio_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_eleitorado_tse
    ADD CONSTRAINT eleitorado_tse_id_municipio_fkey FOREIGN KEY (id_municipio) REFERENCES public.geo_municipios(id_municipio) ON DELETE CASCADE;


--
-- Name: geo_eleitorado_tse eleitorado_tse_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_eleitorado_tse
    ADD CONSTRAINT eleitorado_tse_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: geo_eleitorado_tse eleitorado_tse_id_usuario_captura_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_eleitorado_tse
    ADD CONSTRAINT eleitorado_tse_id_usuario_captura_fkey FOREIGN KEY (id_usuario_captura) REFERENCES public.sys_usuarios(id_usuario);


--
-- Name: form_perguntas_grupos_opcoes grupos_opcoes_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_perguntas_grupos_opcoes
    ADD CONSTRAINT grupos_opcoes_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: sys_historico_desbloqueio_pesquisas historico_desbloqueio_pesquisas_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_historico_desbloqueio_pesquisas
    ADD CONSTRAINT historico_desbloqueio_pesquisas_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: sys_historico_desbloqueio_pesquisas historico_desbloqueio_pesquisas_id_pesquisa_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_historico_desbloqueio_pesquisas
    ADD CONSTRAINT historico_desbloqueio_pesquisas_id_pesquisa_fkey FOREIGN KEY (id_pesquisa) REFERENCES public.pesq_pesquisas(id_pesquisa) ON DELETE RESTRICT;


--
-- Name: sys_historico_desbloqueio_pesquisas historico_desbloqueio_pesquisas_id_usuario_master_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_historico_desbloqueio_pesquisas
    ADD CONSTRAINT historico_desbloqueio_pesquisas_id_usuario_master_fkey FOREIGN KEY (id_usuario_master) REFERENCES public.sys_usuarios(id_usuario) ON DELETE RESTRICT;


--
-- Name: campo_historico_reatribuicao_questionarios historico_reatribuicao_questionari_id_pesquisador_anterior_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_historico_reatribuicao_questionarios
    ADD CONSTRAINT historico_reatribuicao_questionari_id_pesquisador_anterior_fkey FOREIGN KEY (id_pesquisador_anterior) REFERENCES public.campo_profissionais(id_profissional);


--
-- Name: campo_historico_reatribuicao_questionarios historico_reatribuicao_questionario_id_questionario_pessoa_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_historico_reatribuicao_questionarios
    ADD CONSTRAINT historico_reatribuicao_questionario_id_questionario_pessoa_fkey FOREIGN KEY (id_questionario_pessoa) REFERENCES public.campo_questionarios_pessoas(id_questionario_pessoa) ON DELETE CASCADE;


--
-- Name: campo_historico_reatribuicao_questionarios historico_reatribuicao_questionario_id_usuario_autorizador_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_historico_reatribuicao_questionarios
    ADD CONSTRAINT historico_reatribuicao_questionario_id_usuario_autorizador_fkey FOREIGN KEY (id_usuario_autorizador) REFERENCES public.sys_usuarios(id_usuario);


--
-- Name: campo_historico_reatribuicao_questionarios historico_reatribuicao_questionarios_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_historico_reatribuicao_questionarios
    ADD CONSTRAINT historico_reatribuicao_questionarios_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: campo_historico_reatribuicao_questionarios historico_reatribuicao_questionarios_id_pesquisador_novo_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_historico_reatribuicao_questionarios
    ADD CONSTRAINT historico_reatribuicao_questionarios_id_pesquisador_novo_fkey FOREIGN KEY (id_pesquisador_novo) REFERENCES public.campo_profissionais(id_profissional);


--
-- Name: form_perguntas_itens_bateria itens_bateria_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_perguntas_itens_bateria
    ADD CONSTRAINT itens_bateria_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: form_perguntas_itens_bateria itens_bateria_id_pergunta_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_perguntas_itens_bateria
    ADD CONSTRAINT itens_bateria_id_pergunta_fkey FOREIGN KEY (id_pergunta) REFERENCES public.form_perguntas(id_pergunta) ON DELETE CASCADE;


--
-- Name: sys_logs_autenticacao logs_autenticacao_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_logs_autenticacao
    ADD CONSTRAINT logs_autenticacao_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE SET NULL;


--
-- Name: sys_logs_autenticacao logs_autenticacao_id_profissional_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_logs_autenticacao
    ADD CONSTRAINT logs_autenticacao_id_profissional_fkey FOREIGN KEY (id_profissional) REFERENCES public.campo_profissionais(id_profissional) ON DELETE SET NULL;


--
-- Name: sys_logs_autenticacao logs_autenticacao_id_usuario_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_logs_autenticacao
    ADD CONSTRAINT logs_autenticacao_id_usuario_fkey FOREIGN KEY (id_usuario) REFERENCES public.sys_usuarios(id_usuario) ON DELETE SET NULL;


--
-- Name: geo_municipios municipios_id_estado_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_municipios
    ADD CONSTRAINT municipios_id_estado_fkey FOREIGN KEY (id_estado) REFERENCES public.geo_estados(id_estado) ON DELETE RESTRICT;


--
-- Name: form_opcoes_resposta opcoes_resposta_id_grupo_opcao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_opcoes_resposta
    ADD CONSTRAINT opcoes_resposta_id_grupo_opcao_fkey FOREIGN KEY (id_grupo_opcao) REFERENCES public.form_perguntas_grupos_opcoes(id_grupo_opcao) ON DELETE CASCADE;


--
-- Name: form_opcoes_resposta opcoes_resposta_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_opcoes_resposta
    ADD CONSTRAINT opcoes_resposta_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: sys_papel_permissoes papel_permissoes_codigo_papel_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_papel_permissoes
    ADD CONSTRAINT papel_permissoes_codigo_papel_fkey FOREIGN KEY (codigo_papel) REFERENCES public.sys_papeis_rbac(codigo_papel) ON DELETE CASCADE;


--
-- Name: sys_papel_permissoes papel_permissoes_codigo_permissao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_papel_permissoes
    ADD CONSTRAINT papel_permissoes_codigo_permissao_fkey FOREIGN KEY (codigo_permissao) REFERENCES public.sys_permissoes_rbac(codigo_permissao) ON DELETE CASCADE;


--
-- Name: form_perguntas perguntas_id_grupo_opcao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_perguntas
    ADD CONSTRAINT perguntas_id_grupo_opcao_fkey FOREIGN KEY (id_grupo_opcao) REFERENCES public.form_perguntas_grupos_opcoes(id_grupo_opcao);


--
-- Name: form_perguntas perguntas_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_perguntas
    ADD CONSTRAINT perguntas_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: pesq_pesquisas pesquisas_fechada_por_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_pesquisas
    ADD CONSTRAINT pesquisas_fechada_por_fkey FOREIGN KEY (fechada_por) REFERENCES public.sys_usuarios(id_usuario);


--
-- Name: pesq_pesquisas pesquisas_id_amostra_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_pesquisas
    ADD CONSTRAINT pesquisas_id_amostra_fkey FOREIGN KEY (id_amostra) REFERENCES public.pesq_amostras(id_amostra) ON DELETE RESTRICT;


--
-- Name: pesq_pesquisas pesquisas_id_municipio_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_pesquisas
    ADD CONSTRAINT pesquisas_id_municipio_fkey FOREIGN KEY (id_municipio) REFERENCES public.geo_municipios(id_municipio);


--
-- Name: pesq_pesquisas pesquisas_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_pesquisas
    ADD CONSTRAINT pesquisas_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: pesq_pesquisas pesquisas_id_profissional_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_pesquisas
    ADD CONSTRAINT pesquisas_id_profissional_fkey FOREIGN KEY (id_profissional) REFERENCES public.campo_profissionais(id_profissional);


--
-- Name: pesq_pesquisas pesquisas_id_usuario_criador_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_pesquisas
    ADD CONSTRAINT pesquisas_id_usuario_criador_fkey FOREIGN KEY (id_usuario_criador) REFERENCES public.sys_usuarios(id_usuario);


--
-- Name: pesq_pesquisas pesquisas_id_usuario_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_pesquisas
    ADD CONSTRAINT pesquisas_id_usuario_fkey FOREIGN KEY (id_usuario) REFERENCES public.sys_usuarios(id_usuario);


--
-- Name: campo_pessoas pessoas_id_bairro_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_pessoas
    ADD CONSTRAINT pessoas_id_bairro_fkey FOREIGN KEY (id_bairro) REFERENCES public.geo_bairros_ibge(id_bairro) ON DELETE SET NULL;


--
-- Name: campo_pessoas pessoas_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_pessoas
    ADD CONSTRAINT pessoas_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: campo_profissionais profissionais_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_profissionais
    ADD CONSTRAINT profissionais_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: form_questionario_perguntas questionario_perguntas_id_cenario_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_questionario_perguntas
    ADD CONSTRAINT questionario_perguntas_id_cenario_fkey FOREIGN KEY (id_cenario) REFERENCES public.pesq_cenarios_pesquisa(id_cenario);


--
-- Name: form_questionario_perguntas questionario_perguntas_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_questionario_perguntas
    ADD CONSTRAINT questionario_perguntas_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: form_questionario_perguntas questionario_perguntas_id_pergunta_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_questionario_perguntas
    ADD CONSTRAINT questionario_perguntas_id_pergunta_fkey FOREIGN KEY (id_pergunta) REFERENCES public.form_perguntas(id_pergunta);


--
-- Name: form_questionario_perguntas questionario_perguntas_id_questionario_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_questionario_perguntas
    ADD CONSTRAINT questionario_perguntas_id_questionario_fkey FOREIGN KEY (id_questionario) REFERENCES public.form_questionarios(id_questionario) ON DELETE CASCADE;


--
-- Name: form_questionario_perguntas questionario_perguntas_id_usuario_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_questionario_perguntas
    ADD CONSTRAINT questionario_perguntas_id_usuario_fkey FOREIGN KEY (id_usuario) REFERENCES public.sys_usuarios(id_usuario) ON DELETE SET NULL;


--
-- Name: form_questionarios questionarios_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_questionarios
    ADD CONSTRAINT questionarios_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: form_questionarios questionarios_id_pesquisa_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.form_questionarios
    ADD CONSTRAINT questionarios_id_pesquisa_fkey FOREIGN KEY (id_pesquisa) REFERENCES public.pesq_pesquisas(id_pesquisa) ON DELETE CASCADE;


--
-- Name: campo_questionarios_pessoas questionarios_pessoas_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_questionarios_pessoas
    ADD CONSTRAINT questionarios_pessoas_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: campo_questionarios_pessoas questionarios_pessoas_id_pesquisa_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_questionarios_pessoas
    ADD CONSTRAINT questionarios_pessoas_id_pesquisa_fkey FOREIGN KEY (id_pesquisa) REFERENCES public.pesq_pesquisas(id_pesquisa);


--
-- Name: campo_questionarios_pessoas questionarios_pessoas_id_pesquisador_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_questionarios_pessoas
    ADD CONSTRAINT questionarios_pessoas_id_pesquisador_fkey FOREIGN KEY (id_pesquisador) REFERENCES public.campo_profissionais(id_profissional);


--
-- Name: campo_questionarios_pessoas questionarios_pessoas_id_pessoa_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_questionarios_pessoas
    ADD CONSTRAINT questionarios_pessoas_id_pessoa_fkey FOREIGN KEY (id_pessoa) REFERENCES public.campo_pessoas(id_pessoa);


--
-- Name: campo_questionarios_pessoas questionarios_pessoas_id_questionario_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_questionarios_pessoas
    ADD CONSTRAINT questionarios_pessoas_id_questionario_fkey FOREIGN KEY (id_questionario) REFERENCES public.form_questionarios(id_questionario);


--
-- Name: geo_regiao_zonas regiao_zonas_id_municipio_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_regiao_zonas
    ADD CONSTRAINT regiao_zonas_id_municipio_fkey FOREIGN KEY (id_municipio) REFERENCES public.geo_municipios(id_municipio) ON DELETE CASCADE;


--
-- Name: geo_regiao_zonas regiao_zonas_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.geo_regiao_zonas
    ADD CONSTRAINT regiao_zonas_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: pesq_relatorios_tabulacao relatorios_tabulacao_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_relatorios_tabulacao
    ADD CONSTRAINT relatorios_tabulacao_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: pesq_relatorios_tabulacao relatorios_tabulacao_id_pesquisa_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_relatorios_tabulacao
    ADD CONSTRAINT relatorios_tabulacao_id_pesquisa_fkey FOREIGN KEY (id_pesquisa) REFERENCES public.pesq_pesquisas(id_pesquisa) ON DELETE CASCADE;


--
-- Name: pesq_relatorios_tabulacao relatorios_tabulacao_id_usuario_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pesq_relatorios_tabulacao
    ADD CONSTRAINT relatorios_tabulacao_id_usuario_fkey FOREIGN KEY (id_usuario) REFERENCES public.sys_usuarios(id_usuario);


--
-- Name: campo_respostas respostas_id_candidato_produto_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_respostas
    ADD CONSTRAINT respostas_id_candidato_produto_fkey FOREIGN KEY (id_candidato_produto) REFERENCES public.pesq_candidatos_produtos(id_candidato_produto);


--
-- Name: campo_respostas respostas_id_cenario_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_respostas
    ADD CONSTRAINT respostas_id_cenario_fkey FOREIGN KEY (id_cenario) REFERENCES public.pesq_cenarios_pesquisa(id_cenario);


--
-- Name: campo_respostas respostas_id_item_bateria_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_respostas
    ADD CONSTRAINT respostas_id_item_bateria_fkey FOREIGN KEY (id_item_bateria) REFERENCES public.form_perguntas_itens_bateria(id_item_bateria);


--
-- Name: campo_respostas respostas_id_opcao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_respostas
    ADD CONSTRAINT respostas_id_opcao_fkey FOREIGN KEY (id_opcao) REFERENCES public.form_opcoes_resposta(id_opcao);


--
-- Name: campo_respostas respostas_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_respostas
    ADD CONSTRAINT respostas_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: campo_respostas respostas_id_questionario_pergunta_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_respostas
    ADD CONSTRAINT respostas_id_questionario_pergunta_fkey FOREIGN KEY (id_questionario_pergunta) REFERENCES public.form_questionario_perguntas(id_questionario_pergunta);


--
-- Name: campo_respostas respostas_id_questionario_pessoa_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_respostas
    ADD CONSTRAINT respostas_id_questionario_pessoa_fkey FOREIGN KEY (id_questionario_pessoa) REFERENCES public.campo_questionarios_pessoas(id_questionario_pessoa) ON DELETE CASCADE;


--
-- Name: saas_invoices saas_invoices_id_subscription_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.saas_invoices
    ADD CONSTRAINT saas_invoices_id_subscription_fkey FOREIGN KEY (id_subscription) REFERENCES public.saas_subscriptions(id_subscription) ON DELETE SET NULL;


--
-- Name: saas_subscriptions saas_subscriptions_plan_code_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.saas_subscriptions
    ADD CONSTRAINT saas_subscriptions_plan_code_fkey FOREIGN KEY (plan_code) REFERENCES public.saas_plans(code);


--
-- Name: sys_sessoes_refresh_tokens sessoes_refresh_tokens_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_sessoes_refresh_tokens
    ADD CONSTRAINT sessoes_refresh_tokens_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: sys_sessoes_refresh_tokens sessoes_refresh_tokens_id_usuario_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_sessoes_refresh_tokens
    ADD CONSTRAINT sessoes_refresh_tokens_id_usuario_fkey FOREIGN KEY (id_usuario) REFERENCES public.sys_usuarios(id_usuario) ON DELETE CASCADE;


--
-- Name: campo_transferencias_atribuicao transferencias_atribuicao_id_atribuicao_destino_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_transferencias_atribuicao
    ADD CONSTRAINT transferencias_atribuicao_id_atribuicao_destino_fkey FOREIGN KEY (id_atribuicao_destino) REFERENCES public.campo_atribuicao_pesquisadores(id_atribuicao);


--
-- Name: campo_transferencias_atribuicao transferencias_atribuicao_id_atribuicao_origem_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_transferencias_atribuicao
    ADD CONSTRAINT transferencias_atribuicao_id_atribuicao_origem_fkey FOREIGN KEY (id_atribuicao_origem) REFERENCES public.campo_atribuicao_pesquisadores(id_atribuicao);


--
-- Name: campo_transferencias_atribuicao transferencias_atribuicao_id_autorizador_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_transferencias_atribuicao
    ADD CONSTRAINT transferencias_atribuicao_id_autorizador_fkey FOREIGN KEY (id_autorizador) REFERENCES public.sys_usuarios(id_usuario);


--
-- Name: campo_transferencias_atribuicao transferencias_atribuicao_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_transferencias_atribuicao
    ADD CONSTRAINT transferencias_atribuicao_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: campo_transferencias_atribuicao transferencias_atribuicao_id_pesquisa_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_transferencias_atribuicao
    ADD CONSTRAINT transferencias_atribuicao_id_pesquisa_fkey FOREIGN KEY (id_pesquisa) REFERENCES public.pesq_pesquisas(id_pesquisa) ON DELETE CASCADE;


--
-- Name: campo_transferencias_atribuicao transferencias_atribuicao_id_pesquisador_destino_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_transferencias_atribuicao
    ADD CONSTRAINT transferencias_atribuicao_id_pesquisador_destino_fkey FOREIGN KEY (id_pesquisador_destino) REFERENCES public.campo_profissionais(id_profissional);


--
-- Name: campo_transferencias_atribuicao transferencias_atribuicao_id_pesquisador_origem_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.campo_transferencias_atribuicao
    ADD CONSTRAINT transferencias_atribuicao_id_pesquisador_origem_fkey FOREIGN KEY (id_pesquisador_origem) REFERENCES public.campo_profissionais(id_profissional);


--
-- Name: sys_usuarios usuarios_id_nivel_acesso_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_usuarios
    ADD CONSTRAINT usuarios_id_nivel_acesso_fkey FOREIGN KEY (id_nivel_acesso) REFERENCES public.sys_niveis_acesso(id_nivel_acesso);


--
-- Name: sys_usuarios usuarios_id_organizacao_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sys_usuarios
    ADD CONSTRAINT usuarios_id_organizacao_fkey FOREIGN KEY (id_organizacao) REFERENCES public.sys_organizacoes(id_organizacao) ON DELETE CASCADE;


--
-- Name: campo_atribuicao_pesquisadores; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.campo_atribuicao_pesquisadores ENABLE ROW LEVEL SECURITY;

--
-- Name: campo_historico_reatribuicao_questionarios; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.campo_historico_reatribuicao_questionarios ENABLE ROW LEVEL SECURITY;

--
-- Name: campo_pessoas; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.campo_pessoas ENABLE ROW LEVEL SECURITY;

--
-- Name: campo_profissionais; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.campo_profissionais ENABLE ROW LEVEL SECURITY;

--
-- Name: campo_questionarios_pessoas; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.campo_questionarios_pessoas ENABLE ROW LEVEL SECURITY;

--
-- Name: campo_respostas; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.campo_respostas ENABLE ROW LEVEL SECURITY;

--
-- Name: campo_transferencias_atribuicao; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.campo_transferencias_atribuicao ENABLE ROW LEVEL SECURITY;

--
-- Name: form_opcoes_resposta; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.form_opcoes_resposta ENABLE ROW LEVEL SECURITY;

--
-- Name: form_perguntas; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.form_perguntas ENABLE ROW LEVEL SECURITY;

--
-- Name: form_perguntas_grupos_opcoes; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.form_perguntas_grupos_opcoes ENABLE ROW LEVEL SECURITY;

--
-- Name: form_perguntas_itens_bateria; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.form_perguntas_itens_bateria ENABLE ROW LEVEL SECURITY;

--
-- Name: form_questionario_perguntas; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.form_questionario_perguntas ENABLE ROW LEVEL SECURITY;

--
-- Name: form_questionarios; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.form_questionarios ENABLE ROW LEVEL SECURITY;

--
-- Name: geo_demografia_ibge; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.geo_demografia_ibge ENABLE ROW LEVEL SECURITY;

--
-- Name: geo_eleitorado_tse; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.geo_eleitorado_tse ENABLE ROW LEVEL SECURITY;

--
-- Name: geo_regiao_zonas; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.geo_regiao_zonas ENABLE ROW LEVEL SECURITY;

--
-- Name: pesq_amostras; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.pesq_amostras ENABLE ROW LEVEL SECURITY;

--
-- Name: pesq_amostras_cotas; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.pesq_amostras_cotas ENABLE ROW LEVEL SECURITY;

--
-- Name: pesq_amostras_dimensao; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.pesq_amostras_dimensao ENABLE ROW LEVEL SECURITY;

--
-- Name: pesq_candidatos_produtos; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.pesq_candidatos_produtos ENABLE ROW LEVEL SECURITY;

--
-- Name: pesq_cenario_candidatos; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.pesq_cenario_candidatos ENABLE ROW LEVEL SECURITY;

--
-- Name: pesq_cenarios_pesquisa; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.pesq_cenarios_pesquisa ENABLE ROW LEVEL SECURITY;

--
-- Name: pesq_pesquisas; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.pesq_pesquisas ENABLE ROW LEVEL SECURITY;

--
-- Name: pesq_relatorios_tabulacao; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.pesq_relatorios_tabulacao ENABLE ROW LEVEL SECURITY;

--
-- Name: sys_organizacoes policy_atualizar_propria_organizacao; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_atualizar_propria_organizacao ON public.sys_organizacoes FOR UPDATE USING (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('usuarios.gerenciar'::character varying))) WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('usuarios.gerenciar'::character varying)));


--
-- Name: geo_demografia_ibge policy_escrita_privada; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_escrita_privada ON public.geo_demografia_ibge USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: geo_eleitorado_tse policy_escrita_privada; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_escrita_privada ON public.geo_eleitorado_tse USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: campo_atribuicao_pesquisadores policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.campo_atribuicao_pesquisadores USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: campo_historico_reatribuicao_questionarios policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.campo_historico_reatribuicao_questionarios USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: campo_pessoas policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.campo_pessoas USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: campo_profissionais policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.campo_profissionais USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: campo_questionarios_pessoas policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.campo_questionarios_pessoas USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: campo_respostas policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.campo_respostas USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: campo_transferencias_atribuicao policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.campo_transferencias_atribuicao USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: form_opcoes_resposta policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.form_opcoes_resposta USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: form_perguntas policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.form_perguntas USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: form_perguntas_grupos_opcoes policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.form_perguntas_grupos_opcoes USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: form_perguntas_itens_bateria policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.form_perguntas_itens_bateria USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: form_questionario_perguntas policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.form_questionario_perguntas USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: form_questionarios policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.form_questionarios USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: geo_regiao_zonas policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.geo_regiao_zonas USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: pesq_amostras policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.pesq_amostras USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: pesq_amostras_cotas policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.pesq_amostras_cotas USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: pesq_amostras_dimensao policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.pesq_amostras_dimensao USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: pesq_candidatos_produtos policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.pesq_candidatos_produtos USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: pesq_cenario_candidatos policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.pesq_cenario_candidatos USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: pesq_cenarios_pesquisa policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.pesq_cenarios_pesquisa USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: pesq_pesquisas policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.pesq_pesquisas USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: pesq_relatorios_tabulacao policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.pesq_relatorios_tabulacao USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: sys_historico_desbloqueio_pesquisas policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.sys_historico_desbloqueio_pesquisas USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: sys_usuarios policy_isolamento_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_isolamento_tenant ON public.sys_usuarios USING ((id_organizacao = public.fn_current_tenant())) WITH CHECK ((id_organizacao = public.fn_current_tenant()));


--
-- Name: geo_demografia_ibge policy_leitura_hibrida; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_leitura_hibrida ON public.geo_demografia_ibge FOR SELECT USING (((id_organizacao IS NULL) OR (id_organizacao = public.fn_current_tenant())));


--
-- Name: geo_eleitorado_tse policy_leitura_hibrida; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_leitura_hibrida ON public.geo_eleitorado_tse FOR SELECT USING (((id_organizacao IS NULL) OR (id_organizacao = public.fn_current_tenant())));


--
-- Name: sys_logs_autenticacao policy_leitura_logs_tenant; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_leitura_logs_tenant ON public.sys_logs_autenticacao FOR SELECT USING (((id_organizacao = public.fn_current_tenant()) AND (public.fn_tem_permissao('usuarios.gerenciar'::character varying) OR public.fn_tem_permissao('dados.analisar'::character varying))));


--
-- Name: pesq_pesquisas policy_pesquisas_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_pesquisas_select ON public.pesq_pesquisas FOR SELECT USING (((id_organizacao = public.fn_current_tenant()) AND (public.fn_tem_permissao('pesquisas.visualizar'::character varying) OR (((public.fn_current_role())::text = 'pesquisador'::text) AND (EXISTS ( SELECT 1
   FROM public.campo_atribuicao_pesquisadores ap
  WHERE ((ap.id_pesquisa = pesq_pesquisas.id_pesquisa) AND (ap.id_profissional = public.fn_current_actor_id()) AND ((ap.status_atribuicao)::text = 'ativa'::text))))))));


--
-- Name: pesq_pesquisas policy_pesquisas_write; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_pesquisas_write ON public.pesq_pesquisas USING (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying))) WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying)));


--
-- Name: campo_profissionais policy_profissionais_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_profissionais_select ON public.campo_profissionais FOR SELECT USING (((id_organizacao = public.fn_current_tenant()) AND (public.fn_tem_permissao('pesquisas.visualizar'::character varying) OR public.fn_tem_permissao('usuarios.gerenciar'::character varying) OR (id_profissional = public.fn_current_actor_id()))));


--
-- Name: campo_profissionais policy_profissionais_write; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_profissionais_write ON public.campo_profissionais USING (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('usuarios.gerenciar'::character varying))) WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('usuarios.gerenciar'::character varying)));


--
-- Name: sys_organizacoes policy_propria_organizacao; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_propria_organizacao ON public.sys_organizacoes FOR SELECT USING ((id_organizacao = public.fn_current_tenant()));


--
-- Name: campo_questionarios_pessoas policy_qp_insert; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_qp_insert ON public.campo_questionarios_pessoas FOR INSERT WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND (public.fn_tem_permissao('usuarios.gerenciar'::character varying) OR (public.fn_tem_permissao('coleta.executar'::character varying) AND (id_pesquisador = public.fn_current_actor_id())))));


--
-- Name: campo_questionarios_pessoas policy_qp_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_qp_select ON public.campo_questionarios_pessoas FOR SELECT USING (((id_organizacao = public.fn_current_tenant()) AND (public.fn_tem_permissao('dados.analisar'::character varying) OR (((public.fn_current_role())::text = 'pesquisador'::text) AND (id_pesquisador = public.fn_current_actor_id())))));


--
-- Name: campo_questionarios_pessoas policy_qp_update; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_qp_update ON public.campo_questionarios_pessoas FOR UPDATE USING (((id_organizacao = public.fn_current_tenant()) AND (public.fn_tem_permissao('coleta.aprovar'::character varying) OR public.fn_tem_permissao('dados.tabular'::character varying)))) WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND (public.fn_tem_permissao('coleta.aprovar'::character varying) OR public.fn_tem_permissao('dados.tabular'::character varying))));


--
-- Name: pesq_relatorios_tabulacao policy_relatorios_rbac; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_relatorios_rbac ON public.pesq_relatorios_tabulacao USING (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('relatorios.emitir'::character varying))) WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('relatorios.emitir'::character varying)));


--
-- Name: campo_respostas policy_respostas_insert; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_respostas_insert ON public.campo_respostas FOR INSERT WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND (public.fn_tem_permissao('coleta.executar'::character varying) OR public.fn_tem_permissao('usuarios.gerenciar'::character varying))));


--
-- Name: campo_respostas policy_respostas_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_respostas_select ON public.campo_respostas FOR SELECT USING (((id_organizacao = public.fn_current_tenant()) AND (public.fn_tem_permissao('dados.analisar'::character varying) OR (((public.fn_current_role())::text = 'pesquisador'::text) AND (EXISTS ( SELECT 1
   FROM public.campo_questionarios_pessoas qp
  WHERE ((qp.id_questionario_pessoa = campo_respostas.id_questionario_pessoa) AND (qp.id_pesquisador = public.fn_current_actor_id()))))))));


--
-- Name: campo_atribuicao_pesquisadores policy_tenant_admin_write; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_admin_write ON public.campo_atribuicao_pesquisadores USING (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying))) WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying)));


--
-- Name: campo_transferencias_atribuicao policy_tenant_admin_write; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_admin_write ON public.campo_transferencias_atribuicao USING (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying))) WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying)));


--
-- Name: form_opcoes_resposta policy_tenant_admin_write; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_admin_write ON public.form_opcoes_resposta USING (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying))) WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying)));


--
-- Name: form_perguntas policy_tenant_admin_write; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_admin_write ON public.form_perguntas USING (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying))) WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying)));


--
-- Name: form_perguntas_grupos_opcoes policy_tenant_admin_write; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_admin_write ON public.form_perguntas_grupos_opcoes USING (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying))) WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying)));


--
-- Name: form_perguntas_itens_bateria policy_tenant_admin_write; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_admin_write ON public.form_perguntas_itens_bateria USING (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying))) WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying)));


--
-- Name: form_questionario_perguntas policy_tenant_admin_write; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_admin_write ON public.form_questionario_perguntas USING (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying))) WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying)));


--
-- Name: form_questionarios policy_tenant_admin_write; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_admin_write ON public.form_questionarios USING (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying))) WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying)));


--
-- Name: geo_regiao_zonas policy_tenant_admin_write; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_admin_write ON public.geo_regiao_zonas USING (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying))) WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying)));


--
-- Name: pesq_amostras policy_tenant_admin_write; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_admin_write ON public.pesq_amostras USING (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying))) WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying)));


--
-- Name: pesq_amostras_cotas policy_tenant_admin_write; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_admin_write ON public.pesq_amostras_cotas USING (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying))) WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying)));


--
-- Name: pesq_amostras_dimensao policy_tenant_admin_write; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_admin_write ON public.pesq_amostras_dimensao USING (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying))) WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying)));


--
-- Name: pesq_candidatos_produtos policy_tenant_admin_write; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_admin_write ON public.pesq_candidatos_produtos USING (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying))) WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying)));


--
-- Name: pesq_cenario_candidatos policy_tenant_admin_write; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_admin_write ON public.pesq_cenario_candidatos USING (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying))) WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying)));


--
-- Name: pesq_cenarios_pesquisa policy_tenant_admin_write; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_admin_write ON public.pesq_cenarios_pesquisa USING (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying))) WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('pesquisas.gerenciar'::character varying)));


--
-- Name: campo_atribuicao_pesquisadores policy_tenant_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_select ON public.campo_atribuicao_pesquisadores FOR SELECT USING ((id_organizacao = public.fn_current_tenant()));


--
-- Name: campo_transferencias_atribuicao policy_tenant_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_select ON public.campo_transferencias_atribuicao FOR SELECT USING ((id_organizacao = public.fn_current_tenant()));


--
-- Name: form_opcoes_resposta policy_tenant_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_select ON public.form_opcoes_resposta FOR SELECT USING ((id_organizacao = public.fn_current_tenant()));


--
-- Name: form_perguntas policy_tenant_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_select ON public.form_perguntas FOR SELECT USING ((id_organizacao = public.fn_current_tenant()));


--
-- Name: form_perguntas_grupos_opcoes policy_tenant_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_select ON public.form_perguntas_grupos_opcoes FOR SELECT USING ((id_organizacao = public.fn_current_tenant()));


--
-- Name: form_perguntas_itens_bateria policy_tenant_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_select ON public.form_perguntas_itens_bateria FOR SELECT USING ((id_organizacao = public.fn_current_tenant()));


--
-- Name: form_questionario_perguntas policy_tenant_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_select ON public.form_questionario_perguntas FOR SELECT USING ((id_organizacao = public.fn_current_tenant()));


--
-- Name: form_questionarios policy_tenant_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_select ON public.form_questionarios FOR SELECT USING ((id_organizacao = public.fn_current_tenant()));


--
-- Name: geo_regiao_zonas policy_tenant_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_select ON public.geo_regiao_zonas FOR SELECT USING ((id_organizacao = public.fn_current_tenant()));


--
-- Name: pesq_amostras policy_tenant_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_select ON public.pesq_amostras FOR SELECT USING ((id_organizacao = public.fn_current_tenant()));


--
-- Name: pesq_amostras_cotas policy_tenant_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_select ON public.pesq_amostras_cotas FOR SELECT USING ((id_organizacao = public.fn_current_tenant()));


--
-- Name: pesq_amostras_dimensao policy_tenant_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_select ON public.pesq_amostras_dimensao FOR SELECT USING ((id_organizacao = public.fn_current_tenant()));


--
-- Name: pesq_candidatos_produtos policy_tenant_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_select ON public.pesq_candidatos_produtos FOR SELECT USING ((id_organizacao = public.fn_current_tenant()));


--
-- Name: pesq_cenario_candidatos policy_tenant_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_select ON public.pesq_cenario_candidatos FOR SELECT USING ((id_organizacao = public.fn_current_tenant()));


--
-- Name: pesq_cenarios_pesquisa policy_tenant_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_tenant_select ON public.pesq_cenarios_pesquisa FOR SELECT USING ((id_organizacao = public.fn_current_tenant()));


--
-- Name: sys_usuarios policy_usuarios_select; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_usuarios_select ON public.sys_usuarios FOR SELECT USING (((id_organizacao = public.fn_current_tenant()) AND (public.fn_tem_permissao('usuarios.gerenciar'::character varying) OR (id_usuario = public.fn_current_actor_id()))));


--
-- Name: sys_usuarios policy_usuarios_write; Type: POLICY; Schema: public; Owner: postgres
--

CREATE POLICY policy_usuarios_write ON public.sys_usuarios USING (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('usuarios.gerenciar'::character varying))) WITH CHECK (((id_organizacao = public.fn_current_tenant()) AND public.fn_tem_permissao('usuarios.gerenciar'::character varying)));


--
-- Name: sys_historico_desbloqueio_pesquisas; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.sys_historico_desbloqueio_pesquisas ENABLE ROW LEVEL SECURITY;

--
-- Name: sys_logs_autenticacao; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.sys_logs_autenticacao ENABLE ROW LEVEL SECURITY;

--
-- Name: sys_organizacoes; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.sys_organizacoes ENABLE ROW LEVEL SECURITY;

--
-- Name: sys_sessoes_refresh_tokens; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.sys_sessoes_refresh_tokens ENABLE ROW LEVEL SECURITY;

--
-- Name: sys_usuarios; Type: ROW SECURITY; Schema: public; Owner: postgres
--

ALTER TABLE public.sys_usuarios ENABLE ROW LEVEL SECURITY;

--
-- Name: SCHEMA public; Type: ACL; Schema: -; Owner: postgres
--

REVOKE USAGE ON SCHEMA public FROM PUBLIC;
GRANT ALL ON SCHEMA public TO PUBLIC;


--
-- Name: mv_cubo_analitico_pesquisas; Type: MATERIALIZED VIEW DATA; Schema: public; Owner: postgres
--

REFRESH MATERIALIZED VIEW public.mv_cubo_analitico_pesquisas;


--
-- PostgreSQL database dump complete
--

\unrestrict ENEhMuISwp3avDozjpQkj9t0nbXmbfxQ0ffrWXiP85pIthU4Zp1Sg6Lt7Vb1ee9

