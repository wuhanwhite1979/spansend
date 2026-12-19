// SpanSend Global - Billing & Checkout Configuration (Creem + Paddle MoR)
// Replace empty strings with your live Creem / Paddle checkout URLs.
// Both act as Merchant of Record (MoR) and automatically handle global VAT/sales tax.
import { SITE_CONFIG } from './site-config.js?v=1.0.1';

export const BILLING_CONFIG = {
  // Creem (fast solo-dev onboarding)
  creemMonthlyUrl: '', // e.g. 'https://www.creem.io/checkout/prod_xxxx_monthly'
  creemYearlyUrl: '',  // e.g. 'https://www.creem.io/checkout/prod_xxxx_yearly'
  creemTeamUrl: '',    // e.g. 'https://www.creem.io/checkout/prod_xxxx_team'

  // Paddle (cards, PayPal, Apple Pay)
  paddleMonthlyUrl: '', // e.g. 'https://pay.paddle.com/checkout/xxxx_monthly'
  paddleYearlyUrl: '',  // e.g. 'https://pay.paddle.com/checkout/xxxx_yearly'
  paddleTeamUrl: '',    // e.g. 'https://pay.paddle.com/checkout/xxxx_team'

  salesEmail: SITE_CONFIG.salesEmail,
  githubUrl: SITE_CONFIG.githubUrl,
};

export function resolveCheckoutUrl(provider, plan) {
  const key = `${provider}${plan[0].toUpperCase()}${plan.slice(1)}Url`;
  return String(BILLING_CONFIG[key] || '').trim();
}
