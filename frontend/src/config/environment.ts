// Environment configuration for the frontend
// This centralizes all API endpoints and configuration

interface AppConfig {
  apiUrl: string;
  wsUrl: string;
  frontendUrl: string;
  stripe: {
    publishableKey: string;
  };
}

// Shape of window.__MUNCH_RUNTIME__ emitted by /env.js in the prod image.
interface RuntimeConfig {
  apiUrl?: string;
  wsUrl?: string;
  frontendUrl?: string;
  stripePublishableKey?: string;
}

const getConfig = (): AppConfig => {
  // Runtime overrides: the prod nginx image emits /env.js at container start
  // (frontend/docker/90-runtime-env.sh) so one image serves any host. CRA
  // build-time env vars remain the local/CI path.
  const runtime = (window as unknown as { __MUNCH_RUNTIME__?: RuntimeConfig })
    .__MUNCH_RUNTIME__;

  const apiUrl = runtime?.apiUrl || process.env.REACT_APP_API_URL || 'http://localhost:8080';
  const wsUrl = runtime?.wsUrl || process.env.REACT_APP_WS_URL || 'ws://localhost:8080';
  const frontendUrl =
    runtime?.frontendUrl || process.env.REACT_APP_FRONTEND_URL || 'http://localhost:3000';
  const stripePublishableKey =
    runtime?.stripePublishableKey || process.env.REACT_APP_STRIPE_PUBLISHABLE_KEY || '';

  return {
    apiUrl,
    wsUrl,
    frontendUrl,
    stripe: {
      publishableKey: stripePublishableKey,
    },
  };
};

export const config = getConfig();

// Helper functions for common API calls
export const api = {
  baseUrl: config.apiUrl,
  base: () => `${config.apiUrl}/api`,

  // API endpoints
  qr: (orderId: string) => `${config.apiUrl}/api/qr/${orderId}`,
  orders: (orderId: string) => `${config.apiUrl}/api/orders/${orderId}`,
  menuItems: () => `${config.apiUrl}/api/menu/items`,
  adminMenuItems: () => `${config.apiUrl}/api/admin/menu/items`,
  menuItem: (id: string) => `${config.apiUrl}/api/menu/items/${id}`,
  generateQr: () => `${config.apiUrl}/api/qr/generate`,
  createQr: () => `${config.apiUrl}/api/qr/create`,
  mockOrder: () => `${config.apiUrl}/api/pos/mock-order`,
  posOrder: () => `${config.apiUrl}/api/pos/order`,
  updateOrder: () => `${config.apiUrl}/api/orders/update`,
  adminSessions: () => `${config.apiUrl}/api/admin/sessions`,
  paymentIntents: () => `${config.apiUrl}/api/payments/intents`,
  cancelPaymentIntent: (id: string) => `${config.apiUrl}/api/payments/intents/${id}/cancel`,

  // WebSocket endpoints
  wsSession: (sessionId?: string) =>
    sessionId
      ? `${config.wsUrl}/ws/session/${sessionId}`
      : `${config.wsUrl}/ws/session`,
};

// Frontend URL helpers
export const frontend = {
  baseUrl: config.frontendUrl,
  checkUrl: (orderId: string) => `${config.frontendUrl}/check/${orderId}`,
  adminUrl: (path: string) => `${config.frontendUrl}/admin/${path}`,
};

export default config;
