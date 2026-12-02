"""Painel Administrativo Interativo (HTML + API Master) do módulo SaaS Billing no Backend."""

from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, status
from fastapi.responses import HTMLResponse
from pydantic import BaseModel, Field
from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession

from src.core.database import get_db_session
from src.modules.pesquisas.tenant_context import TenantContext, require_roles
from src.modules.saas_billing.router import _sync_host_organization
from src.modules.saas_billing.schema_bootstrap import ensure_saas_billing_schema

saas_billing_admin_router = APIRouter(tags=["Administração Geral SaaS (Master)"])
DbSessionDep = Annotated[AsyncSession, Depends(get_db_session)]
SuperAdminDep = Annotated[TenantContext, Depends(require_roles("master", "superadmin"))]


class AdminSubscriptionStatusIn(BaseModel):
    status: str = Field(..., pattern="^(ativa|suspensa|vencida|cancelada)$")


class AdminUserAccessIn(BaseModel):
    ativo: bool


@saas_billing_admin_router.get(
    "/api/v1/saas-billing/admin/dashboard",
    summary="Visão global de todos os planos, assinaturas e faturas (Master/SuperAdmin)",
)
async def admin_saas_dashboard(session: DbSessionDep, _admin: SuperAdminDep) -> dict:
    await ensure_saas_billing_schema(session)

    plans_res = await session.execute(
        text("""
            SELECT id_plan, code, name, description, price_brl, billing_cycle,
                   max_active_surveys, max_interviews_month, is_popular, is_active, sort_order
            FROM public.saas_plans
            ORDER BY sort_order ASC, id_plan ASC
        """)
    )
    plans = [
        {**dict(r), "price_brl": float(r["price_brl"])}
        for r in plans_res.mappings().all()
    ]

    has_org_table = bool(
        (await session.execute(text("SELECT to_regclass('public.sys_organizacoes') IS NOT NULL"))).scalar()
    )
    if has_org_table:
        subs_res = await session.execute(
            text("""
                SELECT s.id_subscription, s.tenant_id,
                       COALESCE(o.nome_fantasia, o.razao_social, 'Organização #' || s.tenant_id) AS tenant_name,
                       s.plan_code, s.status, s.billing_type, s.gateway,
                       s.current_period_start, s.current_period_end, s.updated_at
                FROM public.saas_subscriptions s
                LEFT JOIN public.sys_organizacoes o ON o.id_organizacao = s.tenant_id
                ORDER BY s.tenant_id ASC
            """)
        )
    else:
        subs_res = await session.execute(
            text("""
                SELECT id_subscription, tenant_id,
                       ('Organização #' || tenant_id) AS tenant_name,
                       plan_code, status, billing_type, gateway,
                       current_period_start, current_period_end, updated_at
                FROM public.saas_subscriptions
                ORDER BY tenant_id ASC
            """)
        )
    subscriptions = [
        {
            **dict(r),
            "current_period_start": r["current_period_start"].isoformat() if r["current_period_start"] else None,
            "current_period_end": r["current_period_end"].isoformat() if r["current_period_end"] else None,
            "updated_at": r["updated_at"].isoformat() if r["updated_at"] else None,
        }
        for r in subs_res.mappings().all()
    ]

    inv_res = await session.execute(
        text("""
            SELECT id_invoice, tenant_id, invoice_number, plan_code, amount_brl,
                   billing_type, payment_type_code, status, nfse_status,
                   due_date, paid_at, created_at
            FROM public.saas_invoices
            ORDER BY created_at DESC, id_invoice DESC
            LIMIT 100
        """)
    )
    invoices = [
        {
            **dict(r),
            "amount_brl": float(r["amount_brl"]),
            "due_date": r["due_date"].isoformat() if r["due_date"] else None,
            "paid_at": r["paid_at"].isoformat() if r["paid_at"] else None,
            "created_at": r["created_at"].isoformat() if r["created_at"] else None,
        }
        for r in inv_res.mappings().all()
    ]

    has_users_table = bool(
        (await session.execute(text("SELECT to_regclass('public.sys_usuarios') IS NOT NULL"))).scalar()
    )
    users: list[dict] = []
    if has_users_table:
        users_res = await session.execute(
            text("""
                SELECT u.id_usuario, u.id_organizacao,
                       COALESCE(o.nome_fantasia, o.razao_social, 'Org #' || u.id_organizacao) AS org_name,
                       u.nome, u.email, COALESCE(u.cargo, 'operador') AS cargo,
                       COALESCE(u.ativo, TRUE) AS ativo
                FROM public.sys_usuarios u
                LEFT JOIN public.sys_organizacoes o ON o.id_organizacao = u.id_organizacao
                ORDER BY u.id_organizacao ASC, u.id_usuario ASC
                LIMIT 200
            """)
        )
        users = [dict(r) for r in users_res.mappings().all()]

    return {
        "plans": plans,
        "subscriptions": subscriptions,
        "invoices": invoices,
        "users": users,
    }


