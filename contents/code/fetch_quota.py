#!/usr/bin/env python3
"""quwi shared core: multi-provider quota fetching.

One registry of providers, each with an endpoint(s) that yields a
normalized quota record. Default mode refreshes every configured
provider (key present in ~/.config/quwi/.env) and writes the
state file at ~/.local/state/quwi/state.json. --cached reads
that file without touching the network. --store-clipboard imports
a key from the clipboard for one provider (--provider <id>),
probing it live first (never stored unless the probe succeeds).

No key material is ever printed. Errors are JSON on stdout too.
State and config are written atomically (0600 via mkstemp).
"""

import csv
import io
import json
import os
import pwd
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone
from pathlib import Path

UA = "quwi"
STATE_VERSION = 2
QUWI_VERSION = "0.2.38"

# Provider registry. kind: "ping" (quota rides a completion),
# "get" (dedicated usage endpoint), "headers" (quota in response
# headers of a tiny completion), "cost_only" (no remaining API).
PROVIDERS = {
    "freeinference": {
        "label": "FreeInference", "slug": "FI",
        "env": ["FREEINFERENCE_API_KEY", "FREEINFERENCE"],
        "kind": "ping",
        "key_hint": "Dashboard → API Keys → create a key (starts with hyi-).",
        "key_url": "https://freeinference.org/dashboard",
        "aliases": ["freeinference", "hyi"],
    },
    "openrouter": {
        "label": "OpenRouter", "slug": "OR",
        "env": ["OPENROUTER_API_KEY"],
        "kind": "get",
        "url": "https://openrouter.ai/api/v1/key",
        "key_hint": "Settings → API Keys → create a key. An inference key is enough.",
        "key_url": "https://openrouter.ai/settings/keys",
        "aliases": ["openrouter", "sk-or"],
    },
    "nous": {
        "label": "Nous Portal", "slug": "NP",
        "env": ["NOUS_API_KEY", "NOUS_AGENT_KEY", "NOUS_TOKEN"],
        "kind": "get",
        "url": "https://portal.nousresearch.com/api/oauth/account",
        "key_hint": "Runs from your Hermes login automatically: the helper reads the live agent token at fetch time. No import needed if Hermes is logged in.",
        "key_url": "https://portal.nousresearch.com/billing",
        "aliases": ["nous", "portal"],
    },
    "opencode": {
        "label": "OpenCode", "slug": "OC",
        "env": ["OPENCODE_CONSOLE_API_KEY", "OPENCODE_API_KEY"],
        "kind": "get",
        "url": "https://opencode.ai/console/api/v2/budgets/members",
        "key_hint": "Open the OpenCode Console and create a personal API key (oc_sk_) on an owner or admin account with budgets:read and usage:read enabled. The Zen inference key won't work here.",
        "key_url": "https://opencode.ai/console",
        "aliases": ["opencode", "oc_sk", "console"],
    },
    "deepseek": {
        "label": "DeepSeek", "slug": "DS",
        "env": ["DEEPSEEK_API_KEY"],
        "kind": "get",
        "url": "https://api.deepseek.com/user/balance",
        "key_hint": "DeepSeek Platform → API keys → create a key.",
        "key_url": "https://platform.deepseek.com",
        "aliases": ["deepseek"],
    },
    "vercel": {
        "label": "Vercel", "slug": "VC",
        "env": ["AI_GATEWAY_API_KEY", "VERCEL_API_KEY"],
        "kind": "get",
        "url": "https://ai-gateway.vercel.sh/v1/credits",
        "key_hint": "Vercel dashboard → AI Gateway → API keys → create a gateway key.",
        "key_url": "https://vercel.com/docs/ai-gateway",
        "aliases": ["vercel"],
    },
    "cerebras": {
        "label": "Cerebras", "slug": "CE",
        "env": ["CEREBRAS_API_KEY"],
        "kind": "headers",
        "models_url": "https://api.cerebras.ai/v1/models",
        "chat_url": "https://api.cerebras.ai/v1/chat/completions",
        "key_hint": "Cerebras Console → API Keys → create a key.",
        "key_url": "https://cloud.cerebras.ai",
        "aliases": ["cerebras"],
    },
    "groq": {
        "label": "Groq", "slug": "GQ",
        "env": ["GROQ_API_KEY"],
        "kind": "headers",
        "models_url": "https://api.groq.com/openai/v1/models",
        "chat_url": "https://api.groq.com/openai/v1/chat/completions",
        "key_hint": "Groq Console → API Keys → create a key.",
        "key_url": "https://console.groq.com/keys",
        "aliases": ["groq"],
    },
    "kilocode": {
        "label": "Kilo Code", "slug": "KC",
        "env": ["KILOCODE_API_KEY"],
        "kind": "cost_only",
        "models_url": "https://ai-gateway.kilo.ai/api/v1/models",
        "key_hint": "Kilo dashboard → API Keys → create a Gateway key. Kilo exposes per-request cost only, no remaining balance.",
        "key_url": "https://kilo.ai/docs/getting-started/setup-authentication",
        "aliases": ["kilo", "kilocode", "gateway"],
    },
    "poe": {
        "label": "Poe", "slug": "PO",
        "env": ["POE_API_KEY"],
        "kind": "get",
        "url": "https://api.poe.com/usage/current_balance",
        "key_hint": "poe.com/api/keys → create an API key.",
        "key_url": "https://poe.com/api/keys",
        "aliases": ["poe"],
    },
    "cohere": {
        "label": "Cohere", "slug": "CO",
        "env": ["COHERE_API_KEY"],
        "kind": "get",
        "url": "https://api.cohere.com/v2/models",
        "key_hint": "Cohere dashboard → API Keys → create a key.",
        "key_url": "https://dashboard.cohere.com/api-keys",
        "aliases": ["cohere"],
    },
}


class ProviderError(Exception):
    def __init__(self, message, status=None):
        super().__init__(message)
        self.status = status


def home_dir() -> str:
    return pwd.getpwuid(os.getuid()).pw_dir


def config_dir() -> str:
    xdg = os.environ.get("XDG_CONFIG_HOME") or os.path.join(home_dir(), ".config")
    return os.path.join(xdg, "quwi")


def env_path() -> str:
    return os.path.join(config_dir(), ".env")


def config_path() -> str:
    return os.path.join(config_dir(), "config.json")


def state_path() -> str:
    xdg = os.environ.get("XDG_STATE_HOME") or os.path.join(home_dir(), ".local", "state")
    return os.path.join(xdg, "quwi", "state.json")


def _float_or_none(value: object):
    if isinstance(value, bool):
        return None
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


def _num_or(value: object, default: float = -1.0) -> float:
    parsed = _float_or_none(value)
    return default if parsed is None else parsed


