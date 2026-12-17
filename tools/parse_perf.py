#!/usr/bin/env python3
"""Parse QEMU_COCOA_PERF_LOG=1 stderr logs from the cocoa IOSurface patch series.

Recognised lines:
  [perf] cpu=N hv_vcpu_run count=.. mean_us=.. p50_us=.. p95_us=.. p99_us=.. max_us=..
         | bql_wait mean_us=.. p95_us=.. p99_us=.. max_us=..        (one per vCPU per second)
  [perf] cocoa_copy_ns=N w=W h=H coalesced=C                      (IOSurface path, per copy)
  [perf] cocoa_drawRect_ns=N w=W h=H                              (CGImage fallback, per draw)
  [perf] cocoa_teardown coalesced=C                               (once, at shutdown)

Usage: parse_perf.py LOG [LOG ...] [--warmup-windows 1] [--warmup-copies 30] [--json]
"""
import argparse
import json
import re
import sys
from collections import defaultdict

HVF_RE = re.compile(
    r"cpu=(\d+) hv_vcpu_run count=(\d+) mean_us=([\d.]+) p50_us=([\d.]+) "
    r"p95_us=([\d.]+) p99_us=([\d.]+) max_us=([\d.]+) \| bql_wait mean_us=([\d.]+) "
    r"p95_us=([\d.]+) p99_us=([\d.]+) max_us=([\d.]+)")
COPY_RE = re.compile(r"cocoa_copy_ns=(\d+)(?: w=(\d+) h=(\d+))?(?: coalesced=(\d+))?")
DRAW_RE = re.compile(r"cocoa_drawRect_ns=(\d+)")
TEARDOWN_RE = re.compile(r"cocoa_teardown coalesced=(\d+)")


def pct(sorted_vals, p):
    if not sorted_vals:
        return None
    idx = min(len(sorted_vals) - 1, int(len(sorted_vals) * p / 100.0))
    return sorted_vals[idx]


