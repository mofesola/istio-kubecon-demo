# KubeCon — Istio sidecar vs ambient benchmarks

This repository holds scripts and examples to compare **traditional sidecar** mesh traffic with **Istio ambient** (L4-only and L7 with Waypoint), plus a small **cost pro forma** for messaging about infrastructure savings.

## Contents

| Item | Purpose |
|------|---------|
| `setup_namespaces.sh` | Creates namespaces, labels them for sidecar vs ambient, deploys Fortio workloads |
| `run_benchmarks.sh` | Runs Fortio load tests and captures CPU/memory snapshots; writes JSON + `kubectl top` text |
| `ambient_cost_proforma.py` | Compares estimated monthly/annual cost: sidecar vs ambient (with a 15% operational “lifecycle dividend” on ambient) |
| `waypoint-proxy-examples/` | Sample YAML for Waypoint Gateway, HPA, PDB, and workload labels |

## Prerequisites

- A Kubernetes cluster with **Istio** installed and configured for both injection and ambient modes.
- Local tools: `kubectl`, `jq`, `rg` ([ripgrep](https://github.com/BurntSushi/ripgrep)), `awk`.
- Cluster must expose metrics used by `kubectl top pod` (Metrics Server or equivalent).

## Cluster setup

From the repo root:

```bash
chmod +x setup_namespaces.sh run_benchmarks.sh
./setup_namespaces.sh
```

This script:

- Creates namespaces: `mesh-sidecar`, `mesh-ambient-l4`, `mesh-ambient-l7`
- Applies Istio labels: sidecar injection on `mesh-sidecar`; `istio.io/dataplane-mode=ambient` on the ambient namespaces
- Deploys Fortio server/client workloads (and Waypoint-related pieces where applicable for L7)

Customize the Fortio image if needed:

```bash
FORTIO_IMAGE=docker.io/fortio/fortio:latest ./setup_namespaces.sh
```

Complete any cluster-specific steps (e.g. Waypoint Gateway, policies) using your own manifests or the files under `waypoint-proxy-examples/`.

## Running benchmarks

```bash
./run_benchmarks.sh
```

The script:

1. Runs Fortio load inside each mode’s client pod against the in-namespace Fortio server URL.
2. Saves JSON results: `results_sidecar.json`, `results_l4.json`, `results_l7.json`.
3. Captures `kubectl top pod` snapshots: `top_sidecar.txt`, `top_l4.txt`, `top_l7.txt`.
4. Prints a summary table: latency (avg / P99) and max observed app vs proxy CPU (and memory lines).

### Environment variables

| Variable | Default | Meaning |
|----------|---------|---------|
| `RPS` | `2000` | Fortio requests per second |
| `DURATION` | `5m` | Fortio test duration |
| `TARGET_URL` | `http://fortio-server:8080/fortio/` | URL the Fortio client hits |

Example:

```bash
RPS=3000 DURATION=10m ./run_benchmarks.sh
```

## Cost pro forma (ambient vs traditional)

`ambient_cost_proforma.py` turns benchmark-derived CPU/memory constants into a rough **USD** comparison: every pod pays a sidecar in the traditional model; ambient charges ztunnel per node plus Waypoint cost for a configurable fraction of pods (L7). It also applies a **15%** reduction on ambient to represent operational savings (upgrades, fewer restart storms).

```bash
python3 ambient_cost_proforma.py --total-pods 1000 --total-nodes 100 --pct-l7-traffic 30
```

Optional pricing overrides (defaults are embedded in the script):

```bash
python3 ambient_cost_proforma.py --total-pods 1000 --total-nodes 100 --pct-l7-traffic 30 \
  --cpu-cost-per-vcpu-hour 0.031611 \
  --mem-cost-per-gib-hour 0.004237 \
  --hours-per-month 730
```

`--pct-l7-traffic` accepts `0.3` or `30` (meaning 30%).

## Waypoint examples

See `waypoint-proxy-examples/` for Gateway, HPA, PDB, and example workload labels. Adjust names and namespaces to match your cluster.

## License / disclaimer

Benchmark and cost numbers are **environment-specific**. Treat the pro forma as illustrative unless you align CPU/memory figures, cloud rates, and topology with your own data.