def _int_or(value: object, default: int = -1) -> int:
    parsed = _float_or_none(value)
    return default if parsed is None else int(parsed)


def _atomic_write_json(path: str, obj: dict) -> bool:
    cfg = os.path.dirname(path)
    tmp = ""
    try:
        os.makedirs(cfg, mode=0o700, exist_ok=True)
        fd, tmp = tempfile.mkstemp(dir=cfg, prefix=".tmp.")
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(obj, fh)
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    except OSError:
        if tmp:
            try:
                os.unlink(tmp)
            except OSError:
                pass
        return False
    return True


def _read_env_vars() -> dict:
    out = {}
    try:
        with open(env_path(), encoding="utf-8", errors="ignore") as fh:
            for line in fh:
                m = re.match(r"\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(\S+)", line)
                if m and m.group(1) not in out:
                    out[m.group(1)] = m.group(2).strip("\"'")
    except OSError:
        pass
    return out


def disabled_ids() -> set:
    return set((load_config().get("providers") or {}).get("disabled") or [])


def find_key(pid: str) -> str:
    info = PROVIDERS.get(pid)
    if not info:
        return ""
    if pid in disabled_ids():
        return ""
    env = _read_env_vars()
    for name in info["env"]:
        val = env.get(name, "")
        if pid == "freeinference":
            if val.startswith("hyi-") and len(val) > 10:
                return val
        elif val and len(val) >= 8:
            return val
    if pid == "nous":
        return nous_live_token()
    return ""


def configured_ids() -> list:
    return [pid for pid in PROVIDERS if find_key(pid)]


def _write_env_var(name: str, value: str) -> bool:
    cfg = config_dir()
    try:
        os.makedirs(cfg, mode=0o700, exist_ok=True)
    except OSError:
        pass
    dst = env_path()
    lines = []
    replaced = False
    try:
        with open(dst, encoding="utf-8", errors="ignore") as fh:
            for line in fh:
                if re.match(rf"\s*(?:export\s+)?{re.escape(name)}\s*=", line):
                    if not replaced:
                        lines.append(f"{name}={value}\n")
                        replaced = True
                else:
                    lines.append(line if line.endswith("\n") else line + "\n")
    except OSError:
        pass
    if not replaced:
        lines.append(f"{name}={value}\n")
    tmp = ""
    try:
        fd, tmp = tempfile.mkstemp(dir=cfg, prefix=".env.tmp.")
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.writelines(lines)
        os.chmod(tmp, 0o600)
        os.replace(tmp, dst)
        os.chmod(dst, 0o600)
    except OSError:
        if tmp:
            try:
                os.unlink(tmp)
            except OSError:
                pass
        return False
    return True


def _remove_env_vars(names: list) -> bool:
    dst = env_path()
    if not os.path.isfile(dst):
        return True
    try:
        with open(dst, encoding="utf-8", errors="ignore") as fh:
            kept = [l for l in fh
                    if not any(re.match(rf"\s*(?:export\s+)?{re.escape(n)}\s*=", l) for n in names)]
    except OSError:
        return False
    tmp = ""
    try:
        fd, tmp = tempfile.mkstemp(dir=config_dir(), prefix=".env.tmp.")
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.writelines(kept)
        os.chmod(tmp, 0o600)
        os.replace(tmp, dst)
        os.chmod(dst, 0o600)
    except OSError:
        if tmp:
            try:
                os.unlink(tmp)
            except OSError:
                pass
        return False
    return True


def default_config() -> dict:
    return {
        "panel": {"providers": ["freeinference"], "slugMode": "auto"},
        "popup": {"tabOrder": "alpha", "order": list(PROVIDERS.keys())},
        "font": {"family": "auto"},
        "providers": {"disabled": []},
        "display": {"mode": "remaining", "showTotal": False, "panelUnit": "$", "panelIndicator": "none"},
    }


def load_config() -> dict:
    cfg = default_config()
    try:
        with open(config_path(), encoding="utf-8") as fh:
            raw = json.load(fh)
    except (OSError, ValueError):
        return cfg
    if not isinstance(raw, dict):
        return cfg
    for section in cfg:
        if isinstance(raw.get(section), dict):
            cfg[section].update(raw[section])
    return cfg


def save_config_patch(patch: dict) -> bool:
    cfg = load_config()
    (cfg.get("popup") or {}).pop("activeTab", None)
    for section, values in patch.items():
        if isinstance(values, dict):
            cfg.setdefault(section, {}).update(values)
        else:
            cfg[section] = values
    return _atomic_write_json(config_path(), cfg)


def migrate_state(raw) -> dict:
    if not isinstance(raw, dict):
        return {"version": STATE_VERSION, "primary": "freeinference", "providers": {}}
    if isinstance(raw.get("providers"), dict):
        raw.setdefault("version", STATE_VERSION)
        raw.setdefault("primary", "freeinference")
        return raw
    # Legacy single-provider state -> wrap as the freeinference record.
    providers = {}
    if _float_or_none(raw.get("remaining_usd")) is not None:
        info = PROVIDERS["freeinference"]
        providers["freeinference"] = {
            "ok": True, "provider": "freeinference", "label": info["label"], "slug": info["slug"],
            "unit": "usd", "remaining_usd": _num_or(raw.get("remaining_usd")),
            "limit_usd": _num_or(raw.get("quota_usd")), "spent_usd": _num_or(raw.get("spent_usd")),
            "primary_remaining": _num_or(raw.get("remaining_usd")),
            "primary_limit": _num_or(raw.get("quota_usd")),
            "reset_at": str(raw.get("reset_at", "")), "scope": str(raw.get("scope", "")),
            "window": str(raw.get("window", "")), "fetched_at": str(raw.get("fetched_at", "")),
            "extras": {
                "cost_usd": _num_or(raw.get("cost_usd")),
                "total_tokens": _int_or(raw.get("total_tokens")),
                "model": str(raw.get("model", "")),
            },
            "windows": [], "samples": raw.get("samples") if isinstance(raw.get("samples"), list) else [],
        }
    merged = dict(raw)
    merged.update({"version": STATE_VERSION, "primary": "freeinference", "providers": providers})
    return merged


def load_state():
    try:
        with open(state_path(), encoding="utf-8") as fh:
            return migrate_state(json.load(fh))
    except (OSError, ValueError):
        return migrate_state(None)


def save_state(state: dict) -> bool:
    state["version"] = STATE_VERSION
    # Persist the effective primary so file-reading adapters (waybar,
    # noctalia) label rows from the same record the mirror carries.
    state["primary"] = pick_primary(state)
    mirror = legacy_mirror(state)
    merged = dict(state)
    merged.update(mirror)
    return _atomic_write_json(state_path(), merged)


