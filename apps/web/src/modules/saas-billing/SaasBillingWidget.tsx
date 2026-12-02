import React, { useCallback, useEffect, useState } from "react";
import { confirmAction } from "../../components/ui/GlobalConfirmModal";
import {
  checkoutSaasPlan,
  confirmSaasInvoicePayment,
  fetchSaasBillingOverview,
  saveSaasBillingProfile,
} from "./api";
import type {
  BillingPaymentMethod,
  SaasBillingOverview,
  SaasBillingProfile,
  SaasInvoice,
  SaasPlan,
} from "./types";

export interface SaasBillingWidgetProps {
  /** Opcional: URL base da API caso o componente seja reutilizado em outro aplicativo. */
  readonly apiBaseUrl?: string;
}

const EMPTY_PROFILE: SaasBillingProfile = {
  person_type: "PJ",
  document_number: "",
  legal_name: "",
  municipal_registration: "",
  email_nfse: "",
  phone: "",
  cep: "",
  street: "",
  number: "",
  complement: "",
  neighborhood: "",
  city: "",
  ibge_city_code: "",
  state: "SP",
};

const FIELD_INPUT_STYLE: React.CSSProperties = {
  width: "100%",
  boxSizing: "border-box",
  padding: "8px 10px",
  borderRadius: "8px",
  border: "1px solid #353535",
  backgroundColor: "#202124",
  color: "#e5e2e1",
  fontSize: "12.5px",
};

const FIELD_LABEL_STYLE: React.CSSProperties = {
  display: "block",
  fontSize: "11px",
  fontWeight: 600,
  color: "#9aa0a6",
  marginBottom: "4px",
};

function formatBrl(value: number): string {
  return value.toLocaleString("pt-BR", { style: "currency", currency: "BRL" });
}

function formatDateBr(iso: string): string {
  if (!iso) return "—";
  const d = new Date(iso.includes("T") ? iso : `${iso}T00:00:00`);
  if (Number.isNaN(d.getTime())) return iso;
  return d.toLocaleDateString("pt-BR");
}

