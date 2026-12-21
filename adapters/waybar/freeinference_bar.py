#!/usr/bin/env python3
"""Waybar custom-module backend for quwi.

Reads the shared core state file (written on every manual
refresh) and prints one Waybar JSON line. Never touches the
network: refreshing is triggered from Waybar's on-click,
which runs the core helper directly and signals Waybar.

Installed next to fetch_quota.py by install.sh; in a repo
checkout it falls back to contents/code/fetch_quota.py.
"""

import importlib.util
import json
import os
import sys
from datetime import datetime, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
CANDIDATES = [
    os.path.join(HERE, "fetch_quota.py"),
    os.path.join(HERE, "..", "..", "contents", "code", "fetch_quota.py"),
]


def load_core():
    for path in CANDIDATES:
        if os.path.isfile(path):
            spec = importlib.util.spec_from_file_location("fqcore", path)
            if spec is None or spec.loader is None:
                continue
            mod = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(mod)
            return mod
    return None


def fmt_money(v, digits=4):
    try:
        f = float(v)
    except (TypeError, ValueError):
        return "--"
    return "$" + f"{f:.{digits}f}" if f >= 0 else "--"


def countdown(st, now):
    try:
        reset = datetime.fromisoformat(str(st.get("reset_at", "")).replace("Z", "+00:00"))
    except ValueError:
        return "--"
    if reset.tzinfo is None:
        reset = reset.replace(tzinfo=timezone.utc)
    diff = (reset - now).total_seconds()
    if diff <= 0:
        return "now"
    total = int(diff)
    return f"{total // 3600}h {(total % 3600) // 60}m {total % 60:02d}s"


def sparkline(samples, limit):
    levels = " ▁▂▃▄▅▆▇█"
    out = []
    for s in samples or []:
        try:
            r = float(s.get("r"))
            lim = float(s.get("l") or limit or 0)
        except (TypeError, ValueError, AttributeError):
            continue
        if lim <= 0:
            continue
        f = min(1.0, max(0.0, r / lim))
        out.append(levels[int(round(f * (len(levels) - 1)))])
    return "".join(out)


def main() -> int:
    core = load_core()
    state = core.load_state() if core else None
    if not state:
        print(json.dumps({
            "text": "$--",
            "tooltip": "quwi quota\nNo cached data yet.\nClick the module to refresh.",
            "class": "unknown",
            "escape": True,
        }))
        return 0

    remaining = float(state.get("remaining_usd", -1))
    spent = float(state.get("spent_usd", -1))
    limit = float(state.get("quota_usd", -1))
    providers = state.get("providers") or {}
    primary = state.get("primary") or ""
    rec = providers.get(primary) if isinstance(providers, dict) else None
    label = (rec or {}).get("label") if isinstance(rec, dict) else None
    label = str(label) if label else "quwi"
    frac = min(1.0, max(0.0, remaining / limit)) if limit > 0 and remaining >= 0 else -1.0
    cls = "unknown" if frac < 0 else ("crit" if frac < 0.20 else ("warn" if frac < 0.50 else "ok"))
    now = datetime.now(timezone.utc)
    lines = [
        f"{label} quota",
        f"Remaining: {fmt_money(remaining, 4)} ({frac * 100:.2f}% left)" if frac >= 0 else "Remaining: --",
        f"Limit: {fmt_money(limit, 2)}",
        f"Spent: {fmt_money(spent, 4)}",
        f"Scope / window: {state.get('scope', '?')} / {state.get('window', '?')}",
        f"Resets at: {state.get('reset_at', '--')}",
        f"Reset in: {countdown(state, now)}",
        f"Probe ping cost: ${float(state.get('cost_usd', -1)):.6f}" if float(state.get("cost_usd", -1)) >= 0 else "Probe ping cost: --",
        f"Probe ping tokens: {int(state.get('total_tokens', -1))}" if int(state.get("total_tokens", -1)) >= 0 else "Probe ping tokens: --",
        f"Checked: {state.get('fetched_at', '--')}",
    ]
    spark = sparkline(state.get("samples"), limit)
    if spark:
        lines.append(f"History: {spark}")
    print(json.dumps({
        "text": f"${remaining:.2f}" if remaining >= 0 else "$--",
        "tooltip": "\n".join(lines),
        "class": cls,
        "escape": True,
    }))
    return 0


if __name__ == "__main__":
    sys.exit(main())