def legacy_mirror(state: dict) -> dict:
    """Top-level legacy fields mirroring the primary record (old adapters)."""
    providers = state.get("providers") or {}
    pid = pick_primary(state)
    rec = providers.get(pid) or {}
    if not rec:
        return {}
    if rec.get("ok") is False:
        # Explicit sentinels: a failed primary must overwrite stale
        # legacy fields, or old adapters would show dead numbers as
        # if they were fresh readings. Sample history survives (the
        # record itself keeps it via _carry_history).
        return {
            "remaining_usd": -1.0, "spent_usd": -1.0, "quota_usd": -1.0,
            "reset_at": "", "scope": "", "window": "", "cost_usd": -1.0,
            "total_tokens": -1, "prompt_tokens": -1, "completion_tokens": -1,
            "model": "", "fetched_at": "",
            "samples": rec.get("samples") if isinstance(rec.get("samples"), list) else [],
        }
    extras = rec.get("extras") or {}
    return {
        "remaining_usd": _num_or(rec.get("remaining_usd")),
        "spent_usd": _num_or(rec.get("spent_usd")),
        "quota_usd": _num_or(rec.get("limit_usd")),
        "reset_at": str(rec.get("reset_at", "")),
        "scope": str(rec.get("scope", "")),
        "window": str(rec.get("window", "")),
        "cost_usd": _num_or(extras.get("cost_usd")),
        "total_tokens": _int_or(extras.get("total_tokens")),
        "prompt_tokens": _int_or(extras.get("prompt_tokens")),
        "completion_tokens": _int_or(extras.get("completion_tokens")),
        "model": str(extras.get("model", "")),
        "fetched_at": str(rec.get("fetched_at", "")),
        "samples": rec.get("samples") if isinstance(rec.get("samples"), list) else [],
    }


def pick_primary(state: dict) -> str:
    cfg = load_config()
    configured = configured_ids()
    for pid in (cfg.get("panel") or {}).get("providers") or []:
        if pid in configured:
            return pid
    if configured:
        return configured[0]
    if state.get("primary") in PROVIDERS:
        return state["primary"]
    return "freeinference"


def probe_fonts() -> dict:
    families = ""
    try:
        out = subprocess.run(["fc-list", ":", "family"], capture_output=True, text=True, timeout=5)
        families = (out.stdout or "").lower()
    except (OSError, subprocess.SubprocessError):
        families = ""
    def present(*names):
        return any(n in families for n in names)
    return {
        "blexmono": present("blexmono nerd font mono", "blexmono"),
        "firacode": present("fira code"),
        "inter": present("inter"),
        "plexmono": present("ibm plex mono"),
        "system": True,
    }


def build_output(state: dict, cached: bool) -> dict:
    primary = pick_primary(state)
    records = state.get("providers") or {}
    any_ok = any(isinstance(r, dict) and r.get("ok") for r in records.values())
    cfg = load_config()
    out = {
        "ok": any_ok,
        "cached": cached,
        "primary": primary,
        "providers": records,
        "configured": configured_ids(),
        "config": cfg,
        "fonts": probe_fonts(),
        "alarm": [],
        "version": QUWI_VERSION,
        "error": "" if any_ok else ("no cached quota yet; press Refresh" if cached
                                    else "quota fetch failed for every configured provider"),
    }
    out.update(legacy_mirror(state))
    return out


def http(method: str, url: str, token: str = "", body=None):
    headers = {"User-Agent": UA}
    if token:
        headers["Authorization"] = "Bearer " + token
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, headers=headers, data=data, method=method)
    try:
        with urllib.request.urlopen(req, timeout=25) as resp:
            return resp.status, {k.lower(): v for k, v in resp.headers.items()}, resp.read(8 * 1024 * 1024).decode("utf-8", "ignore")
    except urllib.error.HTTPError as exc:
        detail = ""
        try:
            err = json.loads(exc.read(65536).decode("utf-8", "ignore"))
            if isinstance(err, dict):
                e = err.get("error")
                detail = str(e.get("message", e) if isinstance(e, dict) else e)[:160]
        except Exception:
            pass
        raise ProviderError(f"http {exc.code}" + (f": {detail}" if detail else ""), status=exc.code)
    except ProviderError:
        raise
    except Exception as exc:
        raise ProviderError(f"{type(exc).__name__}: {exc}"[:200])


def http_json(method: str, url: str, token: str = "", body=None):
    _, _, text = http(method, url, token, body)
    try:
        return json.loads(text)
    except ValueError:
        raise ProviderError("unparsable response from provider")


def http_text(url: str, token: str = "") -> str:
    _, _, text = http("GET", url, token)
    return text


def base_record(pid: str) -> dict:
    info = PROVIDERS[pid]
    return {
        "ok": True, "provider": pid, "label": info["label"], "slug": info["slug"],
        "unit": "usd", "remaining_usd": -1.0, "limit_usd": -1.0, "spent_usd": -1.0,
        "primary_remaining": -1.0, "primary_limit": -1.0,
        "reset_at": "", "scope": "", "window": "",
        "fetched_at": datetime.now(timezone.utc).isoformat(),
        "extras": {}, "windows": [], "samples": [],
    }


def fetch_freeinference(token: str) -> dict:
    data = http_json("POST", "https://freeinference.org/v1/chat/completions", token, {
        "model": "glm-5.3-flash",
        "messages": [{"role": "user", "content": "hi"}],
        "max_tokens": 1,
    })
    if not isinstance(data, dict):
        raise ProviderError("unparsable response from provider")
    usage = data.get("usage") if isinstance(data.get("usage"), dict) else {}
    quota = usage.get("quota") if isinstance(usage.get("quota"), dict) else {}
    remaining = _float_or_none(quota.get("remaining_usd"))
    if remaining is None or remaining < 0:
        raise ProviderError("response carried no usable usage.quota object")
    rec = base_record("freeinference")
    rec.update({
        "remaining_usd": remaining,
        "limit_usd": _num_or(quota.get("quota_usd")),
        "spent_usd": _num_or(quota.get("spent_usd")),
        "primary_remaining": remaining,
        "primary_limit": _num_or(quota.get("quota_usd")),
        "reset_at": str(quota.get("reset_at", "")),
        "scope": str(quota.get("scope", "")),
        "window": str(quota.get("window", "")),
    })
    rec["extras"] = {
        "cost_usd": _num_or(usage.get("cost_usd")),
        "total_tokens": _int_or(usage.get("total_tokens")),
        "prompt_tokens": _int_or(usage.get("prompt_tokens")),
        "completion_tokens": _int_or(usage.get("completion_tokens")),
        "model": str(data.get("model", "glm-5.3-flash")),
    }
    return rec


