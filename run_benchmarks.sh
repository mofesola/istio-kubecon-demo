#!/usr/bin/env bash

set -euo pipefail

RPS="${RPS:-2000}"
DURATION="${DURATION:-5m}"
TARGET_URL="${TARGET_URL:-http://fortio-server:8080/fortio/}"

RESULT_SIDECAR="results_sidecar.json"
RESULT_L4="results_l4.json"
RESULT_L7="results_l7.json"

TOP_SIDECAR="top_sidecar.txt"
TOP_L4="top_l4.txt"
TOP_L7="top_l7.txt"

log() {
  echo "[$(date +'%Y-%m-%d %H:%M:%S')] $*"
}

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "Missing required command: $1" >&2
    exit 1
  fi
}

to_millicores() {
  local cpu="$1"
  if [[ "${cpu}" == *m ]]; then
    echo "${cpu%m}"
  else
    awk -v v="${cpu}" 'BEGIN { printf "%.0f", v * 1000 }'
  fi
}

to_mib() {
  local mem="$1"
  case "${mem}" in
    *Ki) awk -v v="${mem%Ki}" 'BEGIN { printf "%.0f", v / 1024 }' ;;
    *Mi) echo "${mem%Mi}" ;;
    *Gi) awk -v v="${mem%Gi}" 'BEGIN { printf "%.0f", v * 1024 }' ;;
    *) echo "0" ;;
  esac
}

max_cpu_from_file() {
  local file="$1"
  local max=0
  if [[ ! -s "${file}" ]]; then
    echo "0"
    return
  fi
  while read -r _ _ cpu _; do
    [[ -z "${cpu:-}" ]] && continue
    local m
    m="$(to_millicores "${cpu}")"
    if (( m > max )); then
      max="${m}"
    fi
  done < "${file}"
  echo "${max}"
}

max_mem_from_file() {
  local file="$1"
  local max=0
  if [[ ! -s "${file}" ]]; then
    echo "0"
    return
  fi
  while read -r _ _ _ mem; do
    [[ -z "${mem:-}" ]] && continue
    local mib
    mib="$(to_mib "${mem}")"
    if (( mib > max )); then
      max="${mib}"
    fi
  done < "${file}"
  echo "${max}"
}

fortio_client_pod() {
  local ns="$1"
  kubectl get pod -n "${ns}" -l app=fortio-client -o jsonpath='{.items[0].metadata.name}'
}

run_fortio_test() {
  local ns="$1"
  local output="$2"

  local pod
  pod="$(fortio_client_pod "${ns}")"
  if [[ -z "${pod}" ]]; then
    echo "No fortio-client pod found in namespace ${ns}" >&2
    exit 1
  fi

  log "Running Fortio test in ${ns}: RPS=${RPS}, DURATION=${DURATION}"
  kubectl exec -n "${ns}" "${pod}" -- fortio load -qps "${RPS}" -t "${DURATION}" -json - "${TARGET_URL}" > "${output}"
  log "Saved result JSON to ${output}"
}

capture_usage_sidecar() {
  local file="$1"
  : > "${file}"

  local app_tmp proxy_tmp sidecar_top_tmp
  app_tmp="$(mktemp)"
  proxy_tmp="$(mktemp)"
  sidecar_top_tmp="$(mktemp)"

  kubectl top pod -n mesh-sidecar --containers --no-headers > "${sidecar_top_tmp}" || true
  rg 'fortio-(server|client).* fortio ' "${sidecar_top_tmp}" > "${app_tmp}" || true
  rg 'fortio-(server|client).* istio-proxy ' "${sidecar_top_tmp}" > "${proxy_tmp}" || true

  {
    echo "Mode: sidecar"
    echo "Namespace: mesh-sidecar"
    echo "App containers (fortio):"
    cat "${app_tmp}" 2>/dev/null || true
    echo "Proxy containers (istio-proxy sidecars):"
    cat "${proxy_tmp}" 2>/dev/null || true
  } >> "${file}"

  SIDECAR_APP_MAX_CPU="$(max_cpu_from_file "${app_tmp}")"
  SIDECAR_PROXY_MAX_CPU="$(max_cpu_from_file "${proxy_tmp}")"
  SIDECAR_APP_MAX_MEM="$(max_mem_from_file "${app_tmp}")"
  SIDECAR_PROXY_MAX_MEM="$(max_mem_from_file "${proxy_tmp}")"

  rm -f "${app_tmp}" "${proxy_tmp}" "${sidecar_top_tmp}"
}

