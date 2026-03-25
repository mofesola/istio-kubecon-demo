#!/usr/bin/env bash

set -euo pipefail

NAMESPACES=("mesh-sidecar" "mesh-ambient-l4" "mesh-ambient-l7")
FORTIO_IMAGE="${FORTIO_IMAGE:-docker.io/fortio/fortio:latest}"

log() {
  echo "[$(date +'%Y-%m-%d %H:%M:%S')] $*"
}

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "Missing required command: $1" >&2
    exit 1
  fi
}

apply_namespace_config() {
  log "Creating namespaces and applying labels..."

  kubectl create namespace mesh-sidecar --dry-run=client -o yaml | kubectl apply -f -
  kubectl create namespace mesh-ambient-l4 --dry-run=client -o yaml | kubectl apply -f -
  kubectl create namespace mesh-ambient-l7 --dry-run=client -o yaml | kubectl apply -f -

  kubectl label namespace mesh-sidecar istio-injection=enabled --overwrite
  kubectl label namespace mesh-ambient-l4 istio.io/dataplane-mode=ambient --overwrite
  kubectl label namespace mesh-ambient-l7 istio.io/dataplane-mode=ambient --overwrite
}

deploy_fortio_for_namespace() {
  local ns="$1"
  local with_waypoint="$2"

  log "Deploying Fortio server/client into namespace: ${ns}"

  kubectl apply -n "${ns}" -f - <<EOF
apiVersion: v1
kind: ServiceAccount
metadata:
  name: fortio-server
---
apiVersion: v1
kind: Service
metadata:
  name: fortio-server
  labels:
    app: fortio-server
spec:
  selector:
    app: fortio-server
  ports:
    - name: http
      port: 8080
      targetPort: 8080
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: fortio-server
  labels:
    app: fortio-server
spec:
  replicas: 1
  selector:
    matchLabels:
      app: fortio-server
  template:
    metadata:
      labels:
        app: fortio-server
    spec:
      serviceAccountName: fortio-server
      containers:
        - name: fortio
          image: ${FORTIO_IMAGE}
          imagePullPolicy: IfNotPresent
          args: ["server", "-http-port", "8080", "-grpc-port", "8079"]
          ports:
            - containerPort: 8080
              name: http
            - containerPort: 8079
              name: grpc
          resources:
            requests:
              cpu: 100m
              memory: 128Mi
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: fortio-client
  labels:
    app: fortio-client
spec:
  replicas: 1
  selector:
    matchLabels:
      app: fortio-client
  template:
    metadata:
      labels:
        app: fortio-client
    spec:
      containers:
        - name: fortio
          image: ${FORTIO_IMAGE}
          imagePullPolicy: IfNotPresent
          args: ["server", "-http-port", "8080", "-grpc-port", "8079"]
          resources:
            requests:
              cpu: 100m
              memory: 128Mi
EOF

  if [[ "${with_waypoint}" == "true" ]]; then
    log "Configuring waypoint proxy in namespace: ${ns}"

    kubectl apply -n "${ns}" -f - <<'EOF'
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: fortio-waypoint
  labels:
    istio.io/waypoint-for: all
spec:
  gatewayClassName: istio-waypoint
  listeners:
    - name: mesh
      port: 15008
      protocol: HBONE
EOF

    kubectl label serviceaccount fortio-server -n "${ns}" istio.io/use-waypoint=fortio-waypoint --overwrite
    kubectl label service fortio-server -n "${ns}" istio.io/use-waypoint=fortio-waypoint --overwrite
  fi
}

wait_for_pods_running() {
  local ns="$1"
  log "Waiting for deployments and pods in namespace: ${ns}"

  kubectl rollout status deployment/fortio-server -n "${ns}" --timeout=180s
  kubectl rollout status deployment/fortio-client -n "${ns}" --timeout=180s
  kubectl wait --for=condition=Ready pod -l app=fortio-server -n "${ns}" --timeout=180s
  kubectl wait --for=condition=Ready pod -l app=fortio-client -n "${ns}" --timeout=180s
}

check_sidecar_expectations() {
  local sidecar_count
  local l4_count
  local l7_count

  log "Validating sidecar placement expectations..."

  sidecar_count="$(kubectl get pods -n mesh-sidecar -l 'app in (fortio-server,fortio-client)' -o jsonpath='{range .items[*]}{range .spec.containers[*]}{.name}{"\n"}{end}{end}' | rg -x "istio-proxy" -c || true)"
  l4_count="$(kubectl get pods -n mesh-ambient-l4 -l 'app in (fortio-server,fortio-client)' -o jsonpath='{range .items[*]}{range .spec.containers[*]}{.name}{"\n"}{end}{end}' | rg -x "istio-proxy" -c || true)"
  l7_count="$(kubectl get pods -n mesh-ambient-l7 -l 'app in (fortio-server,fortio-client)' -o jsonpath='{range .items[*]}{range .spec.containers[*]}{.name}{"\n"}{end}{end}' | rg -x "istio-proxy" -c || true)"

  if [[ "${sidecar_count}" -lt 1 ]]; then
    echo "ERROR: No istio-proxy sidecar found in mesh-sidecar namespace." >&2
    exit 1
  fi

  if [[ "${l4_count}" -ne 0 || "${l7_count}" -ne 0 ]]; then
    echo "ERROR: istio-proxy sidecar found in ambient namespaces (expected none)." >&2
    echo "mesh-ambient-l4 count: ${l4_count}" >&2
    echo "mesh-ambient-l7 count: ${l7_count}" >&2
    exit 1
  fi

  kubectl wait --for=condition=Programmed gateway/fortio-waypoint -n mesh-ambient-l7 --timeout=180s
  kubectl wait --for=condition=Ready pod -l gateway.networking.k8s.io/gateway-name=fortio-waypoint -n mesh-ambient-l7 --timeout=180s
  kubectl get serviceaccount fortio-server -n mesh-ambient-l7 -o jsonpath='{.metadata.labels.istio\.io/use-waypoint}' | rg -x "fortio-waypoint" >/dev/null
  kubectl get service fortio-server -n mesh-ambient-l7 -o jsonpath='{.metadata.labels.istio\.io/use-waypoint}' | rg -x "fortio-waypoint" >/dev/null

  log "Sidecar validation passed."
}

main() {
  require_cmd kubectl
  require_cmd rg

  apply_namespace_config
  deploy_fortio_for_namespace "mesh-sidecar" "false"
  deploy_fortio_for_namespace "mesh-ambient-l4" "false"
  deploy_fortio_for_namespace "mesh-ambient-l7" "true"

  wait_for_pods_running "mesh-sidecar"
  wait_for_pods_running "mesh-ambient-l4"
  wait_for_pods_running "mesh-ambient-l7"

  check_sidecar_expectations
  log "Setup complete."
}

main "$@"