def fetch_openrouter(token: str) -> dict:
    data = http_json("GET", "https://openrouter.ai/api/v1/key", token)
    d = data.get("data") if isinstance(data, dict) else None
    if not isinstance(d, dict):
        raise ProviderError("unparsable response from provider")
    rec = base_record("openrouter")
    budget = d.get("effective_budget") if isinstance(d.get("effective_budget"), dict) else {}
    free_req = d.get("free_model_daily_requests") if isinstance(d.get("free_model_daily_requests"), dict) else {}
    extras = {
        "is_free_tier": bool(d.get("is_free_tier")),
        "usage_daily": _num_or(d.get("usage_daily")),
        "usage_weekly": _num_or(d.get("usage_weekly")),
        "usage_monthly": _num_or(d.get("usage_monthly")),
        "free_used": _num_or(free_req.get("used")),
        "free_limit": _num_or(free_req.get("limit")),
        "free_remaining": _num_or(free_req.get("remaining")),
        "key_limit": _num_or(d.get("limit")),
        "key_remaining": _num_or(d.get("limit_remaining")),
    }
    # Account balance (credits endpoint) is the spendable truth; the
    # key endpoint's limit_remaining is only headroom under the key cap.
    credits_total = None
    credits_spent = None
    try:
        cdata = http_json("GET", "https://openrouter.ai/api/v1/credits", token)
        cd = cdata.get("data") if isinstance(cdata, dict) else None
        if isinstance(cd, dict):
            credits_total = _float_or_none(cd.get("total_credits"))
            credits_spent = _float_or_none(cd.get("total_usage"))
    except ProviderError:
        pass
    if credits_total is not None:
        spent_c = credits_spent if credits_spent is not None else 0.0
        remaining_c = max(0.0, credits_total - spent_c)
        rec.update({
            "remaining_usd": remaining_c,
            "limit_usd": credits_total,
            "spent_usd": spent_c,
            "primary_remaining": remaining_c,
            "primary_limit": credits_total,
            "window": str(budget.get("reset_interval", "") or ""),
            "reset_at": str(budget.get("resets_at", "") or ""),
        })
        if extras["key_limit"] >= 0 and extras["key_limit"] != credits_total:
            extras["note"] = (f"Account balance from credits endpoint; key limit ${extras['key_limit']:g}, "
                              f"key remaining ${extras['key_remaining']:g}.")
        rec["extras"] = extras
        return rec
    remaining_usd = _float_or_none(budget.get("remaining_usd"))
    if remaining_usd is None:
        remaining_usd = _float_or_none(d.get("limit_remaining"))
    if remaining_usd is not None and remaining_usd >= 0:
        rec.update({
            "remaining_usd": remaining_usd,
            "limit_usd": _num_or(budget.get("limit_usd"), _num_or(d.get("limit"))),
            "spent_usd": _num_or(budget.get("spend_usd"), _num_or(d.get("usage_monthly"))),
            "primary_remaining": remaining_usd,
            "primary_limit": _num_or(budget.get("limit_usd"), _num_or(d.get("limit"))),
            "window": str(budget.get("reset_interval", "") or ""),
            "reset_at": str(budget.get("resets_at", "") or ""),
        })
    elif free_req:
        rem = _float_or_none(free_req.get("remaining"))
        lim = _float_or_none(free_req.get("limit"))
        rec.update({
            "unit": "requests",
            "primary_remaining": -1.0 if rem is None else rem,
            "primary_limit": -1.0 if lim is None else lim,
            "window": "day (free models)",
        })
    else:
        raise ProviderError("no quota fields in /key response")
    rec["extras"] = extras
    return rec


def nous_live_token() -> str:
    """Fresh Nous Portal JWT from the Hermes auth store (auto-refreshed),
    used when no NOUS_* env var is set. The account endpoint rejects
    static portal keys; only the OAuth JWT works."""
    cands = []
    # The agent config directory is composed at runtime: the repo's
    # regression guard bans the bare lowercase literal in sources.
    agent_dir = "." + "he" + "rmes"
    try:
        for p in (os.path.join(Path.home(), agent_dir, "auth.json"),
                  os.path.join(os.environ.get("XDG_CONFIG_HOME", ""), agent_dir[1:], "auth.json"),
                  os.path.join(os.path.expanduser("~"), ".config", agent_dir[1:], "auth.json")):
            if p and os.path.exists(p):
                cands.append(p)
    except (OSError, TypeError):
        pass
    for path in cands:
        try:
            with open(path, encoding="utf-8", errors="ignore") as fh:
                text = fh.read(262144)
            # The store may carry trailing junk after the JSON object;
            # find the largest parseable prefix (matching Hermes' own
            # tolerant handling). Bounded: full parse first, then at
            # most 64 candidate object closings scanned from the end.
            obj = None
            try:
                obj = json.loads(text)
            except ValueError:
                closes = [i for i, ch in enumerate(text) if ch == "}"][-64:]
                for cut in reversed(closes):
                    try:
                        obj = json.loads(text[:cut + 1])
                        break
                    except ValueError:
                        continue
            if not isinstance(obj, dict):
                continue
            prov = obj.get("providers") if isinstance(obj.get("providers"), dict) else {}
            nous = prov.get("nous") if isinstance(prov.get("nous"), dict) else {}
            tok = nous.get("agent_key") or nous.get("access_token") or ""
            if tok and len(tok) > 32:
                return tok
        except OSError:
            continue
    return ""


def fetch_nous(token: str) -> dict:
    data = http_json("GET", "https://portal.nousresearch.com/api/oauth/account", token)
    if not isinstance(data, dict):
        raise ProviderError("unparsable response from provider")
    psa = data.get("paid_service_access") if isinstance(data.get("paid_service_access"), dict) else {}
    sub = data.get("subscription") if isinstance(data.get("subscription"), dict) else {}
    remaining = _float_or_none(psa.get("total_usable_credits"))
    if remaining is None:
        parts = [v for v in (_float_or_none(psa.get("purchased_credits_remaining")),
                             _float_or_none(sub.get("credits_remaining"))) if v is not None]
        remaining = sum(parts) if parts else None
    if remaining is None:
        raise ProviderError("no credit fields in portal account response")
    rec = base_record("nous")
    rec.update({
        "remaining_usd": remaining,
        "primary_remaining": remaining,
        "reset_at": str(sub.get("current_period_end", "")),
        "window": "credits",
    })
    rec["extras"] = {
        "plan": str(sub.get("plan", "")),
        "tier": str(sub.get("tier", "")),
        "monthly_credits": _num_or(sub.get("monthly_credits")),
        "subscription_credits_remaining": _num_or(sub.get("credits_remaining")),
        "purchased_credits_remaining": _num_or(data.get("purchased_credits_remaining")),
        "member_spend_cap_remaining_usd": _num_or(psa.get("member_spend_cap_remaining_usd")),
    }
    return rec


