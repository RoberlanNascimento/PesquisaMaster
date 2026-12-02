import { API_BASE_URL } from "../../lib/apiConfig";
import type {
  BillingPaymentMethod,
  SaasBillingOverview,
  SaasBillingProfile,
} from "./types";

function resolveEndpoint(baseUrl: string | undefined, path: string): string {
  const cleanBase = (baseUrl ?? API_BASE_URL).replace(/\/+$/, "");
  return `${cleanBase}/api/v1/saas-billing${path}`;
}

export async function fetchSaasBillingOverview(
  apiBaseUrl?: string,
): Promise<SaasBillingOverview> {
  const res = await fetch(resolveEndpoint(apiBaseUrl, "/overview"), {
    cache: "no-store",
  });
  if (!res.ok) {
    const err = (await res.json().catch(() => ({}))) as { detail?: string };
    throw new Error(err.detail || `Erro ao carregar assinatura SaaS (HTTP ${res.status}).`);
  }
  return (await res.json()) as SaasBillingOverview;
}

export async function saveSaasBillingProfile(
  profile: SaasBillingProfile,
  apiBaseUrl?: string,
): Promise<SaasBillingProfile> {
  const res = await fetch(resolveEndpoint(apiBaseUrl, "/billing-profile"), {
    method: "PUT",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(profile),
  });
  const data = (await res.json().catch(() => ({}))) as Record<string, unknown>;
  if (!res.ok) {
    throw new Error(
      typeof data.detail === "string"
        ? data.detail
        : `Erro ao salvar dados fiscais NFS-e (HTTP ${res.status}).`,
    );
  }
  return data as unknown as SaasBillingProfile;
}

export async function checkoutSaasPlan(
  planCode: string,
  billingType: BillingPaymentMethod,
  paymentTypeCode: string,
  apiBaseUrl?: string,
): Promise<{
  status: string;
  mode: string;
  plan_code: string;
  invoice: {
    id_invoice: number;
    invoice_number: string;
    status: string;
    nfse_status: string;
    amount_brl: number;
    due_date: string;
    payment_url?: string | null;
  };
}> {
  const res = await fetch(resolveEndpoint(apiBaseUrl, "/checkout"), {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      plan_code: planCode,
      billing_type: billingType,
      payment_type_code: paymentTypeCode,
    }),
  });
  const data = (await res.json().catch(() => ({}))) as Record<string, unknown>;
  if (!res.ok) {
    throw new Error(
      typeof data.detail === "string"
        ? data.detail
        : `Erro ao processar assinatura (HTTP ${res.status}).`,
    );
  }
  return data as ReturnType<typeof checkoutSaasPlan> extends Promise<infer R> ? R : never;
}

export async function confirmSaasInvoicePayment(
  idInvoice: number,
  apiBaseUrl?: string,
): Promise<{ status: string; invoice_number: string; invoice_status: string }> {
  const res = await fetch(
    resolveEndpoint(apiBaseUrl, `/invoices/${idInvoice}/confirm-payment`),
    { method: "POST" },
  );
  const data = (await res.json().catch(() => ({}))) as Record<string, unknown>;
  if (!res.ok) {
    throw new Error(
      typeof data.detail === "string"
        ? data.detail
        : `Erro ao confirmar pagamento (HTTP ${res.status}).`,
    );
  }
  return data as { status: string; invoice_number: string; invoice_status: string };
}

export async function cancelSaasSubscription(
  apiBaseUrl?: string,
): Promise<{ status: string; subscription_status: string; valid_until: string }> {
  const res = await fetch(resolveEndpoint(apiBaseUrl, "/cancel-subscription"), {
    method: "POST",
  });
  const data = (await res.json().catch(() => ({}))) as Record<string, unknown>;
  if (!res.ok) {
    throw new Error(
      typeof data.detail === "string"
        ? data.detail
        : `Erro ao cancelar assinatura (HTTP ${res.status}).`,
    );
  }
  return data as { status: string; subscription_status: string; valid_until: string };
}

export async function updateSaasPlanPrice(
  planCode: string,
  payload: {
    price_brl: number;
    name?: string;
    max_active_surveys?: number;
    max_interviews_month?: number;
  },
  apiBaseUrl?: string,
): Promise<void> {
  const res = await fetch(resolveEndpoint(apiBaseUrl, `/plans/${encodeURIComponent(planCode)}/price`), {
    method: "PUT",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(payload),
  });
  const data = (await res.json().catch(() => ({}))) as Record<string, unknown>;
  if (!res.ok) {
    throw new Error(
      typeof data.detail === "string"
        ? data.detail
        : `Erro ao reajustar preço do plano (HTTP ${res.status}).`,
    );
  }
}
