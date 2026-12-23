#!/usr/bin/env bash
# ONE Traefik deployment serves BOTH APIs: the Ingress provider (default IngressClass 'traefik')
# and the Gateway API provider (GatewayClass 'traefik'). Same data plane -> the only variable is the API.
set -euo pipefail
helm repo add traefik https://traefik.github.io/charts >/dev/null 2>&1 || true
helm repo update traefik >/dev/null
helm upgrade --install traefik traefik/traefik --version 43.3.1 -n traefik --create-namespace \
  --set providers.kubernetesIngress.enabled=true \
  --set ingressClass.enabled=true \
  --set providers.kubernetesGateway.enabled=true \
  --set gatewayClass.enabled=true \
  --set gateway.enabled=false
# no helm --wait: it blocks on the LoadBalancer IP that kind never assigns
kubectl -n traefik rollout status deploy/traefik --timeout=5m