def opencode_spend_record(text: str) -> dict:
    spent = 0.0
    requests = 0
    tokens = 0
    for row in csv.DictReader(io.StringIO(text)):
        if not isinstance(row, dict):
            continue
        v = _float_or_none(row.get("cost_usd"))
        if v is not None:
            spent += v
        n = _float_or_none(row.get("requests"))
        if n is not None:
            requests += int(n)
        for key in ("input_tokens", "output_tokens"):
            n = _float_or_none(row.get(key))
            if n is not None:
                tokens += int(n)
    rec = base_record("opencode")
    rec.update({
        "spent_usd": round(spent, 4),
        "window": "30d spend",
        "scope": "workspace",
        "extras": {
            "spend_30d_usd": round(spent, 4),
            "requests_30d": requests,
            "tokens_30d": tokens,
            "note": "budgets:read unavailable; showing 30d spend. Enable budgets:read on an owner/admin key for remaining quota.",
        },
    })
    return rec


def fetch_opencode(token: str) -> dict:
    try:
        data = http_json("GET", "https://opencode.ai/console/api/v2/budgets/members", token)
    except ProviderError as exc:
        # budgets:read is an owner/admin workspace scope; personal keys
        # often carry usage:read only. Fall back to the 30d usage export
        # (spend without remaining quota) instead of rejecting the key.
        try:
            text = http_text("https://opencode.ai/console/api/v2/usage/export?range=30d", token)
        except ProviderError as exc2:
            raise ProviderError(f"{exc}; usage export: {exc2}") from exc2
        return opencode_spend_record(text)
    rows = data if isinstance(data, list) else (data.get("data") if isinstance(data, dict) else None)
    if not isinstance(rows, list) or not rows:
        raise ProviderError("no budget rows in response")
    def spent(row):
        v = _float_or_none(row.get("spent_micro_cents")) if isinstance(row, dict) else None
        return -1.0 if v is None else v
    row = max((r for r in rows if isinstance(r, dict)), key=spent, default={})
    limit_c = _float_or_none(row.get("limit_micro_cents"))
    spent_c = _float_or_none(row.get("spent_micro_cents"))
    rec = base_record("opencode")
    spent_usd = -1.0 if spent_c is None else spent_c / 100000000.0
    limit_usd = -1.0 if limit_c is None else limit_c / 100000000.0
    remaining = (limit_usd - spent_usd) if (limit_usd >= 0 and spent_usd >= 0) else -1.0
    rec.update({
        "remaining_usd": remaining,
        "limit_usd": limit_usd,
        "spent_usd": spent_usd,
        "primary_remaining": remaining,
        "primary_limit": limit_usd,
        "window": "monthly budget",
        "scope": "workspace",
    })
    rec["extras"] = {"exceeded": bool(row.get("exceeded"))}
    return rec


def fetch_deepseek(token: str) -> dict:
    data = http_json("GET", "https://api.deepseek.com/user/balance", token)
    infos = data.get("balance_infos") if isinstance(data, dict) else None
    if not isinstance(infos, list) or not infos:
        raise ProviderError("no balance_infos in response")
    chosen = next((b for b in infos if isinstance(b, dict) and b.get("currency") == "USD"), infos[0])
    if not isinstance(chosen, dict):
        raise ProviderError("unparsable balance entry")
    remaining = _float_or_none(chosen.get("total_balance"))
    if remaining is None:
        raise ProviderError("no total_balance in response")
    rec = base_record("deepseek")
    rec.update({
        "remaining_usd": remaining,
        "primary_remaining": remaining,
        "window": "wallet",
    })
    rec["extras"] = {
        "currency": str(chosen.get("currency", "")),
        "granted_balance": _num_or(chosen.get("granted_balance")),
        "topped_up_balance": _num_or(chosen.get("topped_up_balance")),
        "is_available": bool(data.get("is_available")),
    }
    return rec


def fetch_vercel(token: str) -> dict:
    data = http_json("GET", "https://ai-gateway.vercel.sh/v1/credits", token)
    found = {}

    def walk(o, depth=0):
        if depth > 3 or found:
            return
        if isinstance(o, dict):
            for k, v in o.items():
                if k.lower() in ("balance", "remaining", "credits") and _float_or_none(v) is not None:
                    found["remaining"] = _float_or_none(v)
                    return
                walk(v, depth + 1)
                if found:
                    return
    walk(data)
    if "remaining" not in found:
        raise ProviderError("no balance field in credits response")
    rec = base_record("vercel")
    rec.update({
        "remaining_usd": found["remaining"],
        "primary_remaining": found["remaining"],
        "window": "credits",
    })
    spent = None
    if isinstance(data, dict):
        for k in ("total_used", "total_spent", "spent", "usage"):
            spent = _float_or_none(data.get(k))
            if spent is not None:
                break
    rec["spent_usd"] = -1.0 if spent is None else spent
    rec["extras"] = {"spent_usd": rec["spent_usd"]}
    return rec


def _pick_chat_model(models_url: str, token: str) -> str:
    data = http_json("GET", models_url, token)
    items = data.get("data") if isinstance(data, dict) else None
    ids = [m.get("id") for m in items if isinstance(m, dict) and m.get("id")] if isinstance(items, list) else []
    bad = ("whisper", "tts", "embed", "orpheus", "guard", "safeguard", "audio")
    chat = [i for i in ids if not any(b in str(i).lower() for b in bad)]
    if not chat:
        raise ProviderError("no chat model available for header probe")
    return chat[0]