@saas_billing_admin_router.patch(
    "/api/v1/saas-billing/admin/users/{id_usuario}/access",
    summary="Bloqueia ou desbloqueia o acesso de um usuário (Master/SuperAdmin)",
)
async def admin_toggle_user_access(
    id_usuario: int,
    payload: AdminUserAccessIn,
    session: DbSessionDep,
    admin: SuperAdminDep,
) -> dict:
    if not payload.ativo and admin.user_id is not None and int(admin.user_id) == int(id_usuario):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Não é permitido bloquear o próprio usuário Master autenticado.",
        )
    res = await session.execute(
        text("""
            UPDATE public.sys_usuarios
            SET ativo = :ativo
            WHERE id_usuario = :uid
            RETURNING id_usuario, nome, email, ativo
        """),
        {"ativo": payload.ativo, "uid": id_usuario},
    )
    row = res.mappings().first()
    if not row:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Usuário não encontrado.")

    if not payload.ativo:
        has_sess = bool(
            (await session.execute(text("SELECT to_regclass('public.sys_sessoes_refresh_tokens') IS NOT NULL"))).scalar()
        )
        if has_sess:
            await session.execute(
                text("UPDATE public.sys_sessoes_refresh_tokens SET revogado = TRUE WHERE id_usuario = :uid"),
                {"uid": id_usuario},
            )

    await session.commit()
    return {
        "status": "ok",
        "id_usuario": row["id_usuario"],
        "ativo": bool(row["ativo"]),
    }


@saas_billing_admin_router.patch(
    "/api/v1/saas-billing/admin/subscriptions/{tenant_id}/status",
    summary="Altera o status da assinatura de qualquer organização (Master/SuperAdmin)",
)
async def admin_update_subscription_status(
    tenant_id: int,
    payload: AdminSubscriptionStatusIn,
    session: DbSessionDep,
    _admin: SuperAdminDep,
) -> dict:
    await ensure_saas_billing_schema(session)
    res = await session.execute(
        text("""
            UPDATE public.saas_subscriptions
            SET status = :st,
                current_period_end = CASE WHEN :st = 'ativa' AND current_period_end < NOW()
                                          THEN NOW() + INTERVAL '30 days'
                                          ELSE current_period_end END,
                updated_at = NOW()
            WHERE tenant_id = :tid
            RETURNING id_subscription, tenant_id, plan_code, status, current_period_end
        """),
        {"st": payload.status, "tid": tenant_id},
    )
    row = res.mappings().first()
    if not row:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Assinatura não encontrada.")
    await _sync_host_organization(session, tenant_id=tenant_id, status_assinatura=payload.status)
    await session.commit()
    return {"status": "ok", "tenant_id": tenant_id, "subscription_status": row["status"]}


@saas_billing_admin_router.post(
    "/api/v1/saas-billing/admin/invoices/{id_invoice}/confirm",
    summary="Confirma pagamento de fatura de qualquer organização (Master/SuperAdmin)",
)
async def admin_confirm_any_invoice(
    id_invoice: int,
    session: DbSessionDep,
    _admin: SuperAdminDep,
) -> dict:
    await ensure_saas_billing_schema(session)
    res = await session.execute(
        text("""
            UPDATE public.saas_invoices
            SET status = 'paga', paid_at = NOW()
            WHERE id_invoice = :id_inv
            RETURNING id_invoice, tenant_id, invoice_number, plan_code, status
        """),
        {"id_inv": id_invoice},
    )
    row = res.mappings().first()
    if not row:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Fatura não encontrada.")

    tid = int(row["tenant_id"])
    plan_res = await session.execute(
        text("SELECT max_active_surveys, max_interviews_month FROM public.saas_plans WHERE code = :c"),
        {"c": row["plan_code"]},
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
        {"plan_code": row["plan_code"], "tid": tid},
    )
    await _sync_host_organization(
        session,
        tenant_id=tid,
        plan_code=row["plan_code"],
        status_assinatura="ativa",
        max_surveys=int(plan["max_active_surveys"]) if plan else None,
        max_interviews=int(plan["max_interviews_month"]) if plan else None,
    )
    await session.commit()
    return {"status": "ok", "id_invoice": id_invoice, "tenant_id": tid, "invoice_status": "paga"}


