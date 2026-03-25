#!/usr/bin/env python3
"""
Ambient mesh pro forma calculator.

This script compares a traditional sidecar model with an ambient model
using simple infrastructure pricing assumptions.
"""

from __future__ import annotations

import argparse


# Test-data constants supplied by user
SIDECAR_CPU = 0.32
SIDECAR_MEM_MB = 144
WAYPOINT_CPU = 0.37
WAYPOINT_MEM_MB = 68

# Lifecycle dividend: 15% ambient cost reduction for operational savings
LIFECYCLE_DIVIDEND_RATE = 0.15

# Monthly costing assumptions (overridable via CLI)
DEFAULT_CPU_COST_PER_VCPU_HOUR = 0.031611  # USD per vCPU-hour
DEFAULT_MEM_COST_PER_GIB_HOUR = 0.004237   # USD per GiB-hour
DEFAULT_HOURS_PER_MONTH = 730


def mb_to_gib(mb: float) -> float:
    return mb / 1024.0


def monthly_workload_cost(cpu: float, mem_mb: float, cpu_rate: float, mem_rate: float, hours: float) -> float:
    cpu_cost = cpu * cpu_rate * hours
    mem_cost = mb_to_gib(mem_mb) * mem_rate * hours
    return cpu_cost + mem_cost


def fmt_usd(value: float) -> str:
    return f"${value:,.2f}"


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Compare Traditional vs Ambient mesh monthly and annual costs."
    )
    parser.add_argument("--total-pods", type=int, required=True, help="Total number of pods.")
    parser.add_argument("--total-nodes", type=int, required=True, help="Total number of nodes.")
    parser.add_argument(
        "--pct-l7-traffic",
        type=float,
        required=True,
        help="Percentage of pods needing L7/Waypoint (e.g., 35 or 35%%).",
    )
    parser.add_argument(
        "--cpu-cost-per-vcpu-hour",
        type=float,
        default=DEFAULT_CPU_COST_PER_VCPU_HOUR,
        help=f"USD per vCPU-hour (default: {DEFAULT_CPU_COST_PER_VCPU_HOUR}).",
    )
    parser.add_argument(
        "--mem-cost-per-gib-hour",
        type=float,
        default=DEFAULT_MEM_COST_PER_GIB_HOUR,
        help=f"USD per GiB-hour (default: {DEFAULT_MEM_COST_PER_GIB_HOUR}).",
    )
    parser.add_argument(
        "--hours-per-month",
        type=float,
        default=DEFAULT_HOURS_PER_MONTH,
        help=f"Hours used for monthly normalization (default: {DEFAULT_HOURS_PER_MONTH}).",
    )
    args = parser.parse_args()

    if args.total_pods < 0 or args.total_nodes < 0:
        raise ValueError("TOTAL_PODS and TOTAL_NODES must be non-negative.")

    pct = args.pct_l7_traffic
    if pct > 1.0:
        pct = pct / 100.0
    if not 0.0 <= pct <= 1.0:
        raise ValueError("PCT_L7_TRAFFIC must be between 0 and 1 (or 0 to 100).")

    # Per-unit monthly costs
    sidecar_unit_cost = monthly_workload_cost(
        SIDECAR_CPU,
        SIDECAR_MEM_MB,
        args.cpu_cost_per_vcpu_hour,
        args.mem_cost_per_gib_hour,
        args.hours_per_month,
    )
    waypoint_unit_cost = monthly_workload_cost(
        WAYPOINT_CPU,
        WAYPOINT_MEM_MB,
        args.cpu_cost_per_vcpu_hour,
        args.mem_cost_per_gib_hour,
        args.hours_per_month,
    )

    # Assumption: ztunnel per node tracks sidecar resource profile
    ztunnel_unit_cost = sidecar_unit_cost

    # Requested formulas
    # Traditional Cost = TOTAL_PODS * (SIDECAR_CPU + SIDECAR_MEM_COST)
    # Ambient Cost = (TOTAL_NODES * ZTUNNEL_COST) + (TOTAL_PODS * PCT_L7_TRAFFIC * WAYPOINT_COST)
    traditional_monthly = args.total_pods * sidecar_unit_cost
    ambient_monthly_before_dividend = (
        args.total_nodes * ztunnel_unit_cost
        + args.total_pods * pct * waypoint_unit_cost
    )
    lifecycle_dividend = ambient_monthly_before_dividend * LIFECYCLE_DIVIDEND_RATE
    ambient_monthly_after_dividend = ambient_monthly_before_dividend - lifecycle_dividend

    monthly_infra_dividend = traditional_monthly - ambient_monthly_after_dividend
    annual_infrastructure_dividend = monthly_infra_dividend * 12.0

    print()
    print("Ambient vs Traditional Mesh Cost Pro Forma")
    print("=" * 62)
    print(f"{'Input':<36}{'Value':>26}")
    print("-" * 62)
    print(f"{'TOTAL_PODS':<36}{args.total_pods:>26}")
    print(f"{'TOTAL_NODES':<36}{args.total_nodes:>26}")
    print(f"{'PCT_L7_TRAFFIC':<36}{pct * 100:>25.2f}%")
    print(f"{'CPU $/vCPU-hour':<36}{args.cpu_cost_per_vcpu_hour:>26.6f}")
    print(f"{'Mem $/GiB-hour':<36}{args.mem_cost_per_gib_hour:>26.6f}")
    print()
    print(f"{'Model':<36}{'Monthly Cost (USD)':>26}")
    print("-" * 62)
    print(f"{'Traditional (sidecar on every pod)':<36}{fmt_usd(traditional_monthly):>26}")
    print(
        f"{'Ambient (before lifecycle dividend)':<36}{fmt_usd(ambient_monthly_before_dividend):>26}"
    )
    print(f"{'Lifecycle Dividend (15% reduction)':<36}{('-' + fmt_usd(lifecycle_dividend)):>26}")
    print(f"{'Ambient (after lifecycle dividend)':<36}{fmt_usd(ambient_monthly_after_dividend):>26}")
    print("-" * 62)
    print(f"{'Monthly Infrastructure Dividend':<36}{fmt_usd(monthly_infra_dividend):>26}")
    print(f"{'Annual Infrastructure Dividend':<36}{fmt_usd(annual_infrastructure_dividend):>26}")
    print("=" * 62)
    print()


if __name__ == "__main__":
    main()


# python3 ambient_cost_proforma.py --total-pods 33274 --total-nodes 400 --pct-l7-traffic 30