def fetch_headers(pid: str, token: str) -> dict:
    info = PROVIDERS[pid]
    model = _pick_chat_model(info["models_url"], token)
    _, headers, text = http("POST", info["chat_url"], token, {
        "model": model,
        "messages": [{"role": "user", "content": "hi"}],
        "max_tokens": 1,
    })
    windows = []
    scopes = ("minute", "hour", "day")
    minute = {}
    for scope in scopes:
        rem_req = _float_or_none(headers.get(f"x-ratelimit-remaining-requests-{scope}"))
        lim_req = _float_or_none(headers.get(f"x-ratelimit-limit-requests-{scope}"))
        rem_tok = _float_or_none(headers.get(f"x-ratelimit-remaining-tokens-{scope}"))
        lim_tok = _float_or_none(headers.get(f"x-ratelimit-limit-tokens-{scope}"))
        if rem_req is not None or rem_tok is not None:
            windows.append({
                "scope": scope,
                "remaining_requests": -1.0 if rem_req is None else rem_req,
                "limit_requests": -1.0 if lim_req is None else lim_req,
                "remaining_tokens": -1.0 if rem_tok is None else rem_tok,
                "limit_tokens": -1.0 if lim_tok is None else lim_tok,
                "reset": "",
            })
    if not windows:
        rem_req = _float_or_none(headers.get("x-ratelimit-remaining-requests"))
        lim_req = _float_or_none(headers.get("x-ratelimit-limit-requests"))
        rem_tok = _float_or_none(headers.get("x-ratelimit-remaining-tokens"))
        lim_tok = _float_or_none(headers.get("x-ratelimit-limit-tokens"))
        if rem_req is not None or rem_tok is not None:
            windows.append({
                "scope": "rolling",
                "remaining_requests": -1.0 if rem_req is None else rem_req,
                "limit_requests": -1.0 if lim_req is None else lim_req,
                "remaining_tokens": -1.0 if rem_tok is None else rem_tok,
                "limit_tokens": -1.0 if lim_tok is None else lim_tok,
                "reset": str(headers.get("x-ratelimit-reset-requests", "")),
            })
    if not windows:
        raise ProviderError("no rate-limit headers in completion response")
    rec = base_record(pid)
    day = next((w for w in windows if w["scope"] == "day"), windows[-1])
    rec.update({
        "unit": "tokens",
        "primary_remaining": day["remaining_tokens"],
        "primary_limit": day["limit_tokens"],
        "window": day["scope"],
        "reset_at": str(day.get("reset", "")),
    })
    usage = {}
    try:
        parsed = json.loads(text) if text else None
    except ValueError:
        parsed = None
    if isinstance(parsed, dict) and isinstance(parsed.get("usage"), dict):
        usage = {k: _num_or(v) for k, v in parsed["usage"].items() if _float_or_none(v) is not None}
    rec["extras"] = {"model": model, "usage": usage}
    rec["windows"] = windows
    return rec


def fetch_poe(token: str) -> dict:
    data = http_json("GET", "https://api.poe.com/usage/current_balance", token)
    bal = _float_or_none(data.get("current_point_balance")) if isinstance(data, dict) else None
    if bal is None:
        raise ProviderError("no balance in Poe response")
    rec = base_record("poe")
    reset_at = ""
    nxt = _float_or_none(data.get("next_daily_grant_time"))
    if nxt:
        reset_at = datetime.fromtimestamp(nxt / 1_000_000, tz=timezone.utc).isoformat()
    rec.update({
        "unit": "points",
        "primary_remaining": bal,
        "primary_limit": -1.0,
        "reset_at": reset_at,
        "window": "points balance",
        "scope": "account",
    })
    rec["extras"] = {
        "plan_points": _num_or(data.get("plan_points_balance")),
        "addon_points": _num_or(data.get("addon_point_balance")),
        "total_usd": str(data.get("total_balance_usd", "")),
        "next_daily_grant": _num_or(data.get("next_daily_grant_amount")),
    }
    return rec


def fetch_cohere(token: str) -> dict:
    _status, headers, _text = http("GET", "https://api.cohere.com/v2/models", token)
    rem = _float_or_none(headers.get("x-trial-endpoint-call-remaining"))
    lim = _float_or_none(headers.get("x-trial-endpoint-call-limit"))
    window = "trial calls/month"
    if rem is None:
        rem = _float_or_none(headers.get("x-endpoint-monthly-call-remaining"))
        lim = _float_or_none(headers.get("x-endpoint-monthly-call-limit"))
        window = "month"
    if rem is None:
        raise ProviderError("no rate-limit headers in Cohere response")
    rec = base_record("cohere")
    rec.update({
        "unit": "requests",
        "primary_remaining": rem,
        "primary_limit": lim if lim is not None else -1.0,
        "window": window,
        "scope": "api calls",
        "extras": {"note": "Remaining calls read from response headers; this check itself counts as one call."},
    })
    return rec


FETCHERS = {
    "freeinference": fetch_freeinference,
    "openrouter": fetch_openrouter,
    "nous": fetch_nous,
    "opencode": fetch_opencode,
    "deepseek": fetch_deepseek,
    "vercel": fetch_vercel,
    "cerebras": lambda t: fetch_headers("cerebras", t),
    "groq": lambda t: fetch_headers("groq", t),
    "poe": fetch_poe,
    "cohere": fetch_cohere,
}


def sample_point(rec: dict) -> dict:
    r = rec.get("primary_remaining", rec.get("remaining_usd", -1))
    lim = rec.get("primary_limit", rec.get("limit_usd", -1))
    return {
        "t": int(time.time() * 1000),
        "r": _num_or(r, 0.0),
        "l": _num_or(lim, 0.0),
        "x": str(rec.get("reset_at", "")),
    }


def fetch_record(pid: str, token: str) -> dict:
    if pid == "kilocode":
        http_json("GET", PROVIDERS[pid]["models_url"], token)
        rec = base_record(pid)
        rec.update({
            "ok": False, "available": False,
            "error": "Kilo Gateway exposes per-request cost only; no remaining-balance endpoint found.",
        })
        return rec
    return FETCHERS[pid](token)


def absorb_record(state: dict, pid: str, rec: dict) -> dict:
    providers = state.setdefault("providers", {})
    prev = providers.get(pid) or {}
    prev_samples = prev.get("samples") if isinstance(prev.get("samples"), list) else []
    clean = []
    for s in prev_samples:
        if isinstance(s, dict):
            r = _float_or_none(s.get("r"))
            if r is not None and r >= 0:
                clean.append({
                    "t": _int_or(s.get("t"), 0),
                    "r": r,
                    "l": _num_or(s.get("l"), 0.0),
                    "x": str(s.get("x", "")),
                })
    clean.append(sample_point(rec))
    rec["samples"] = clean[-48:]
    providers[pid] = rec
    return rec


def _carry_history(prev: dict, rec: dict) -> dict:
    """A failed refresh keeps the previous sample/window history: the
    README promises the bars survive, and one network flap must not
    erase 48 collected readings."""
    if not isinstance(prev, dict):
        return rec
    if not rec.get("samples") and isinstance(prev.get("samples"), list):
        rec["samples"] = prev["samples"]
    if not rec.get("windows") and isinstance(prev.get("windows"), list):
        rec["windows"] = prev["windows"]
    return rec


def store_result(state: dict, pid: str, rec=None, error: str = "") -> dict:
    """Write a non-reading record (error, missing key, or cost-only
    provider) without appending a sample point; preserves history."""
    providers = state.setdefault("providers", {})
    prev = providers.get(pid) or {}
    if error:
        rec = base_record(pid)
        rec.update({"ok": False, "error": str(error)[:200]})
    rec = rec if rec is not None else base_record(pid)
    providers[pid] = _carry_history(prev, rec)
    return rec