capture_usage_l4() {
  local file="$1"
  : > "${file}"

  local app_tmp ztunnel_tmp l4_top_tmp ztunnel_top_tmp
  app_tmp="$(mktemp)"
  ztunnel_tmp="$(mktemp)"
  l4_top_tmp="$(mktemp)"
  ztunnel_top_tmp="$(mktemp)"

  kubectl top pod -n mesh-ambient-l4 --containers --no-headers > "${l4_top_tmp}" || true
  kubectl top pod -n istio-system --containers --no-headers > "${ztunnel_top_tmp}" || true
  rg 'fortio-(server|client).* fortio ' "${l4_top_tmp}" > "${app_tmp}" || true
  rg 'ztunnel.* ztunnel ' "${ztunnel_top_tmp}" > "${ztunnel_tmp}" || true

  {
    echo "Mode: ambient-l4"
    echo "Namespace: mesh-ambient-l4"
    echo "App containers (fortio):"
    cat "${app_tmp}" 2>/dev/null || true
    echo "Proxy containers (ztunnel):"
    cat "${ztunnel_tmp}" 2>/dev/null || true
  } >> "${file}"

  L4_APP_MAX_CPU="$(max_cpu_from_file "${app_tmp}")"
  L4_PROXY_MAX_CPU="$(max_cpu_from_file "${ztunnel_tmp}")"
  L4_APP_MAX_MEM="$(max_mem_from_file "${app_tmp}")"
  L4_PROXY_MAX_MEM="$(max_mem_from_file "${ztunnel_tmp}")"

  rm -f "${app_tmp}" "${ztunnel_tmp}" "${l4_top_tmp}" "${ztunnel_top_tmp}"
}

capture_usage_l7() {
  local file="$1"
  : > "${file}"

  local app_tmp ztunnel_tmp waypoint_tmp proxy_all_tmp l7_top_tmp ztunnel_top_tmp
  app_tmp="$(mktemp)"
  ztunnel_tmp="$(mktemp)"
  waypoint_tmp="$(mktemp)"
  proxy_all_tmp="$(mktemp)"
  l7_top_tmp="$(mktemp)"
  ztunnel_top_tmp="$(mktemp)"

  kubectl top pod -n mesh-ambient-l7 --containers --no-headers > "${l7_top_tmp}" || true
  kubectl top pod -n istio-system --containers --no-headers > "${ztunnel_top_tmp}" || true
  rg 'fortio-(server|client).* fortio ' "${l7_top_tmp}" > "${app_tmp}" || true
  rg 'ztunnel.* ztunnel ' "${ztunnel_top_tmp}" > "${ztunnel_tmp}" || true
  rg 'fortio-waypoint.* istio-proxy ' "${l7_top_tmp}" > "${waypoint_tmp}" || true
  cat "${ztunnel_tmp}" "${waypoint_tmp}" > "${proxy_all_tmp}" || true

  {
    echo "Mode: ambient-l7"
    echo "Namespace: mesh-ambient-l7"
    echo "App containers (fortio):"
    cat "${app_tmp}" 2>/dev/null || true
    echo "Proxy containers (ztunnel + waypoint):"
    cat "${ztunnel_tmp}" 2>/dev/null || true
    cat "${waypoint_tmp}" 2>/dev/null || true
  } >> "${file}"

  L7_APP_MAX_CPU="$(max_cpu_from_file "${app_tmp}")"
  L7_PROXY_MAX_CPU="$(max_cpu_from_file "${proxy_all_tmp}")"
  L7_APP_MAX_MEM="$(max_mem_from_file "${app_tmp}")"
  L7_PROXY_MAX_MEM="$(max_mem_from_file "${proxy_all_tmp}")"

  rm -f "${app_tmp}" "${ztunnel_tmp}" "${waypoint_tmp}" "${proxy_all_tmp}" "${l7_top_tmp}" "${ztunnel_top_tmp}"
}

