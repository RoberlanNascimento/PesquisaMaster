export type BillingPaymentMethod = "PIX" | "BOLETO" | "CREDIT_CARD" | "TRANSFERENCIA" | string;

export interface SaasPaymentType {
  readonly id_payment_type: number;
  readonly code: string;
  readonly name: string;
  readonly description?: string | null;
  readonly installments_allowed: boolean;
}

export interface SaasPaymentMethod {
  readonly id_payment_method: number;
  readonly code: string;
  readonly name: string;
  readonly description?: string | null;
  readonly requires_nfse_profile: boolean;
}

export interface SaasBillingProfile {
  readonly id_billing_profile?: number;
  readonly tenant_id?: number;
  readonly person_type: "PF" | "PJ";
  readonly document_number: string;
  readonly legal_name: string;
  readonly municipal_registration?: string | null;
  readonly email_nfse: string;
  readonly phone?: string | null;
  readonly cep: string;
  readonly street: string;
  readonly number: string;
  readonly complement?: string | null;
  readonly neighborhood: string;
  readonly city: string;
  readonly ibge_city_code?: string | null;
  readonly state: string;
  readonly updated_at?: string;
}

export interface SaasPlan {
  readonly id_plan: number;
  readonly code: string;
  readonly name: string;
  readonly description?: string | null;
  readonly price_brl: number;
  readonly billing_cycle: string;
  readonly max_active_surveys: number;
  readonly max_interviews_month: number;
  readonly features: readonly string[];
  readonly is_popular: boolean;
}

export interface SaasSubscription {
  readonly id_subscription: number;
  readonly tenant_id: number;
  readonly plan_code: string;
  readonly status: string;
  readonly billing_type: BillingPaymentMethod;
  readonly gateway: string;
  readonly current_period_start: string;
  readonly current_period_end: string;
  readonly updated_at: string;
}

export interface SaasInvoice {
  readonly id_invoice: number;
  readonly tenant_id: number;
  readonly invoice_number: string;
  readonly plan_code: string;
  readonly amount_brl: number;
  readonly billing_type: string;
  readonly payment_type_code: string;
  readonly status: string;
  readonly nfse_status: string;
  readonly nfse_number?: string | null;
  readonly nfse_pdf_url?: string | null;
  readonly due_date: string;
  readonly paid_at?: string | null;
  readonly payment_url?: string | null;
  readonly created_at: string;
}

export interface SaasBillingOverview {
  readonly plans: readonly SaasPlan[];
  readonly payment_types: readonly SaasPaymentType[];
  readonly payment_methods: readonly SaasPaymentMethod[];
  readonly billing_profile: SaasBillingProfile | null;
  readonly subscription: SaasSubscription;
  readonly invoices: readonly SaasInvoice[];
  readonly gateway_configured: boolean;
  readonly schema_bootstrapped: boolean;
}