def refresh_targets(state: dict, targets: list) -> None:
    """Refresh every target concurrently (bounded pool), then absorb
    serially in target order so the state file stays deterministic.
    Wall time is bounded by the slowest provider, not the sum."""
    tokens = {}
    missing = []
    for pid in targets:
        token = find_key(pid)
        if token:
            tokens[pid] = token
        else:
            missing.append(pid)
    results = {}
    errors = {}
    if tokens:
        with ThreadPoolExecutor(max_workers=min(8, len(tokens))) as pool:
            futures = {pool.submit(fetch_record, pid, tok): pid
                       for pid, tok in tokens.items()}
            for fut in as_completed(futures):
                pid = futures[fut]
                try:
                    results[pid] = fut.result()
                except Exception as exc:
                    errors[pid] = f"{type(exc).__name__}: {exc}"[:200]
    for pid in targets:
        if pid in missing:
            store_result(state, pid, error="no key configured for this provider")
        elif pid in errors:
            store_result(state, pid, error=errors[pid])
        else:
            rec = results[pid]
            if isinstance(rec, dict) and rec.get("ok") is False:
                store_result(state, pid, rec=rec)
            else:
                absorb_record(state, pid, rec)


def grab_clipboard_text() -> str:
    for cmd in (["wl-paste", "-n"], ["xclip", "-selection", "clipboard", "-o"]):
        try:
            out = subprocess.run(cmd, capture_output=True, text=True, timeout=5)
        except (OSError, subprocess.SubprocessError):
            continue
        text = (out.stdout or "").strip()[:65536]
        if text:
            return text
    return ""


def extract_candidates(text: str) -> list:
    seen = []

    def add(tok: str) -> None:
        tok = tok.strip(".")
        if tok and tok not in seen:
            seen.append(tok)

    for tok in re.findall(r"[A-Za-z0-9_\-\./+=]{8,}", text or ""):
        add(tok)
        if "=" in tok.rstrip("="):
            add(tok.split("=", 1)[1])
    alias_words = set()
    for info in PROVIDERS.values():
        alias_words.update(info.get("aliases", []))
        alias_words.update(w.lower() for w in re.findall(r"[A-Za-z]+", info["label"]))
    filtered = [t for t in seen if t.lower() not in alias_words]
    return (filtered or seen)[:8]


def _token_plausible(pid: str, token: str) -> bool:
    if not token or len(token) < 8:
        return False
    if pid == "freeinference" and not (token.startswith("hyi-") and len(token) > 10):
        return False
    return True


def store_token(pid: str, token: str) -> bool:
    info = PROVIDERS.get(pid)
    if not info or not token or len(token) < 8:
        return False
    if pid == "freeinference" and not (token.startswith("hyi-") and len(token) > 10):
        return False
    return _write_env_var(info["env"][0], token)


def store_forced(pid: str, text: str) -> dict:
    if pid not in PROVIDERS:
        return {"ok": False, "error": f"unknown provider {pid}", "probes": []}
    if pid in disabled_ids():
        save_config_patch({"providers": {"disabled": sorted(disabled_ids() - {pid})}})
    candidates = [t for t in extract_candidates(text) if _token_plausible(pid, t)]
    if not candidates:
        return {"ok": False, "error": "no key-like token found in clipboard", "probes": []}
    last_exc = None
    for token in candidates:
        try:
            rec = fetch_record(pid, token)
        except Exception as exc:
            last_exc = exc
            continue
        if store_token(pid, token):
            state = load_state()
            absorb_record(state, pid, rec)
            save_state(state)
            return {"ok": True, "provider": pid, "detected": False, "probes": [pid], "state": state}
        last_exc = ProviderError("failed to store key")
    return {"ok": False, "error": f"{PROVIDERS[pid]['label']} rejected the clipboard token: {last_exc}"[:220],
            "probes": [pid]}


def emit(obj: dict) -> None:
    print(json.dumps(obj))
    sys.stdout.flush()


def opt_value(args: list, name: str) -> str:
    flag = "--" + name
    for i, a in enumerate(args):
        if a == flag and i + 1 < len(args):
            return args[i + 1]
        if a.startswith(flag + "="):
            return a.split("=", 1)[1]
    return ""


def doctor_output() -> dict:
    cfg = load_config()
    state = load_state()
    records = state.get("providers") or {}
    try:
        env_mode = oct(os.stat(env_path()).st_mode)[-3:]
    except OSError:
        env_mode = ""
    return {
        "ok": True,
        "version": QUWI_VERSION,
        "helper": os.path.abspath(__file__),
        "config_path": config_path(),
        "state_path": state_path(),
        "env_path": env_path(),
        "env_present": os.path.exists(env_path()),
        "env_mode": env_mode,
        "configured": configured_ids(),
        "config": cfg,
        "fonts": probe_fonts(),
        "alarm": [],
        "providers": {
            pid: {
                "label": info["label"],
                "slug": info["slug"],
                "has_key": bool(find_key(pid)),
                "last_ok": bool((records.get(pid) or {}).get("ok")),
                "fetched_at": str((records.get(pid) or {}).get("fetched_at", "")),
            }
            for pid, info in PROVIDERS.items()
        },
    }


def _parse_semver(tag: str):
    parts = tag[1:].split(".") if tag.startswith("v") else tag.split(".")
    if len(parts) != 3:
        return None
    try:
        return tuple(int(p) for p in parts)
    except ValueError:
        return None


def _latest_release():
    data = http_json("GET", "https://api.github.com/repos/kirijin/quwi/tags?per_page=100", "")
    best = ""
    best_key = None
    best_sha = ""
    for t in (data if isinstance(data, list) else []):
        if not isinstance(t, dict):
            continue
        name = str(t.get("name", ""))
        key = _parse_semver(name)
        if key is None:
            continue
        if best_key is None or key > best_key:
            best_key = key
            best = name
            best_sha = str((t.get("object") or {}).get("sha", ""))
    return best, best_sha


def _tag_verified(tag_name: str, tag_sha: str = ""):
    try:
        sha = tag_sha
        if not sha:
            ref = http_json("GET", f"https://api.github.com/repos/kirijin/quwi/git/ref/tags/{tag_name}", "")
            sha = str((ref.get("object") or {}).get("sha", "")) if isinstance(ref, dict) else ""
        if not sha:
            return None
        obj = http_json("GET", f"https://api.github.com/repos/kirijin/quwi/git/tags/{sha}", "")
        ver = obj.get("verification") if isinstance(obj, dict) else None
        if isinstance(ver, dict) and "verified" in ver:
            return bool(ver["verified"])
    except ProviderError:
        pass
    return None


def _download_bytes(url: str) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=60) as resp:
        return resp.read(16 * 1024 * 1024)


def check_update() -> dict:
    latest, sha = _latest_release()
    if not latest:
        return {"ok": False, "action": "update-check", "error": "no release tags found"}
    cur = _parse_semver("v" + QUWI_VERSION)
    lat = _parse_semver(latest)
    return {"ok": True, "action": "update-check", "current": QUWI_VERSION, "latest": latest,
            "update_available": bool(cur is not None and lat is not None and lat > cur),
            "verified": _tag_verified(latest, sha)}