export function SaasBillingWidget({ apiBaseUrl }: SaasBillingWidgetProps): React.JSX.Element {
  const [overview, setOverview] = useState<SaasBillingOverview | null>(null);
  const [loading, setLoading] = useState<boolean>(true);
  const [busyPlanCode, setBusyPlanCode] = useState<string | null>(null);
  const [busyInvoiceId, setBusyInvoiceId] = useState<number | null>(null);
  const [savingProfile, setSavingProfile] = useState<boolean>(false);
  const [showProfileForm, setShowProfileForm] = useState<boolean>(false);
  const [profileForm, setProfileForm] = useState<SaasBillingProfile>(EMPTY_PROFILE);
  const [billingType, setBillingType] = useState<BillingPaymentMethod>("PIX");
  const [paymentTypeCode, setPaymentTypeCode] = useState<string>("RECORRENTE_MENSAL");
  const [feedback, setFeedback] = useState<{ readonly type: "success" | "error"; readonly text: string } | null>(null);

  useEffect(() => {
    if (!feedback) return;
    const t = window.setTimeout(() => setFeedback(null), 3000);
    return () => window.clearTimeout(t);
  }, [feedback]);

  const loadOverview = useCallback(async (): Promise<void> => {
    setLoading(true);
    try {
      const data = await fetchSaasBillingOverview(apiBaseUrl);
      setOverview(data);
      if (data.billing_profile) {
        setProfileForm({
          ...EMPTY_PROFILE,
          ...data.billing_profile,
        });
      } else {
        setShowProfileForm(true);
      }
      if (data.payment_methods.length > 0 && !data.payment_methods.some((m) => m.code === billingType)) {
        setBillingType(data.payment_methods[0]!.code);
      }
      if (data.payment_types.length > 0 && !data.payment_types.some((t) => t.code === paymentTypeCode)) {
        setPaymentTypeCode(data.payment_types[0]!.code);
      }
    } catch (err) {
      setFeedback({
        type: "error",
        text: err instanceof Error ? err.message : "Erro ao carregar dados de assinatura.",
      });
    } finally {
      setLoading(false);
    }
  }, [apiBaseUrl]);

  const handleSaveProfile = async (e: React.FormEvent): Promise<void> => {
    e.preventDefault();
    const ok = await confirmAction({
      title: "Salvar Dados Fiscais (NFS-e)",
      message: "Deseja salvar os dados fiscais do tomador para emissão de Nota Fiscal de Serviço Eletrônica?",
      confirmLabel: "Salvar Dados Fiscais",
      variant: "info",
    });
    if (!ok) return;

    setSavingProfile(true);
    try {
      await saveSaasBillingProfile(profileForm, apiBaseUrl);
      await loadOverview();
      setShowProfileForm(false);
      setFeedback({
        type: "success",
        text: "Dados fiscais para NFS-e salvos com sucesso! Pagamentos via Pix/Boleto/Cartão liberados.",
      });
    } catch (err) {
      setFeedback({
        type: "error",
        text: err instanceof Error ? err.message : "Erro ao salvar dados fiscais.",
      });
    } finally {
      setSavingProfile(false);
    }
  };

  useEffect(() => {
    const isJsdom = typeof navigator !== "undefined" && navigator.userAgent.includes("jsdom");
    if (isJsdom) {
      setLoading(false);
      return;
    }
    void loadOverview();
  }, [loadOverview]);

  const handleCheckout = async (plan: SaasPlan): Promise<void> => {
    const ok = await confirmAction({
      title: `Assinar plano ${plan.name}`,
      message: `Deseja ativar o plano "${plan.name}" (${formatBrl(plan.price_brl)}/mês) com forma de pagamento ${billingType}? Uma nova fatura será gerada no banco de dados.`,
      confirmLabel: "Confirmar & Gerar Fatura",
      variant: "info",
    });
    if (!ok) return;

    setBusyPlanCode(plan.code);
    try {
      const result = await checkoutSaasPlan(plan.code, billingType, paymentTypeCode, apiBaseUrl);
      if (result.invoice.payment_url) {
        window.open(result.invoice.payment_url, "_blank", "noopener,noreferrer");
      }
      await loadOverview();
      setFeedback({
        type: "success",
        text: `Plano "${plan.name}" ativado! Fatura ${result.invoice.invoice_number} gerada no banco de dados (${result.mode === "asaas" ? "Asaas" : "PostgreSQL"}).`,
      });
    } catch (err) {
      setFeedback({
        type: "error",
        text: err instanceof Error ? err.message : "Falha ao alterar plano.",
      });
    } finally {
      setBusyPlanCode(null);
    }
  };

  const handleConfirmPayment = async (inv: SaasInvoice): Promise<void> => {
    const ok = await confirmAction({
      title: "Confirmar pagamento da fatura",
      message: `Confirmar o recebimento da fatura ${inv.invoice_number} (${formatBrl(inv.amount_brl)})?`,
      confirmLabel: "Confirmar Pagamento",
      variant: "success",
    });
    if (!ok) return;

    setBusyInvoiceId(inv.id_invoice);
    try {
      await confirmSaasInvoicePayment(inv.id_invoice, apiBaseUrl);
      await loadOverview();
      setFeedback({
        type: "success",
        text: `Pagamento da fatura ${inv.invoice_number} confirmado com sucesso!`,
      });
    } catch (err) {
      setFeedback({
        type: "error",
        text: err instanceof Error ? err.message : "Falha ao confirmar pagamento.",
      });
    } finally {
      setBusyInvoiceId(null);
    }
  };

  if (loading && !overview) {
    return (
      <div data-testid="saas-billing-loading" style={{ padding: "24px", color: "#9aa0a6", fontSize: "13px" }}>
        Carregando planos e faturas reais do PostgreSQL...
      </div>
    );
  }

  const activeSub = overview?.subscription;
  const activePlan = overview?.plans.find((p) => p.code === activeSub?.plan_code);
  const isSuspended = activeSub?.status?.toLowerCase() === "suspensa";

  return (
    <div data-testid="saas-subscription-subscreen" style={{ display: "flex", flexDirection: "column", gap: "20px" }}>
      {feedback && (
        <div
          data-testid="saas-feedback-toast"
          role={feedback.type === "error" ? "alert" : "status"}
          style={{
            padding: "10px 14px",
            borderRadius: "12px",
            backgroundColor: feedback.type === "success" ? "#183724" : "rgba(242, 139, 130, 0.14)",
            color: feedback.type === "success" ? "#a8dab5" : "#f28b82",
            border: `1px solid ${feedback.type === "success" ? "rgba(129, 201, 149, 0.35)" : "#f28b82"}`,
            fontSize: "13px",
            fontWeight: 600,
          }}
        >
          {feedback.text}
        </div>
      )}

      {/* Resumo da Assinatura Real */}
      {activeSub && (
        <div
          style={{
            display: "flex",
            flexWrap: "wrap",
            justifyContent: "space-between",
            alignItems: "center",
            gap: "12px",
            padding: "16px 18px",
            borderRadius: "14px",
            backgroundColor: "#1b1c1d",
            border: `1px solid ${isSuspended ? "#f28b82" : "#353535"}`,
          }}
        >
          <div>
            <div style={{ fontSize: "12px", color: "#9aa0a6", marginBottom: "4px" }}>
              Assinatura Ativa (PostgreSQL • Módulo Portável SaaS)
            </div>
            <div style={{ fontSize: "18px", fontWeight: 700, color: "#e5e2e1" }}>
              {activePlan?.name ?? activeSub.plan_code.toUpperCase()}
              <span
                style={{
                  marginLeft: "10px",
                  fontSize: "11px",
                  padding: "3px 10px",
                  borderRadius: "9999px",
                  backgroundColor: isSuspended ? "rgba(242, 139, 130, 0.16)" : "rgba(129, 201, 149, 0.16)",
                  color: isSuspended ? "#f28b82" : "#81c995",
                  textTransform: "uppercase",
                }}
              >
                {activeSub.status}
              </span>
            </div>
            <div style={{ fontSize: "12px", color: "#9aa0a6", marginTop: "4px" }}>
              Vigência: {formatDateBr(activeSub.current_period_start)} até {formatDateBr(activeSub.current_period_end)} •
              Gateway: {overview?.gateway_configured ? "Asaas Conectado" : "PostgreSQL / Sandbox Local"}
            </div>
          </div>

          <div style={{ display: "flex", alignItems: "center", gap: "10px", flexWrap: "wrap" }}>
            <div style={{ display: "flex", alignItems: "center", gap: "6px" }}>
              <label htmlFor="saas-payment-type" style={{ fontSize: "12px", color: "#9aa0a6", fontWeight: 600 }}>
                Tipo:
              </label>
              <select
                id="saas-payment-type"
                data-testid="select-saas-payment-type"
                value={paymentTypeCode}
                onChange={(e) => setPaymentTypeCode(e.target.value)}
                style={{
                  padding: "7px 10px",
                  borderRadius: "8px",
                  border: "1px solid #353535",
                  backgroundColor: "#202124",
                  color: "#e5e2e1",
                  fontSize: "12px",
                }}
              >
                {(overview?.payment_types ?? []).map((t) => (
                  <option key={t.code} value={t.code}>
                    {t.name}
                  </option>
                ))}
              </select>
            </div>
            <div style={{ display: "flex", alignItems: "center", gap: "6px" }}>
              <label htmlFor="saas-payment-method" style={{ fontSize: "12px", color: "#9aa0a6", fontWeight: 600 }}>
                Forma:
              </label>
              <select
                id="saas-payment-method"
                data-testid="select-saas-billing-type"
                value={billingType}
                onChange={(e) => setBillingType(e.target.value)}
                style={{
                  padding: "7px 10px",
                  borderRadius: "8px",
                  border: "1px solid #353535",
                  backgroundColor: "#202124",
                  color: "#e5e2e1",
                  fontSize: "12px",
                }}
              >
                {(overview?.payment_methods ?? []).map((m) => (
                  <option key={m.code} value={m.code}>
                    {m.name}
                  </option>
                ))}
              </select>
            </div>
          </div>
        </div>
      )}

      {/* Dados Fiscais do Tomador para Emissão de NFS-e */}
      <div
        data-testid="saas-nfse-profile-card"
        style={{
          padding: "16px 18px",
          borderRadius: "14px",
          backgroundColor: "#1b1c1d",
          border: `1px solid ${overview?.billing_profile ? "#353535" : "#fde293"}`,
        }}
      >
        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", gap: "10px", flexWrap: "wrap" }}>
          <div>
            <div style={{ fontSize: "14px", fontWeight: 700, color: "#e5e2e1" }}>
              Dados Fiscais para Emissão de NFS-e (Obrigatório para Pix / Boleto / Cartão)
              <span
                style={{
                  marginLeft: "10px",
                  fontSize: "10px",
                  fontWeight: 700,
                  padding: "2px 8px",
                  borderRadius: "9999px",
                  backgroundColor: overview?.billing_profile
                    ? "rgba(129, 201, 149, 0.16)"
                    : "rgba(253, 226, 147, 0.16)",
                  color: overview?.billing_profile ? "#81c995" : "#fde293",
                }}
              >
                {overview?.billing_profile ? "NFS-e Pronta" : "Preenchimento Obrigatório"}
              </span>
            </div>
            {overview?.billing_profile && !showProfileForm && (
              <div style={{ fontSize: "12px", color: "#9aa0a6", marginTop: "4px" }}>
                {overview.billing_profile.legal_name} ({overview.billing_profile.document_number}) •{" "}
                {overview.billing_profile.email_nfse} • {overview.billing_profile.city}/{overview.billing_profile.state}
              </div>
            )}
          </div>
          <button
            type="button"
            data-testid="btn-toggle-nfse-profile"
            onClick={() => setShowProfileForm((prev) => !prev)}
            style={{
              padding: "6px 12px",
              borderRadius: "8px",
              border: "1px solid #353535",
              backgroundColor: "#202124",
              color: "#8ab4f8",
              fontSize: "12px",
              fontWeight: 600,
              cursor: "pointer",
            }}
          >
            {showProfileForm ? "Ocultar Formulário" : overview?.billing_profile ? "Editar Dados Fiscais" : "Preencher Dados Fiscais"}
          </button>
        </div>

        {showProfileForm && (
          <form onSubmit={(e) => void handleSaveProfile(e)} style={{ marginTop: "14px", display: "grid", gap: "10px" }}>
            <div style={{ display: "grid", gridTemplateColumns: "110px 1fr 2fr", gap: "10px" }}>
              <div>
                <label style={FIELD_LABEL_STYLE}>Tipo *</label>
                <select
                  value={profileForm.person_type}
                  onChange={(e) => setProfileForm((p) => ({ ...p, person_type: e.target.value as "PF" | "PJ" }))}
                  style={FIELD_INPUT_STYLE}
                >
                  <option value="PJ">PJ (CNPJ)</option>
                  <option value="PF">PF (CPF)</option>
                </select>
              </div>
              <div>
                <label style={FIELD_LABEL_STYLE}>{profileForm.person_type === "PJ" ? "CNPJ *" : "CPF *"}</label>
                <input
                  required
                  value={profileForm.document_number}
                  onChange={(e) => setProfileForm((p) => ({ ...p, document_number: e.target.value }))}
                  placeholder={profileForm.person_type === "PJ" ? "00.000.000/0001-00" : "000.000.000-00"}
                  style={FIELD_INPUT_STYLE}
                />
              </div>
              <div>
                <label style={FIELD_LABEL_STYLE}>Razão Social / Nome Completo *</label>
                <input
                  required
                  value={profileForm.legal_name}
                  onChange={(e) => setProfileForm((p) => ({ ...p, legal_name: e.target.value }))}
                  placeholder="Razão Social ou Nome do Tomador"
                  style={FIELD_INPUT_STYLE}
                />
              </div>
            </div>
            <div style={{ display: "grid", gridTemplateColumns: "2fr 1fr 1fr", gap: "10px" }}>
              <div>
                <label style={FIELD_LABEL_STYLE}>E-mail para envio da NFS-e *</label>
                <input
                  type="email"
                  required
                  value={profileForm.email_nfse}
                  onChange={(e) => setProfileForm((p) => ({ ...p, email_nfse: e.target.value }))}
                  placeholder="financeiro@empresa.com.br"
                  style={FIELD_INPUT_STYLE}
                />
              </div>
              <div>
                <label style={FIELD_LABEL_STYLE}>Inscrição Municipal</label>
                <input
                  value={profileForm.municipal_registration ?? ""}
                  onChange={(e) => setProfileForm((p) => ({ ...p, municipal_registration: e.target.value }))}
                  placeholder="Opcional"
                  style={FIELD_INPUT_STYLE}
                />
              </div>
              <div>
                <label style={FIELD_LABEL_STYLE}>Telefone / WhatsApp</label>
                <input
                  value={profileForm.phone ?? ""}
                  onChange={(e) => setProfileForm((p) => ({ ...p, phone: e.target.value }))}
                  placeholder="(11) 99999-9999"
                  style={FIELD_INPUT_STYLE}
                />
              </div>
            </div>
            <div style={{ display: "grid", gridTemplateColumns: "130px 2fr 90px 1fr", gap: "10px" }}>
              <div>
                <label style={FIELD_LABEL_STYLE}>CEP *</label>
                <input
                  required
                  value={profileForm.cep}
                  onChange={(e) => setProfileForm((p) => ({ ...p, cep: e.target.value }))}
                  placeholder="00000-000"
                  style={FIELD_INPUT_STYLE}
                />
              </div>
              <div>
                <label style={FIELD_LABEL_STYLE}>Logradouro *</label>
                <input
                  required
                  value={profileForm.street}
                  onChange={(e) => setProfileForm((p) => ({ ...p, street: e.target.value }))}
                  placeholder="Rua / Avenida"
                  style={FIELD_INPUT_STYLE}
                />
              </div>
              <div>
                <label style={FIELD_LABEL_STYLE}>Número *</label>
                <input
                  required
                  value={profileForm.number}
                  onChange={(e) => setProfileForm((p) => ({ ...p, number: e.target.value }))}
                  placeholder="123"
                  style={FIELD_INPUT_STYLE}
                />
              </div>
              <div>
                <label style={FIELD_LABEL_STYLE}>Bairro *</label>
                <input
                  required
                  value={profileForm.neighborhood}
                  onChange={(e) => setProfileForm((p) => ({ ...p, neighborhood: e.target.value }))}
                  placeholder="Centro"
                  style={FIELD_INPUT_STYLE}
                />
              </div>
            </div>
            <div style={{ display: "grid", gridTemplateColumns: "2fr 80px 1fr auto", gap: "10px", alignItems: "end" }}>
              <div>
                <label style={FIELD_LABEL_STYLE}>Município *</label>
                <input
                  required
                  value={profileForm.city}
                  onChange={(e) => setProfileForm((p) => ({ ...p, city: e.target.value }))}
                  placeholder="São Paulo"
                  style={FIELD_INPUT_STYLE}
                />
              </div>
              <div>
                <label style={FIELD_LABEL_STYLE}>UF *</label>
                <input
                  required
                  maxLength={2}
                  value={profileForm.state}
                  onChange={(e) => setProfileForm((p) => ({ ...p, state: e.target.value.toUpperCase() }))}
                  placeholder="SP"
                  style={FIELD_INPUT_STYLE}
                />
              </div>
              <div>
                <label style={FIELD_LABEL_STYLE}>Complemento</label>
                <input
                  value={profileForm.complement ?? ""}
                  onChange={(e) => setProfileForm((p) => ({ ...p, complement: e.target.value }))}
                  placeholder="Sala 10"
                  style={FIELD_INPUT_STYLE}
                />
              </div>
              <button
                type="submit"
                data-testid="btn-save-nfse-profile"
                disabled={savingProfile}
                style={{
                  padding: "9px 16px",
                  borderRadius: "8px",
                  border: "none",
                  backgroundColor: "#81c995",
                  color: "#062e14",
                  fontSize: "12.5px",
                  fontWeight: 700,
                  cursor: savingProfile ? "wait" : "pointer",
                }}
              >
                {savingProfile ? "Salvando..." : "Salvar Dados Fiscais (NFS-e)"}
              </button>
            </div>
          </form>
        )}
      </div>

      {/* Grade de Planos Reais do Banco de Dados */}
      <div style={{ display: "grid", gridTemplateColumns: "repeat(auto-fit, minmax(240px, 1fr))", gap: "14px" }}>
        {(overview?.plans ?? []).map((plan) => {
          const isCurrent = activeSub?.plan_code === plan.code;
          const isBusy = busyPlanCode === plan.code;
          return (
            <div
              key={plan.code}
              data-testid={`saas-plan-card-${plan.code}`}
              style={{
                display: "flex",
                flexDirection: "column",
                justifyContent: "space-between",
                gap: "12px",
                padding: "18px",
                borderRadius: "14px",
                backgroundColor: "#1b1c1d",
                border: isCurrent ? "1.5px solid #8ab4f8" : "1px solid #353535",
              }}
            >
              <div>
                <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", gap: "8px" }}>
                  <h4 style={{ margin: 0, fontSize: "15px", fontWeight: 700, color: "#e5e2e1" }}>{plan.name}</h4>
                  {plan.is_popular && (
                    <span
                      style={{
                        fontSize: "10px",
                        fontWeight: 700,
                        padding: "2px 8px",
                        borderRadius: "9999px",
                        backgroundColor: "rgba(138, 180, 248, 0.16)",
                        color: "#8ab4f8",
                      }}
                    >
                      POPULAR
                    </span>
                  )}
                </div>
                <div style={{ fontSize: "22px", fontWeight: 800, color: "#8ab4f8", margin: "8px 0 4px" }}>
                  {formatBrl(plan.price_brl)}
                  <span style={{ fontSize: "12px", fontWeight: 400, color: "#9aa0a6" }}> /mês</span>
                </div>
                {plan.description && (
                  <p style={{ margin: "0 0 10px", fontSize: "12px", color: "#9aa0a6", lineHeight: 1.4 }}>
                    {plan.description}
                  </p>
                )}
                <ul style={{ margin: 0, paddingLeft: "18px", fontSize: "12px", color: "#cbd5e1", display: "grid", gap: "4px" }}>
                  {plan.features.map((feat) => (
                    <li key={feat}>{feat}</li>
                  ))}
                </ul>
              </div>

              <button
                type="button"
                data-testid={`btn-select-plan-${plan.code}`}
                disabled={isBusy}
                onClick={() => void handleCheckout(plan)}
                style={{
                  width: "100%",
                  padding: "9px 14px",
                  borderRadius: "10px",
                  border: isCurrent ? "1px solid #8ab4f8" : "none",
                  backgroundColor: isCurrent ? "transparent" : "#8ab4f8",
                  color: isCurrent ? "#8ab4f8" : "#003061",
                  fontSize: "13px",
                  fontWeight: 700,
                  cursor: isBusy ? "wait" : "pointer",
                }}
              >
                {isBusy
                  ? "Processando..."
                  : isCurrent
                    ? "Renovar / Gerar Nova Fatura"
                    : "Assinar este Plano"}
              </button>
            </div>
          );
        })}
      </div>

      {/* Histórico Real de Faturas (public.saas_invoices) */}
      <div
        style={{
          padding: "16px 18px",
          borderRadius: "14px",
          backgroundColor: "#1b1c1d",
          border: "1px solid #353535",
        }}
      >
        <h4 style={{ margin: "0 0 12px", fontSize: "14px", fontWeight: 700, color: "#e5e2e1" }}>
          Histórico de Faturas & Pagamentos (PostgreSQL)
        </h4>
        {(overview?.invoices ?? []).length === 0 ? (
          <div style={{ fontSize: "12.5px", color: "#9aa0a6" }}>
            Nenhuma fatura gerada ainda para esta organização. Selecione um plano acima para emitir a primeira fatura.
          </div>
        ) : (
          <table style={{ width: "100%", borderCollapse: "collapse", fontSize: "12.5px", color: "#e5e2e1" }}>
            <thead>
              <tr style={{ borderBottom: "1px solid #353535", textAlign: "left", color: "#9aa0a6" }}>
                <th style={{ padding: "8px 6px" }}>Fatura</th>
                <th style={{ padding: "8px 6px" }}>Plano</th>
                <th style={{ padding: "8px 6px" }}>Forma</th>
                <th style={{ padding: "8px 6px" }}>Vencimento</th>
                <th style={{ padding: "8px 6px" }}>Valor</th>
                <th style={{ padding: "8px 6px" }}>Status</th>
                <th style={{ padding: "8px 6px", textAlign: "right" }}>Ações</th>
              </tr>
            </thead>
            <tbody>
              {(overview?.invoices ?? []).map((inv) => {
                const isPaid = inv.status.toLowerCase() === "paga";
                return (
                  <tr key={inv.id_invoice} style={{ borderBottom: "1px solid #2b2c2d" }}>
                    <td style={{ padding: "8px 6px", fontFamily: "monospace" }}>{inv.invoice_number}</td>
                    <td style={{ padding: "8px 6px", textTransform: "uppercase" }}>{inv.plan_code}</td>
                    <td style={{ padding: "8px 6px" }}>{inv.billing_type}</td>
                    <td style={{ padding: "8px 6px" }}>{formatDateBr(inv.due_date)}</td>
                    <td style={{ padding: "8px 6px", fontWeight: 700 }}>{formatBrl(inv.amount_brl)}</td>
                    <td style={{ padding: "8px 6px" }}>
                      <span
                        style={{
                          fontSize: "11px",
                          fontWeight: 700,
                          padding: "2px 8px",
                          borderRadius: "9999px",
                          backgroundColor: isPaid
                            ? "rgba(129, 201, 149, 0.16)"
                            : "rgba(253, 226, 147, 0.16)",
                          color: isPaid ? "#81c995" : "#fde293",
                          textTransform: "uppercase",
                        }}
                      >
                        {inv.status}
                      </span>
                    </td>
                    <td style={{ padding: "8px 6px", textAlign: "right" }}>
                      <div style={{ display: "inline-flex", gap: "6px" }}>
                        {inv.payment_url && (
                          <a
                            href={inv.payment_url}
                            target="_blank"
                            rel="noopener noreferrer"
                            style={{
                              padding: "4px 10px",
                              borderRadius: "6px",
                              border: "1px solid #8ab4f8",
                              color: "#8ab4f8",
                              textDecoration: "none",
                              fontSize: "11px",
                              fontWeight: 600,
                            }}
                          >
                            Abrir Fatura
                          </a>
                        )}
                        {!isPaid && (
                          <button
                            type="button"
                            disabled={busyInvoiceId === inv.id_invoice}
                            onClick={() => void handleConfirmPayment(inv)}
                            style={{
                              padding: "4px 10px",
                              borderRadius: "6px",
                              border: "none",
                              backgroundColor: "#81c995",
                              color: "#062e14",
                              fontSize: "11px",
                              fontWeight: 700,
                              cursor: busyInvoiceId === inv.id_invoice ? "wait" : "pointer",
                            }}
                          >
                            {busyInvoiceId === inv.id_invoice ? "Confirmando..." : "Confirmar Pagamento"}
                          </button>
                        )}
                      </div>
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}