extract_avg_latency_ms() {
  local file="$1"
  jq -r '(.DurationHistogram.Avg // .DurationHistogram.average // 0) * 1000' "${file}"
}

extract_p99_latency_ms() {
  local file="$1"
  jq -r '
    (
      [ .DurationHistogram.Percentiles[]?
        | select((.Percentile // .percentile) == 99)
        | (.Value // .value)
      ][0]
      // .DurationHistogram.P99
      // 0
    ) * 1000
  ' "${file}"
}

print_summary_table() {
  local sidecar_avg sidecar_p99 l4_avg l4_p99 l7_avg l7_p99

  sidecar_avg="$(extract_avg_latency_ms "${RESULT_SIDECAR}")"
  sidecar_p99="$(extract_p99_latency_ms "${RESULT_SIDECAR}")"
  l4_avg="$(extract_avg_latency_ms "${RESULT_L4}")"
  l4_p99="$(extract_p99_latency_ms "${RESULT_L4}")"
  l7_avg="$(extract_avg_latency_ms "${RESULT_L7}")"
  l7_p99="$(extract_p99_latency_ms "${RESULT_L7}")"

  echo
  echo "Comparative Summary (RPS=${RPS}, Duration=${DURATION})"
  printf "%-16s %-18s %-18s %-18s %-18s\n" "Mode" "Avg Latency (ms)" "P99 Latency (ms)" "Max App CPU (m)" "Max Proxy CPU (m)"
  printf "%-16s %-18.2f %-18.2f %-18s %-18s\n" "mesh-sidecar" "${sidecar_avg}" "${sidecar_p99}" "${SIDECAR_APP_MAX_CPU}" "${SIDECAR_PROXY_MAX_CPU}"
  printf "%-16s %-18.2f %-18.2f %-18s %-18s\n" "mesh-ambient-l4" "${l4_avg}" "${l4_p99}" "${L4_APP_MAX_CPU}" "${L4_PROXY_MAX_CPU}"
  printf "%-16s %-18.2f %-18.2f %-18s %-18s\n" "mesh-ambient-l7" "${l7_avg}" "${l7_p99}" "${L7_APP_MAX_CPU}" "${L7_PROXY_MAX_CPU}"
  echo
  echo "Memory snapshot (Mi) - App/Proxy"
  printf "%-16s %s/%s\n" "mesh-sidecar" "${SIDECAR_APP_MAX_MEM}" "${SIDECAR_PROXY_MAX_MEM}"
  printf "%-16s %s/%s\n" "mesh-ambient-l4" "${L4_APP_MAX_MEM}" "${L4_PROXY_MAX_MEM}"
  printf "%-16s %s/%s\n" "mesh-ambient-l7" "${L7_APP_MAX_MEM}" "${L7_PROXY_MAX_MEM}"
  echo
  echo "Detailed kubectl top snapshots:"
  echo "  - ${TOP_SIDECAR}"
  echo "  - ${TOP_L4}"
  echo "  - ${TOP_L7}"
}

main() {
  require_cmd kubectl
  require_cmd jq
  require_cmd rg
  require_cmd awk

  run_fortio_test "mesh-ambient-l7" "${RESULT_L7}"
  capture_usage_l7 "${TOP_L7}"

  run_fortio_test "mesh-ambient-l4" "${RESULT_L4}"
  capture_usage_l4 "${TOP_L4}"

  run_fortio_test "mesh-sidecar" "${RESULT_SIDECAR}"
  capture_usage_sidecar "${TOP_SIDECAR}"

  print_summary_table
}

main "$@"