def median(vals):
    vals = sorted(vals)
    return vals[len(vals) // 2] if vals else None


def parse(path, warmup_windows, warmup_copies):
    windows = defaultdict(list)  # cpu -> list of window dicts
    copies, draws = [], []
    coalesced_last = None
    teardown = None
    with open(path, errors="replace") as f:
        for line in f:
            if "[perf]" not in line:
                continue
            m = HVF_RE.search(line)
            if m:
                g = m.groups()
                windows[int(g[0])].append(dict(
                    count=int(g[1]), run_mean=float(g[2]), run_p50=float(g[3]),
                    run_p95=float(g[4]), run_p99=float(g[5]), run_max=float(g[6]),
                    bql_mean=float(g[7]), bql_p95=float(g[8]), bql_p99=float(g[9]),
                    bql_max=float(g[10])))
                continue
            m = TEARDOWN_RE.search(line)
            if m:
                teardown = int(m.group(1))
                continue
            m = COPY_RE.search(line)
            if m:
                copies.append(int(m.group(1)) / 1000.0)
                if m.group(4) is not None:
                    coalesced_last = int(m.group(4))
                continue
            m = DRAW_RE.search(line)
            if m:
                draws.append(int(m.group(1)) / 1000.0)

    res = {"log": path}

    # HVF: drop the first N one-second windows per vCPU (boot / warm-up).
    ss = {cpu: w[warmup_windows:] if len(w) > warmup_windows else w for cpu, w in windows.items()}
    all_w = [w for ws in ss.values() for w in ws]
    if all_w:
        total = sum(w["count"] for w in all_w)
        exits_per_s = sum(sum(w["count"] for w in ws) / len(ws) for ws in ss.values() if ws)
        res["hvf"] = {
            "vcpus": len(ss),
            "windows_per_vcpu": max(len(ws) for ws in ss.values()),
            "exits_per_s": round(exits_per_s),
            "hv_vcpu_run_mean_us": round(sum(w["run_mean"] * w["count"] for w in all_w) / total, 2),
            "hv_vcpu_run_p99_us_median": median([w["run_p99"] for w in all_w]),
            "hv_vcpu_run_max_us": max(w["run_max"] for w in all_w),
            "bql_wait_mean_us": round(sum(w["bql_mean"] * w["count"] for w in all_w) / total, 2),
            "bql_wait_p99_us_median": median([w["bql_p99"] for w in all_w]),
            "bql_wait_p99_us_worst": max(w["bql_p99"] for w in all_w),
            "bql_wait_max_us": max(w["bql_max"] for w in all_w),
        }

    ss_copies = sorted(copies[warmup_copies:] if len(copies) > warmup_copies else copies)
    if ss_copies:
        res["copy"] = {
            "n": len(ss_copies), "total": len(copies),
            "mean_us": round(sum(ss_copies) / len(ss_copies), 2),
            "p50_us": round(pct(ss_copies, 50), 2),
            "p95_us": round(pct(ss_copies, 95), 2),
            "p99_us": round(pct(ss_copies, 99), 2),
            "max_us": round(ss_copies[-1], 2),
        }
    coalesced = teardown if teardown is not None else coalesced_last
    if coalesced is not None:
        denom = len(copies) + coalesced
        res["coalesced"] = {
            "count": coalesced,
            "rate_pct": round(100.0 * coalesced / denom, 2) if denom else 0.0,
            "source": "teardown" if teardown is not None else "last copy line",
        }
    if draws:
        d = sorted(draws)
        res["drawRect_fallback"] = {
            "n": len(d), "mean_us": round(sum(d) / len(d), 2),
            "p95_us": round(pct(d, 95), 2), "p99_us": round(pct(d, 99), 2), "max_us": round(d[-1], 2),
        }
    return res


def fmt(r):
    out = [f"== {r['log']}"]
    h = r.get("hvf")
    if h:
        out.append(f"  HVF     vcpus={h['vcpus']} windows={h['windows_per_vcpu']}s  exits/s={h['exits_per_s']}")
        out.append(f"  hv_vcpu_run  mean={h['hv_vcpu_run_mean_us']}us  p99(med)={h['hv_vcpu_run_p99_us_median']}us"
                   f"  max={h['hv_vcpu_run_max_us']}us")
        out.append(f"  bql_wait     mean={h['bql_wait_mean_us']}us  p99(med)={h['bql_wait_p99_us_median']}us"
                   f"  p99(worst)={h['bql_wait_p99_us_worst']}us  max={h['bql_wait_max_us']}us")
    else:
        out.append("  HVF     (no hv_vcpu_run lines)")
    c = r.get("copy")
    if c:
        out.append(f"  copy    n={c['n']}/{c['total']}  mean={c['mean_us']}us  p50={c['p50_us']}us"
                   f"  p95={c['p95_us']}us  p99={c['p99_us']}us  max={c['max_us']}us")
    else:
        out.append("  copy    (no cocoa_copy_ns lines — IOSurface path not active?)")
    co = r.get("coalesced")
    if co:
        out.append(f"  coalesced    count={co['count']}  rate={co['rate_pct']}%  ({co['source']})")
    d = r.get("drawRect_fallback")
    if d:
        out.append(f"  drawRect(fallback) n={d['n']}  mean={d['mean_us']}us  p95={d['p95_us']}us"
                   f"  p99={d['p99_us']}us  max={d['max_us']}us")
    return "\n".join(out)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("logs", nargs="+")
    ap.add_argument("--warmup-windows", type=int, default=1, help="1s HVF windows to drop per vCPU (default 1)")
    ap.add_argument("--warmup-copies", type=int, default=30, help="initial copies to drop (default 30)")
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args()
    results = [parse(p, a.warmup_windows, a.warmup_copies) for p in a.logs]
    if a.json:
        json.dump(results if len(results) > 1 else results[0], sys.stdout, indent=2)
        print()
    else:
        print("\n\n".join(fmt(r) for r in results))


if __name__ == "__main__":
    main()