ADMIN_HTML = """<!DOCTYPE html>
<html lang="pt-BR">
<head>
<meta charset="UTF-8" />
<meta name="viewport" content="width=device-width, initial-scale=1.0" />
<title>Painel Master — SaaS Billing (Backend)</title>
<style>
  :root { color-scheme: dark; }
  * { box-sizing: border-box; font-family: Inter, system-ui, -apple-system, sans-serif; }
  body { margin: 0; background: #131314; color: #f1f3f4; padding: 24px; }
  .wrap { max-width: 1180px; margin: 0 auto; display: flex; flex-direction: column; gap: 20px; }
  .card { background: #1b1c1d; border: 1px solid #353535; border-radius: 14px; padding: 20px; }
  h1 { margin: 0 0 4px; font-size: 22px; }
  h2 { margin: 0 0 12px; font-size: 16px; color: #8ab4f8; }
  .muted { color: #9aa0a6; font-size: 13px; }
  .row { display: flex; gap: 10px; flex-wrap: wrap; align-items: center; justify-content: space-between; }
  input, select { background: #202124; color: #f1f3f4; border: 1px solid #424750; border-radius: 8px; padding: 8px 10px; font-size: 13px; }
  button { border: none; border-radius: 8px; padding: 8px 14px; font-size: 12.5px; font-weight: 700; cursor: pointer; }
  .btn-primary { background: #8ab4f8; color: #003061; }
  .btn-warn { background: #fde293; color: #332200; }
  .btn-ok { background: #81c995; color: #062e14; }
  .btn-danger { background: rgba(242,139,130,0.16); color: #f28b82; border: 1px solid rgba(242,139,130,0.4); }
  .btn-ghost { background: #2a2a2a; color: #f1f3f4; border: 1px solid #424750; }
  table { width: 100%; border-collapse: collapse; font-size: 13px; }
  th, td { text-align: left; padding: 10px 8px; border-bottom: 1px solid #2d2e30; }
  th { color: #9aa0a6; font-size: 11.5px; text-transform: uppercase; }
  .badge { display: inline-block; padding: 3px 9px; border-radius: 999px; font-size: 11px; font-weight: 700; text-transform: uppercase; }
  .b-ativa, .b-paga { background: rgba(129,201,149,0.16); color: #81c995; }
  .b-pendente { background: rgba(253,226,147,0.16); color: #fde293; }
  .b-suspensa, .b-vencida, .b-cancelada { background: rgba(242,139,130,0.16); color: #f28b82; }
  .toast { padding: 10px 14px; border-radius: 10px; font-size: 13px; font-weight: 600; display: none; }
  .toast.ok { display: block; background: #183724; color: #a8dab5; border: 1px solid rgba(129,201,149,0.4); }
  .toast.err { display: block; background: rgba(242,139,130,0.14); color: #f28b82; border: 1px solid #f28b82; }
  .hidden { display: none !important; }
</style>
</head>
<body>
<div class="wrap">
  <div class="card row">
    <div>
      <h1>Painel Administrativo Geral — SaaS Billing</h1>
      <div class="muted">Console Master servido diretamente pelo Backend FastAPI (PostgreSQL)</div>
    </div>
    <div class="row">
      <button id="btn-refresh" class="btn-ghost hidden" onclick="loadDashboard()">Atualizar Dados</button>
      <button id="btn-logout" class="btn-danger hidden" onclick="logout()">Sair</button>
    </div>
  </div>

  <div id="toast" class="toast"></div>

  <div id="login-card" class="card" style="max-width:440px;">
    <h2>Autenticação Master / SuperAdmin</h2>
    <p class="muted" style="margin-top:0">Entre com suas credenciais de administrador geral para gerenciar planos, assinaturas e faturas.</p>
    <form onsubmit="doLogin(event)" style="display:grid;gap:12px;">
      <input id="email" type="email" placeholder="E-mail Master" value="iwcosta@gmail.com" required />
      <input id="senha" type="password" placeholder="Senha" required />
      <button type="submit" class="btn-primary">Entrar no Painel Master</button>
    </form>
  </div>

  <div id="admin-content" class="hidden" style="display:flex;flex-direction:column;gap:20px;">
    <div class="card">
      <h2>1. Reajuste de Preços e Limites dos Planos (public.saas_plans)</h2>
      <div style="overflow-x:auto;">
        <table>
          <thead><tr><th>Plano</th><th>Código</th><th>Preço Mensal (R$)</th><th>Máx. Pesquisas</th><th>Máx. Entrevistas/mês</th><th>Ação</th></tr></thead>
          <tbody id="plans-tbody"></tbody>
        </table>
      </div>
    </div>

    <div class="card">
      <h2>2. Assinaturas de Todas as Organizações (public.saas_subscriptions)</h2>
      <div style="overflow-x:auto;">
        <table>
          <thead><tr><th>Tenant</th><th>Plano</th><th>Status</th><th>Pagamento</th><th>Vigência Até</th><th>Alterar Status</th></tr></thead>
          <tbody id="subs-tbody"></tbody>
        </table>
      </div>
    </div>

    <div class="card">
      <h2>3. Faturas Globais (public.saas_invoices)</h2>
      <div style="overflow-x:auto;">
        <table>
          <thead><tr><th>Fatura</th><th>Tenant</th><th>Plano</th><th>Valor</th><th>Meio</th><th>Vencimento</th><th>Status</th><th>Ação</th></tr></thead>
          <tbody id="invoices-tbody"></tbody>
        </table>
      </div>
    </div>

    <div class="card">
      <h2>4. Controle de Acesso de Usuários (public.sys_usuarios)</h2>
      <div style="overflow-x:auto;">
        <table>
          <thead><tr><th>ID</th><th>Organização</th><th>Nome</th><th>E-mail</th><th>Cargo</th><th>Status</th><th>Ação</th></tr></thead>
          <tbody id="users-tbody"></tbody>
        </table>
      </div>
    </div>
  </div>
</div>

<script>
let TOKEN = localStorage.getItem("pm_master_admin_token") || "";
function showToast(msg, isErr=false) {
  const el = document.getElementById("toast");
  el.textContent = msg;
  el.className = "toast " + (isErr ? "err" : "ok");
  setTimeout(() => { el.className = "toast"; }, 3500);
}
function fmtBrl(v) { return Number(v || 0).toLocaleString("pt-BR", { style: "currency", currency: "BRL" }); }
function fmtDate(iso) { if (!iso) return "—"; const d = new Date(iso); return isNaN(d) ? iso : d.toLocaleDateString("pt-BR"); }

async function api(path, opts={}) {
  const res = await fetch(path, {
    ...opts,
    headers: { "Content-Type": "application/json", ...(TOKEN ? { "Authorization": "Bearer " + TOKEN } : {}), ...(opts.headers || {}) }
  });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(data.detail || ("HTTP " + res.status));
  return data;
}

async function doLogin(e) {
  e.preventDefault();
  try {
    const email = document.getElementById("email").value.trim();
    const senha = document.getElementById("senha").value;
    const data = await api("/api/v1/auth/login", { method: "POST", body: JSON.stringify({ email, senha }) });
    TOKEN = data.access_token;
    localStorage.setItem("pm_master_admin_token", TOKEN);
    await loadDashboard();
    showToast("Autenticado com sucesso!");
  } catch (err) { showToast(err.message, true); }
}

function logout() {
  TOKEN = "";
  localStorage.removeItem("pm_master_admin_token");
  document.getElementById("login-card").classList.remove("hidden");
  document.getElementById("admin-content").classList.add("hidden");
  document.getElementById("btn-refresh").classList.add("hidden");
  document.getElementById("btn-logout").classList.add("hidden");
}

async function loadDashboard() {
  try {
    const data = await api("/api/v1/saas-billing/admin/dashboard");
    document.getElementById("login-card").classList.add("hidden");
    document.getElementById("admin-content").classList.remove("hidden");
    document.getElementById("btn-refresh").classList.remove("hidden");
    document.getElementById("btn-logout").classList.remove("hidden");

    document.getElementById("plans-tbody").innerHTML = data.plans.map(p => `
      <tr>
        <td><strong>${p.name}</strong></td>
        <td><code>${p.code}</code></td>
        <td><input id="price-${p.code}" type="number" step="0.01" min="1" value="${p.price_brl}" style="width:120px" /></td>
        <td><input id="surv-${p.code}" type="number" min="1" value="${p.max_active_surveys}" style="width:90px" /></td>
        <td><input id="intv-${p.code}" type="number" min="100" value="${p.max_interviews_month}" style="width:110px" /></td>
        <td><button class="btn-warn" onclick="savePlan('${p.code}')">Salvar Reajuste</button></td>
      </tr>`).join("");

    document.getElementById("subs-tbody").innerHTML = data.subscriptions.map(s => `
      <tr>
        <td><strong>#${s.tenant_id}</strong> ${s.tenant_name}</td>
        <td><code>${s.plan_code}</code></td>
        <td><span class="badge b-${s.status}">${s.status}</span></td>
        <td>${s.billing_type}</td>
        <td>${fmtDate(s.current_period_end)}</td>
        <td style="display:flex;gap:6px;flex-wrap:wrap;">
          <button class="btn-ok" onclick="setSubStatus(${s.tenant_id}, 'ativa')">Ativar</button>
          <button class="btn-warn" onclick="setSubStatus(${s.tenant_id}, 'vencida')">Vencer</button>
          <button class="btn-danger" onclick="setSubStatus(${s.tenant_id}, 'suspensa')">Suspender</button>
          <button class="btn-ghost" onclick="setSubStatus(${s.tenant_id}, 'cancelada')">Cancelar</button>
        </td>
      </tr>`).join("");

    document.getElementById("invoices-tbody").innerHTML = data.invoices.map(i => `
      <tr>
        <td><code>${i.invoice_number}</code></td>
        <td>#${i.tenant_id}</td>
        <td>${i.plan_code}</td>
        <td>${fmtBrl(i.amount_brl)}</td>
        <td>${i.billing_type}</td>
        <td>${fmtDate(i.due_date)}</td>
        <td><span class="badge b-${i.status}">${i.status}</span></td>
        <td>${i.status === "pendente" ? `<button class="btn-ok" onclick="confirmInv(${i.id_invoice})">Confirmar Pagamento</button>` : "—"}</td>
      </tr>`).join("");

    document.getElementById("users-tbody").innerHTML = (data.users || []).map(u => `
      <tr>
        <td>#${u.id_usuario}</td>
        <td>#${u.id_organizacao} ${u.org_name}</td>
        <td><strong>${u.nome}</strong></td>
        <td><code>${u.email}</code></td>
        <td>${u.cargo}</td>
        <td><span class="badge ${u.ativo ? "b-ativa" : "b-suspensa"}">${u.ativo ? "ATIVO" : "BLOQUEADO"}</span></td>
        <td>${u.ativo
          ? `<button class="btn-danger" onclick="toggleUser(${u.id_usuario}, false)">Bloquear Acesso</button>`
          : `<button class="btn-ok" onclick="toggleUser(${u.id_usuario}, true)">Desbloquear</button>`}</td>
      </tr>`).join("");
  } catch (err) {
    showToast(err.message, true);
    if (String(err.message).includes("401") || String(err.message).includes("403")) logout();
  }
}

async function savePlan(code) {
  try {
    const price_brl = Number(document.getElementById("price-" + code).value);
    const max_active_surveys = parseInt(document.getElementById("surv-" + code).value, 10);
    const max_interviews_month = parseInt(document.getElementById("intv-" + code).value, 10);
    await api("/api/v1/saas-billing/plans/" + encodeURIComponent(code) + "/price", {
      method: "PUT",
      body: JSON.stringify({ price_brl, max_active_surveys, max_interviews_month })
    });
    showToast("Plano " + code + " reajustado com sucesso!");
    await loadDashboard();
  } catch (err) { showToast(err.message, true); }
}

async function setSubStatus(tid, st) {
  try {
    await api("/api/v1/saas-billing/admin/subscriptions/" + tid + "/status", {
      method: "PATCH",
      body: JSON.stringify({ status: st })
    });
    showToast("Assinatura do tenant #" + tid + " alterada para " + st + ".");
    await loadDashboard();
  } catch (err) { showToast(err.message, true); }
}

async function confirmInv(id) {
  try {
    await api("/api/v1/saas-billing/admin/invoices/" + id + "/confirm", { method: "POST" });
    showToast("Fatura #" + id + " confirmada e assinatura ativada!");
    await loadDashboard();
  } catch (err) { showToast(err.message, true); }
}

async function toggleUser(uid, ativo) {
  try {
    await api("/api/v1/saas-billing/admin/users/" + uid + "/access", {
      method: "PATCH",
      body: JSON.stringify({ ativo })
    });
    showToast(ativo ? ("Usuário #" + uid + " desbloqueado com sucesso.") : ("Acesso do usuário #" + uid + " bloqueado e sessões revogadas."));
    await loadDashboard();
  } catch (err) { showToast(err.message, true); }
}

if (TOKEN) loadDashboard();
</script>
</body>
</html>
"""


@saas_billing_admin_router.get(
    "/admin",
    response_class=HTMLResponse,
    summary="Atalho para a tela interativa de Administração Geral servida pelo Backend",
)
@saas_billing_admin_router.get(
    "/admin/saas-billing",
    response_class=HTMLResponse,
    summary="Tela interativa de Administração Geral SaaS Billing servida pelo Backend",
)
async def render_admin_saas_billing_page() -> HTMLResponse:
    return HTMLResponse(content=ADMIN_HTML)
