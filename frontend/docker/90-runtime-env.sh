#!/bin/sh
# Emits /usr/share/nginx/html/env.js at container start so the built CRA
# bundle can read per-deployment endpoints at runtime (CRA bakes
# REACT_APP_* at build time, which would pin one image to one host).
# Reads RUNTIME_* env vars; safe defaults for local use.
set -eu

cat > /usr/share/nginx/html/env.js <<EOF
window.__MUNCH_RUNTIME__ = {
  apiUrl: "${RUNTIME_API_URL:-}",
  wsUrl: "${RUNTIME_WS_URL:-}",
  frontendUrl: "${RUNTIME_FRONTEND_URL:-}",
  stripePublishableKey: "${RUNTIME_STRIPE_PUBLISHABLE_KEY:-}"
};
EOF