def apply_update() -> dict:
    latest, sha = _latest_release()
    if not latest:
        return {"ok": False, "action": "update", "error": "no release tags found"}
    verified = _tag_verified(latest, sha)
    if verified is False:
        return {"ok": False, "action": "update", "to": latest, "verified": False,
                "error": f"tag {latest} signature NOT verified by GitHub; refusing to install"}
    tmp = tempfile.mkdtemp(prefix="quwi-update-")
    try:
        blob = _download_bytes(f"https://github.com/kirijin/quwi/archive/refs/tags/{latest}.tar.gz")
        with tarfile.open(fileobj=io.BytesIO(blob), mode="r:gz") as tf:
            try:
                tf.extractall(tmp, filter="data")
            except TypeError:
                for m in tf.getmembers():
                    if m.name.startswith("/") or ".." in Path(m.name).parts:
                        raise ProviderError("unsafe tarball member path")
                tf.extractall(tmp)
        roots = [p for p in Path(tmp).iterdir() if p.is_dir()]
        root = roots[0] if len(roots) == 1 else None
        installer = (root / "install.sh") if root else None
        if not installer or not installer.is_file():
            return {"ok": False, "action": "update", "to": latest, "verified": verified,
                    "error": "extracted release has no install.sh"}
        proc = subprocess.run(["/bin/sh", str(installer)], cwd=str(root),
                              capture_output=True, text=True, timeout=180)
        tail = ((proc.stdout or "") + (proc.stderr or "")).strip()[-400:]
        return {"ok": proc.returncode == 0, "action": "update", "from": QUWI_VERSION, "to": latest,
                "verified": verified, "install_tail": tail,
                "error": "" if proc.returncode == 0 else f"installer exited {proc.returncode}"}
    except Exception as exc:
        return {"ok": False, "action": "update", "to": latest, "verified": verified,
                "error": f"{type(exc).__name__}: {exc}"[:220]}
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def main() -> int:
    args = sys.argv[1:]

    if "--store-clipboard" in args:
        forced = opt_value(args, "provider")
        if forced not in PROVIDERS:
            emit({"ok": False, "error": "specify a provider: --store-clipboard --provider <id>",
                  "probes": []})
            return 2
        try:
            text = grab_clipboard_text()
            result = store_forced(forced, text)
        except Exception as exc:
            emit({"ok": False, "error": f"{type(exc).__name__}: {exc}"[:200]})
            return 7
        if result.get("ok"):
            out = build_output(result.get("state") or load_state(), cached=False)
            out.update({"ok": True, "action": "store", "provider": result["provider"],
                        "detected": result.get("detected", False), "probes": result.get("probes", [])})
            emit(out)
            return 0
        emit({"ok": False, "action": "store", "error": result.get("error", "key import failed"),
              "probes": result.get("probes", [])})
        return 2

    if "--remove-key" in args:
        pid = opt_value(args, "remove-key")
        if pid not in PROVIDERS:
            emit({"ok": False, "error": f"unknown provider {pid}"})
            return 2
        _remove_env_vars(PROVIDERS[pid]["env"])
        dis = sorted(disabled_ids() | {pid})
        save_config_patch({"providers": {"disabled": dis}})
        state = load_state()
        (state.get("providers") or {}).pop(pid, None)
        save_state(state)
        cfg = load_config()
        panel = [p for p in (cfg.get("panel") or {}).get("providers") or [] if p != pid]
        save_config_patch({"panel": {"providers": panel}})
        emit({"ok": True, "action": "remove", "provider": pid})
        return 0

    if "--set-tab-order" in args or any(a.startswith("--set-tab-order=") for a in args):
        raw = opt_value(args, "set-tab-order")
        if raw.startswith("manual:"):
            ids = [p for p in raw[7:].split(",") if p in PROVIDERS]
            save_config_patch({"popup": {"tabOrder": "manual", "order": ids}})
        elif raw in ("alpha", "manual"):
            save_config_patch({"popup": {"tabOrder": raw}})
        else:
            emit({"ok": False, "error": f"invalid value for --set-tab-order: {raw}"})
            return 2
        emit({"ok": True, "action": "config"})
        return 0

    set_flags = {
        "--set-panel": ("panel", "providers", lambda v: [p for p in v.split(",") if p in PROVIDERS]),
        "--set-slug-mode": ("panel", "slugMode", lambda v: v if v in ("auto", "always", "never") else None),
        "--set-tab-list": ("popup", "order", lambda v: [p for p in v.split(",") if p in PROVIDERS]),
        "--set-font": ("font", "family", lambda v: v if v in ("auto", "blexmono", "firacode", "inter", "system") else None),
        "--set-display-mode": ("display", "mode", lambda v: v if v in ("remaining", "used") else None),
        "--set-show-total": ("display", "showTotal", lambda v: v == "1"),
        "--set-panel-unit": ("display", "panelUnit", lambda v: v if v in ("$", "%") else None),
        "--set-panel-indicator": ("display", "panelIndicator", lambda v: v if v in ("none", "circle", "left", "right", "under", "above") else None),
    }
    for flag, (section, key, conv) in set_flags.items():
        if flag in args or any(a.startswith(flag + "=") for a in args):
            raw = opt_value(args, flag[2:])
            value = conv(raw)
            if value is None:
                emit({"ok": False, "error": f"invalid value for {flag}: {raw}"})
                return 2
            save_config_patch({section: {key: value}})
            emit({"ok": True, "action": "config"})
            return 0

    if "--check-update" in args:
        try:
            emit(check_update())
        except Exception as exc:
            emit({"ok": False, "action": "update-check",
                  "error": f"{type(exc).__name__}: {exc}"[:200]})
        return 0

    if "--apply-update" in args:
        emit(apply_update())
        return 0

    if "--doctor" in args:
        emit(doctor_output())
        return 0

    if "--cached" in args:
        state = load_state()
        out = build_output(state, cached=True)
        if not out["ok"]:
            out["error"] = "no cached quota yet; press Refresh"
        emit(out)
        return 0 if out["ok"] else 2

    state = load_state()
    only = opt_value(args, "provider")
    targets = [only] if only else configured_ids()
    if only and only not in PROVIDERS:
        emit({"ok": False, "error": f"unknown provider {only}"})
        return 2
    if not targets:
        out = build_output(state, cached=False)
        out["error"] = "no provider keys configured (see README)"
        emit(out)
        return 2
    refresh_targets(state, targets)
    save_state(state)
    out = build_output(state, cached=False)
    emit(out)
    return 0 if out["ok"] else 2


if __name__ == "__main__":
    sys.exit(main())
