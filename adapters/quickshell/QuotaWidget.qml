import Quickshell
import Quickshell.Io
import QtQuick
import QtQuick.Layouts

// quwi — Quota Widget for Quickshell, parity port of the KDE plasmoid.
// Standalone profile: run with `quickshell -c quwi`.
// To embed in an existing shell config, instantiate QuotaWidget
// inside your bar layout instead of using shell.qml's PanelWindow.
//
// Data comes from the shared core helper installed at
// ~/.local/share/quwi/fetch_quota.py:
//   --cached           read shared state file, no network (startup/resync)
//   (no args)          manual refresh of configured providers
//   --store-clipboard  import API key from clipboard (wl-paste/xclip)
//   --set-* / --remove-key <id>   configuration changes from Settings
//
// Manual refresh only: the Refresh button (and a successful key
// import, which absorbs its probe) are the only network triggers.
// Tab switching is local UI state and never calls the helper.

Item {
    id: root

    // ---- shared state (mirrors the plasmoid's main.qml) ----
    property var providers: ({})
    property var configured: []
    property var config: ({})
    property bool loading: false
    property string errorText: ""
    property var updateInfo: ({})

    readonly property string panelIndicator: (config.display && config.display.panelIndicator) || "none"

    // ---- theme following (Omarchy colors.toml, else pywal, else defaults) ----
    readonly property string homeDir: Quickshell.env("HOME") || ""
    property color colBg: "#24242e"
    property color colText: "white"
    property color colDim: "#b8b8c8"
    property color colTrack: "#444454"
    property color colRed: "#d64541"
    property color colAmber: "#d99a26"
    property color colGreen: "#3da35d"
    property color colAccent: "#8ab4f8"

    function mixHex(a, b, t) {
        function chan(c, i) { return parseInt(String(c).substr(i, 2), 16); }
        function hx(v) { var s = Math.round(v).toString(16); return s.length < 2 ? "0" + s : s; }
        return "#" + hx(chan(a, 1) + (chan(b, 1) - chan(a, 1)) * t)
            + hx(chan(a, 3) + (chan(b, 3) - chan(a, 3)) * t)
            + hx(chan(a, 5) + (chan(b, 5) - chan(a, 5)) * t);
    }

    function themeVal(map, key) {
        var v = map[key];
        return (typeof v === "string" && /^#[0-9a-fA-F]{6}$/.test(v)) ? v.toLowerCase() : "";
    }

    function applyThemeMap(m) {
        var bg = themeVal(m, "background");
        var fg = themeVal(m, "foreground");
        var red = themeVal(m, "red") || themeVal(m, "color1");
        var green = themeVal(m, "green") || themeVal(m, "color2");
        var yellow = themeVal(m, "yellow") || themeVal(m, "color3");
        var orange = themeVal(m, "orange") || yellow || red;
        var accent = themeVal(m, "accent");
        var any = false;
        if (bg) { colBg = bg; any = true; }
        if (fg) { colText = fg; any = true; }
        if (bg && fg) {
            colDim = mixHex(fg, bg, 0.5);
            colTrack = mixHex(bg, colDim, 0.5);
        }
        if (red) { colRed = red; any = true; }
        if (green) { colGreen = green; any = true; }
        if (orange) { colAmber = orange; any = true; }
        if (accent) { colAccent = accent; any = true; }
        return any;
    }

    function applyThemeText(text) {
        var map = {};
        var re = /([A-Za-z_][\w]*)\s*=\s*"?#?([0-9a-fA-F]{6})"?/g;
        var mm;
        while ((mm = re.exec(String(text))) !== null) {
            map[mm[1]] = "#" + mm[2];
        }
        return applyThemeMap(map);
    }

    function applyPywalText(text) {
        try {
            var d = JSON.parse(String(text));
            var sp = d.special || {};
            var cols = d.colors || {};
            return applyThemeMap({ "background": sp.background, "foreground": sp.foreground,
                "color1": cols.color1, "color2": cols.color2, "color3": cols.color3 });
        } catch (e) {
            return false;
        }
    }

    FileView {
        id: themeOmarchyState
        path: (Quickshell.env("XDG_STATE_HOME") || homeDir + "/.local/state")
            + "/omarchy/current/theme/colors.toml"
        blockLoading: true
    }

    FileView {
        id: themeOmarchyConfig
        path: (Quickshell.env("XDG_CONFIG_HOME") || homeDir + "/.config")
            + "/omarchy/current/theme/colors.toml"
        blockLoading: true
    }

    FileView {
        id: themePywal
        path: (Quickshell.env("XDG_CACHE_HOME") || homeDir + "/.cache") + "/wal/colors.json"
        blockLoading: true
    }
    property real nowMs: Date.now()
    property string pendingKind: ""

    readonly property string helperPath: (Quickshell.env("HOME") || "") + "/.local/share/quwi/fetch_quota.py"

    readonly property string numericFont: {
        var p = (config.font && config.font.family) || "auto";
        if (p === "blexmono") return "BlexMono Nerd Font Mono";
        if (p === "firacode") return "Fira Code";
        if (p === "inter") return "Inter";
        if (p === "system") return "monospace";
        return "Inter,BlexMono Nerd Font Mono,Fira Code,monospace";
    }

    readonly property var registry: [
        { "id": "freeinference", "label": "FreeInference", "slug": "FI",
          "hint": "Dashboard → API Keys → create a key (starts with hyi-).",
          "url": "https://freeinference.org/dashboard" },
        { "id": "openrouter", "label": "OpenRouter", "slug": "OR",
          "hint": "Settings → API Keys → create a key. An inference key is enough.",
          "url": "https://openrouter.ai/settings/keys" },
        { "id": "nous", "label": "Nous Portal", "slug": "NP",
          "hint": "Runs from your Hermes login automatically: the helper reads the live agent token at fetch time. No import needed if Hermes is logged in.",
          "url": "https://portal.nousresearch.com/billing" },
        { "id": "opencode", "label": "OpenCode", "slug": "OC",
          "hint": "Open the OpenCode Console and create a personal API key (oc_sk_) on an owner or admin account with budgets:read and usage:read enabled. The Zen inference key won't work here.",
          "url": "https://opencode.ai/console" },
        { "id": "deepseek", "label": "DeepSeek", "slug": "DS",
          "hint": "DeepSeek Platform → API keys → create a key.",
          "url": "https://platform.deepseek.com" },
        { "id": "vercel", "label": "Vercel", "slug": "VC",
          "hint": "Vercel dashboard → AI Gateway → API keys → create a gateway key.",
          "url": "https://vercel.com/docs/ai-gateway" },
        { "id": "cerebras", "label": "Cerebras", "slug": "CE",
          "hint": "Cerebras Console → API Keys → create a key.",
          "url": "https://cloud.cerebras.ai" },
        { "id": "groq", "label": "Groq", "slug": "GQ",
          "hint": "Groq Console → API Keys → create a key.",
          "url": "https://console.groq.com/keys" },
        { "id": "kilocode", "label": "Kilo Code", "slug": "KC",
          "hint": "Kilo dashboard → API Keys → create a Gateway key. Kilo shows per-request cost only.",
          "url": "https://kilo.ai/docs/getting-started/setup-authentication" },
        { "id": "poe", "label": "Poe", "slug": "PO",
          "hint": "poe.com/api/keys → create an API key.",
          "url": "https://poe.com/api/keys" },
        { "id": "cohere", "label": "Cohere", "slug": "CO",
          "hint": "Cohere dashboard → API Keys → create a key.",
          "url": "https://dashboard.cohere.com/api-keys" }
    ]

    function meta(id) {
        for (var i = 0; i < registry.length; i++) {
            if (registry[i].id === id) return registry[i];
        }
        return null;
    }

    function labelOf(id) {
        var m = meta(id);
        return m ? m.label : id;
    }

    function sortAlpha(ids) {
        return ids.slice().sort(function (a, b) {
            return labelOf(a).localeCompare(labelOf(b));
        });
    }

    readonly property var tabIds: {
        var base = configured.filter(function (id) { return meta(id) !== null; });
        var mode = (config.popup && config.popup.tabOrder) || "alpha";
        if (mode === "manual") {
            var order = ((config.popup.order) || []).filter(function (id) {
                return base.indexOf(id) >= 0;
            });
            var rest = sortAlpha(base.filter(function (id) { return order.indexOf(id) < 0; }));
            return order.concat(rest);
        }
        return sortAlpha(base);
    }
    property string currentTab: ""
    property string tabBeforeSettings: ""

    function ensureTab() {
        if (currentTab === "settings") {
            return;
        }
        if (tabIds.indexOf(currentTab) < 0) {
            currentTab = tabIds.length ? tabIds[0] : "settings";
        }
    }

    onTabIdsChanged: ensureTab()

    readonly property var currentRecord: providers[currentTab] || null
    readonly property string currentReset: currentRecord && currentRecord.reset_at
        ? String(currentRecord.reset_at) : ""

    function fracOf(rec) {
        if (!rec || rec.ok === false) return -1;
        var rem = Number(rec.primary_remaining);
        var lim = Number(rec.primary_limit);
        if (!isFinite(rem) || !isFinite(lim) || lim <= 0 || rem < 0) return -1;
        return Math.min(1, Math.max(0, rem / lim));
    }

    function accentFor(f) {
        return f < 0 ? "#808080" : (f < 0.20 ? root.colRed : (f < 0.50 ? root.colAmber : root.colGreen));
    }

    function compactNum(v) {
        if (!isFinite(Number(v)) || Number(v) < 0) return "--";
        var n = Number(v);
        if (n >= 1000000) return Math.round(n / 1000000) + "M";
        if (n >= 1000) {
            var k = Math.round(n / 1000);
            return k >= 1000 ? "1M" : k + "K";
        }
        return String(Math.round(n));
    }

    function fmtMoney(v, digits) {
        return (isFinite(Number(v)) && Number(v) >= 0)
            ? "$" + Number(v).toFixed(digits === undefined ? 2 : digits) : "--";
    }

    function countFmt(v) {
        return (isFinite(Number(v)) && Number(v) >= 0) ? Number(v).toLocaleString() : "--";
    }

    function displayMode() {
        return (config.display && config.display.mode) || "remaining";
    }

    function showTotal() {
        return !!(config.display && config.display.showTotal);
    }

    function spentText(rec) {
        if (!rec || rec.ok === false) return "$--";
        if (rec.unit === "points") return "--";
        if (rec.unit === "requests" || rec.unit === "tokens") {
            var used = (Number(rec.primary_limit) >= 0 && Number(rec.primary_remaining) >= 0)
                ? Number(rec.primary_limit) - Number(rec.primary_remaining) : -1;
            if (used < 0) return "$--";
            return rec.unit === "requests" ? "Ɍ" + compactNum(used) : "Ŧ" + compactNum(used);
        }
        return fmtMoney(rec.spent_usd, 4);
    }

    function totalText(rec) {
        if (!rec) return "";
        if (rec.unit === "requests") return Number(rec.primary_limit) >= 0 ? countFmt(rec.primary_limit) + " req" : "";
        if (rec.unit === "tokens") return Number(rec.primary_limit) >= 0 ? countFmt(rec.primary_limit) : "";
        return Number(rec.limit_usd) >= 0 ? fmtMoney(rec.limit_usd, 2) : "";
    }

    function amountBig(rec) {
        if (!rec || rec.ok === false) return "$--";
        var base;
        if (displayMode() === "used") {
            base = spentText(rec);
        } else if (rec.unit === "requests") {
            base = "Ɍ" + compactNum(rec.primary_remaining);
        } else if (rec.unit === "tokens") {
            base = "Ŧ" + compactNum(rec.primary_remaining);
        } else if (rec.unit === "points") {
            base = "Ᵽ" + compactNum(rec.primary_remaining);
        } else {
            base = fmtMoney(rec.remaining_usd, 4);
        }
        if (base !== "$--" && showTotal()) {
            var tot = totalText(rec);
            if (tot) base += " / " + tot;
        }
        return base;
    }

    function percentText(rec) {
        var f = fracOf(rec);
        if (f < 0) return "";
        return displayMode() === "used"
            ? ((1 - f) * 100).toFixed(2) + "% used"
            : (f * 100).toFixed(2) + "% left";
    }

    function quotaLine(id) {
        var rec = providers[id] || null;
        if (!rec) return "$--";
        if (rec.ok === false) return "unavailable";
        if (rec.unit === "tokens" || rec.unit === "points" || rec.unit === "requests") {
            var base = rec.unit === "tokens" ? "Ŧ" + compactNum(rec.primary_remaining)
                : rec.unit === "points" ? "Ᵽ" + compactNum(rec.primary_remaining)
                : "Ɍ" + compactNum(rec.primary_remaining);
            var pf = fracOf(rec);
            return pf >= 0 ? base + " · " + Math.floor(pf * 100) + "%" : base;
        }
        var amt = Number(rec.remaining_usd);
        if (!isFinite(amt) || amt < 0) return "$--";
        var base = "$" + Math.floor(amt);
        var f = fracOf(rec);
        return f >= 0 ? base + " · " + Math.floor(f * 100) + "%" : base;
    }

    function fmtClock(iso, fmt) {
        var d = new Date(iso);
        return (iso && !isNaN(d.getTime())) ? Qt.formatDateTime(d, fmt) : "--";
    }

    function countdownFor(rec) {
        if (!rec || !rec.reset_at) return "--";
        var d = new Date(rec.reset_at);
        if (isNaN(d.getTime())) return "--";
        var diffMs = d.getTime() - nowMs;
        if (diffMs <= 0) return "now";
        var totalSec = Math.floor(diffMs / 1000);
        var h = Math.floor(totalSec / 3600);
        var m = Math.floor((totalSec % 3600) / 60);
        var s = totalSec % 60;
        return h + "h " + m + "m " + (s < 10 ? "0" : "") + s + "s";
    }

    function updateStatusText() {
        var u = updateInfo || {};
        if (u.action === "update-check") {
            if (!u.ok) return u.error ? String(u.error) : "Update check failed";
            if (u.update_available) {
                return "Version " + String(u.latest) + " available (current " + String(u.current || "") + ")"
                    + (u.verified === true ? " — signature verified" : u.verified === false ? " — signature NOT verified" : "");
            }
            return "Up to date (" + String(u.current || "") + ")";
        }
        if (u.action === "update") {
            if (!u.ok) return u.error ? String(u.error) : "Update failed";
            return "Updated to " + String(u.to || u.latest || "") + " — restart shell to apply";
        }
        return "";
    }

    function notesFor(rec) {
        if (!rec) return [];
        var ex = rec.extras || {};
        var out = [];
        if (ex.note) out.push(String(ex.note));
        return out;
    }

    function fmtAmount(rec, v) {
        if (!rec) return "--";
        if (rec.unit === "requests") return "Ɍ" + compactNum(v);
        if (rec.unit === "tokens") return "Ŧ" + compactNum(v);
        if (rec.unit === "points") return "Ᵽ" + compactNum(v);
        return fmtMoney(v, 2);
    }

    function paceText(rec) {
        if (!rec || rec.ok === false || !rec.samples || rec.samples.length < 2) return "";
        var reset = rec.reset_at ? String(rec.reset_at) : "";
        var win = rec.samples.filter(function (s) {
            if (!s || !isFinite(Number(s.t)) || !isFinite(Number(s.r)) || Number(s.r) < 0) return false;
            return !reset || String(s.x || "") === reset;
        });
        if (win.length < 2) return "";
        var first = win[0];
        var last = win[win.length - 1];
        var span = Number(last.t) - Number(first.t);
        var spent = Number(first.r) - Number(last.r);
        if (!(span >= 60000) || !(spent > 0)) return "";
        var rem = Number(rec.primary_remaining);
        if (!isFinite(rem) || rem < 0) return "";
        var rate = spent / span;
        var depleteAt = Number(last.t) + rem / rate;
        var resetMs = reset ? new Date(reset).getTime() : NaN;
        if (isFinite(resetMs) && Number(last.t) < resetMs && depleteAt > resetMs) {
            var finish = rem - rate * (resetMs - Number(last.t));
            return "finishes with " + fmtAmount(rec, finish);
        }
        return "runs out ~" + Qt.formatDateTime(new Date(depleteAt), "HH:mm");
    }

    function buildRows(rec) {
        if (!rec) return [];
        var rows = [];
        var unit = rec.unit || "usd";
        if (unit === "usd") {
            if (Number(rec.limit_usd) >= 0) rows.push(["Limit", fmtMoney(rec.limit_usd, 2)]);
            if (Number(rec.spent_usd) >= 0) rows.push(["Spent", fmtMoney(rec.spent_usd, 4)]);
            rows.push(["Remaining", fmtMoney(rec.remaining_usd, 4)]);
        } else if (unit === "requests") {
            rows.push(["Remaining requests", countFmt(rec.primary_remaining) + " requests"]);
            if (Number(rec.primary_limit) >= 0) rows.push(["Limit requests", countFmt(rec.primary_limit) + " requests"]);
            var exr = rec.extras || {};
            if (Number(exr.free_used) >= 0) rows.push(["Used today", countFmt(exr.free_used) + " requests"]);
        } else if (unit === "tokens") {
            rows.push(["Remaining tokens", countFmt(rec.primary_remaining) + " tokens"]);
            if (Number(rec.primary_limit) >= 0) rows.push(["Limit tokens", countFmt(rec.primary_limit) + " tokens"]);
        } else if (unit === "points") {
            rows.push(["Remaining points", countFmt(rec.primary_remaining) + " points"]);
            if (Number(rec.primary_limit) >= 0) rows.push(["Limit points", countFmt(rec.primary_limit) + " points"]);
        }
        if (rec.scope || rec.window) {
            rows.push(["Scope / window", (rec.scope || "?") + " / " + (rec.window || "?")]);
        }
        if (rec.reset_at) {
            var rd = new Date(rec.reset_at);
            rows.push(["Resets at", isNaN(rd.getTime()) ? "--" : Qt.formatDateTime(rd, "yyyy-MM-dd HH:mm")]);
            rows.push(["Reset in", countdownFor(rec)]);
        }
        var ex = rec.extras || {};
        if (Number(ex.cost_usd) >= 0) rows.push(["Probe ping cost", "$" + Number(ex.cost_usd).toFixed(6)]);
        if (Number(ex.total_tokens) >= 0) rows.push(["Probe ping tokens", countFmt(ex.total_tokens)]);
        if (ex.currency) rows.push(["Currency", String(ex.currency)]);
        if (ex.plan) rows.push(["Plan", String(ex.plan)]);
        if (ex.exceeded === true) rows.push(["Budget exceeded", "yes"]);
        return rows;
    }

    function sampleFraction(s, rec) {
        var lim = (s && Number(s.l) > 0) ? Number(s.l) : (rec ? Number(rec.primary_limit) : 0);
        if (!s || !isFinite(Number(s.r)) || !(lim > 0)) return 0;
        return Math.max(0, Math.min(1, Number(s.r) / lim));
    }

    // ---- panel tokens (bar text) ----
    readonly property var panelProviderIds: {
        var list = (config.panel && config.panel.providers && config.panel.providers.length)
            ? config.panel.providers : ["freeinference"];
        if (configured.length === 0) {
            return list;
        }
        var filtered = list.filter(function (id) { return configured.indexOf(id) >= 0; });
        return filtered.length ? filtered : configured.slice(0, 1);
    }

    function panelUnit() {
        return (config.display && config.display.panelUnit) || "$";
    }

    function slimMoney(v) {
        var s = "$" + Number(v).toFixed(2);
        return s.slice(-3) === ".00" ? s.slice(0, -3) : s;
    }

    function widestText(rec) {
        if (!rec || rec.ok === false) return "$--";
        if (panelUnit() === "%") {
            var lim2 = Number(rec.primary_limit), rem2 = Number(rec.primary_remaining);
            if (isFinite(lim2) && isFinite(rem2) && lim2 > 0 && rem2 >= 0) return "100%";
        }
        if (rec.unit === "requests") {
            var wr = Math.max(Number(rec.primary_limit) || 0, Number(rec.primary_remaining) || 0);
            return wr > 0 ? "Ɍ" + compactNum(wr) : "$--";
        }
        if (rec.unit === "points") {
            var wp = Math.max(Number(rec.primary_limit) || 0, Number(rec.primary_remaining) || 0);
            return wp > 0 ? "Ᵽ" + compactNum(wp) : "$--";
        }
        if (rec.unit === "tokens") {
            var wt = Math.max(Number(rec.primary_limit) || 0, Number(rec.primary_remaining) || 0);
            return wt > 0 ? "Ŧ" + compactNum(wt) : "$--";
        }
        var wu = Math.max(Number(rec.limit_usd) || 0, Number(rec.remaining_usd) || 0);
        return wu > 0 ? "$" + wu.toFixed(2) : "$--";
    }

    function amountText(rec) {
        if (!rec || rec.ok === false) return "$--";
        if (panelUnit() === "%") {
            var lim = Number(rec.primary_limit), rem = Number(rec.primary_remaining);
            if (isFinite(lim) && isFinite(rem) && lim > 0 && rem >= 0) {
                return Math.floor(Math.min(1, rem / lim) * 100) + "%";
            }
        }
        if (rec.unit === "requests") {
            return isFinite(Number(rec.primary_remaining)) && Number(rec.primary_remaining) >= 0
                ? "Ɍ" + compactNum(rec.primary_remaining) : "$--";
        }
        if (rec.unit === "points") {
            return isFinite(Number(rec.primary_remaining)) && Number(rec.primary_remaining) >= 0
                ? "Ᵽ" + compactNum(rec.primary_remaining) : "$--";
        }
        if (rec.unit === "tokens") {
            return isFinite(Number(rec.primary_remaining)) && Number(rec.primary_remaining) >= 0
                ? "Ŧ" + compactNum(rec.primary_remaining) : "$--";
        }
        return isFinite(Number(rec.remaining_usd)) && Number(rec.remaining_usd) >= 0
            ? slimMoney(rec.remaining_usd) : "$--";
    }

    function buildPanelTokens() {
        var ids = panelProviderIds;
        var mode = (config.panel && config.panel.slugMode) || "auto";
        var showSlug = mode === "always" || (mode === "auto" && ids.length > 1);
        return ids.map(function (id) {
            var m = meta(id);
            return {
                "id": id,
                "slugText": showSlug ? (m ? m.slug : id) : "",
                "amountText": amountText(providers[id] || null),
                "widestText": widestText(providers[id] || null),
                "frac": fracOf(providers[id] || null),
                "dim": !((providers[id] || null) && providers[id].ok !== false)
            };
        });
    }

    readonly property var panelTokens: buildPanelTokens()

    // ---- settings helpers ----
    function panelTicked(id) {
        var list = (config.panel && config.panel.providers) || [];
        return list.indexOf(id) >= 0;
    }

    function togglePanel(id, checked) {
        var list = ((config.panel && config.panel.providers) || []).slice();
        var idx = list.indexOf(id);
        if (checked && idx < 0) list.push(id);
        if (!checked && idx >= 0) list.splice(idx, 1);
        runAction(["--set-panel", list.join(",")], "config");
    }

    function slugMode() {
        return (config.panel && config.panel.slugMode) || "auto";
    }

    function fontPreset() {
        return (config.font && config.font.family) || "auto";
    }

    function fontFamilyOf(preset) {
        if (preset === "blexmono") return "BlexMono Nerd Font Mono";
        if (preset === "firacode") return "Fira Code";
        if (preset === "inter") return "Inter";
        return "";
    }

    function fontAvailable(preset) {
        if (preset === "auto" || preset === "system") return true;
        return Qt.fontFamilies().indexOf(fontFamilyOf(preset)) >= 0;
    }

    function manualOrder() {
        var order = (config.popup && config.popup.order) || [];
        var missing = registry.map(function (p) { return p.id; })
            .filter(function (id) { return order.indexOf(id) < 0; });
        return order.filter(function (id) { return meta(id) !== null; }).concat(missing);
    }

    function moveInOrder(pid, delta) {
        var order = manualOrder();
        var i = order.indexOf(pid);
        var j = i + delta;
        if (i < 0 || j < 0 || j >= order.length) return;
        var tmp = order[i];
        order[i] = order[j];
        order[j] = tmp;
        runAction(["--set-tab-order", "manual:" + order.join(",")], "config");
    }

    // ---- helper processes ----
    function parse(text) {
        try {
            return JSON.parse(String(text).trim());
        } catch (e) {
            return null;
        }
    }

    function applyState(data) {
        if (data.config) config = data.config;
        if (data.configured) configured = data.configured;
        if (data.providers) {
            providers = data.providers;
            errorText = "";
        }
        if (!data.ok && !data.providers) {
            errorText = data.error ? String(data.error) : "Quota fetch failed";
        }
    }

    function reloadCached() {
        cachedProc.running = true;
    }

    function handleAction(text) {
        loading = false;
        var data = parse(text);
        var kind = pendingKind;
        pendingKind = "";
        if (!data) {
            errorText = "Quota helper failed";
            return;
        }
        if (kind === "updatecheck" || kind === "updateapply") {
            updateInfo = data || {};
            return;
        }
        if (kind === "store" || kind === "config") {
            if (!data.ok) {
                errorText = data.error ? String(data.error) : "Action failed";
                return;
            }
            errorText = "";
            if (data.providers) {
                applyState(data);
            } else {
                reloadCached();
            }
            return;
        }
        applyState(data);
    }

    function runAction(args, kind) {
        if (loading) return;
        loading = true;
        errorText = "";
        pendingKind = kind;
        actionProc.command = ["python3", helperPath].concat(args);
        actionProc.running = true;
    }

    function refresh() {
        runAction([], "refresh");
    }

    function storeKeyFor(pid) {
        runAction(["--store-clipboard", "--provider", pid], "store");
    }

    function removeKey(pid) {
        runAction(["--remove-key", pid], "config");
    }

    function openGetKey(url) {
        Quickshell.execDetached(["xdg-open", url]);
    }

    Process {
        id: cachedProc
        command: ["python3", root.helperPath, "--cached"]
        stdout: StdioCollector {
            onStreamFinished: root.applyState(root.parse(this.text) || {});
        }
    }

    Process {
        id: actionProc
        stdout: StdioCollector {
            onStreamFinished: root.handleAction(this.text)
        }
    }

    Timer {
        interval: 1000
        running: popup.visible
        repeat: true
        onTriggered: root.nowMs = Date.now()
    }

    Timer {
        interval: 60000
        running: root.loading
        repeat: false
        onTriggered: {
            if (root.loading) {
                root.loading = false;
                root.pendingKind = "";
                root.errorText = "Quota helper timed out";
            }
        }
    }

    Component.onCompleted: {
        var themed = false;
        try { themed = themeOmarchyState.loaded && applyThemeText(themeOmarchyState.text()); } catch (e) { }
        if (!themed) {
            try { themed = themeOmarchyConfig.loaded && applyThemeText(themeOmarchyConfig.text()); } catch (e) { }
        }
        if (!themed) {
            try { applyPywalText(themePywal.text()); } catch (e) { }
        }
        cachedProc.running = true;
        ensureTab();
    }

    // ---- quiet hand-rolled button (Quickshell has no Kirigami) ----
    component Btn: Rectangle {
        property string label: ""
        property bool active: false
        property bool ok: true
        property color fg: "white"
        signal clicked
        implicitWidth: btnLabel.implicitWidth + 20
        implicitHeight: 30
        radius: 6
        color: active ? "#565668" : "#3a3a4c"
        opacity: ok ? 1.0 : 0.45

        Text {
            id: btnLabel
            anchors.centerIn: parent
            text: parent.label
            color: parent.fg
            font.pixelSize: 13
            font.bold: true
        }

        MouseArea {
            anchors.fill: parent
            enabled: parent.ok
            cursorShape: Qt.PointingHandCursor
            onClicked: parent.clicked()
        }
    }

    IpcHandler {
        target: "quwi.quota"

        function toggle(): void { popup.visible = !popup.visible }
        function refresh(): void { root.refresh() }
    }

    PanelWindow {
        id: barWindow
        anchors {
            top: true
            left: true
            right: true
        }
        implicitHeight: 36
        color: "transparent"

        Item {
            id: barItem
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            width: tokensRow.implicitWidth + 24

            Row {
                id: tokensRow
                anchors.centerIn: parent
                spacing: 16

                Repeater {
                    model: root.panelTokens

                    Row {
                        spacing: 6

                        Text {
                            text: modelData.slugText || ""
                            visible: (modelData.slugText || "") !== ""
                            color: root.colText
                            opacity: 0.6
                            font.pixelSize: 14
                            font.bold: true
                        }

                        Item {
                            visible: root.panelIndicator === "circle" || root.panelIndicator === "left"
                            implicitWidth: root.panelIndicator === "circle" ? 14 : 3
                            implicitHeight: amountLabel.implicitHeight

                            Canvas {
                                visible: root.panelIndicator === "circle"
                                anchors.centerIn: parent
                                width: 14
                                height: 14
                                property real fracVal: modelData.frac === undefined ? -1 : modelData.frac
                                onFracValChanged: requestPaint()
                                onPaint: {
                                    var ctx = getContext("2d");
                                    ctx.reset();
                                    ctx.lineWidth = 2.5;
                                    ctx.strokeStyle = Qt.rgba(root.colText.r, root.colText.g, root.colText.b, 0.25);
                                    ctx.beginPath();
                                    ctx.arc(7, 7, 5.5, 0, Math.PI * 2);
                                    ctx.stroke();
                                    if (fracVal >= 0) {
                                        ctx.strokeStyle = root.accentFor(fracVal);
                                        ctx.lineCap = "round";
                                        ctx.beginPath();
                                        ctx.arc(7, 7, 5.5, 0, Math.PI * 2 * Math.min(1, fracVal));
                                        ctx.stroke();
                                    }
                                }
                                Component.onCompleted: requestPaint()
                            }

                            Rectangle {
                                visible: root.panelIndicator === "left"
                                anchors.fill: parent
                                radius: 1.5
                                color: root.colText
                                opacity: 0.25
                            }

                            Rectangle {
                                visible: root.panelIndicator === "left" && modelData.frac >= 0
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.bottom: parent.bottom
                                height: parent.height * Math.max(0, Math.min(1, modelData.frac || 0))
                                radius: 1.5
                                color: root.accentFor(modelData.frac)
                            }
                        }

                        TextMetrics {
                            id: amountReserve
                            font.family: root.numericFont
                            font.pixelSize: 14
                            font.bold: true
                            text: modelData.widestText || ""
                        }

                        Text {
                            id: amountLabel
                            width: Math.max(implicitWidth, amountReserve.width)
                            horizontalAlignment: Text.AlignHCenter
                            text: modelData.amountText || "$--"
                            color: root.colText
                            opacity: modelData.dim ? 0.55 : 1.0
                            font.family: root.numericFont
                            font.pixelSize: 14
                            font.bold: true
                        }

                        Item {
                            visible: root.panelIndicator === "right"
                            implicitWidth: 3
                            implicitHeight: amountLabel.implicitHeight

                            Rectangle {
                                anchors.fill: parent
                                radius: 1.5
                                color: root.colText
                                opacity: 0.25
                            }

                            Rectangle {
                                visible: modelData.frac >= 0
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.bottom: parent.bottom
                                height: parent.height * Math.max(0, Math.min(1, modelData.frac || 0))
                                radius: 1.5
                                color: root.accentFor(modelData.frac)
                            }
                        }

                        Item {
                            visible: root.panelIndicator === "under"
                            x: amountLabel.x
                            anchors.top: amountLabel.bottom
                            anchors.topMargin: 2
                            width: amountLabel.implicitWidth
                            height: 3

                            Rectangle {
                                anchors.fill: parent
                                radius: 1.5
                                color: root.colText
                                opacity: 0.25
                            }

                            Rectangle {
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                width: parent.width * (modelData.frac >= 0 ? Math.max(0, Math.min(1, modelData.frac)) : 0)
                                radius: 1.5
                                color: root.accentFor(modelData.frac)
                            }
                        }

                        Item {
                            visible: root.panelIndicator === "above"
                            x: amountLabel.x
                            anchors.bottom: amountLabel.top
                            anchors.bottomMargin: 2
                            width: amountLabel.implicitWidth
                            height: 3

                            Rectangle {
                                anchors.fill: parent
                                radius: 1.5
                                color: root.colText
                                opacity: 0.25
                            }

                            Rectangle {
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                width: parent.width * (modelData.frac >= 0 ? Math.max(0, Math.min(1, modelData.frac)) : 0)
                                radius: 1.5
                                color: root.accentFor(modelData.frac)
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.currentTab = modelData.id;
                                popup.visible = true;
                            }
                        }
                    }
                }
            }
        }

        PopupWindow {
            id: popup
            anchor.item: barItem
            anchor.edges: Edges.Top | Edges.Right
            anchor.gravity: Edges.Bottom | Edges.Left
            grabFocus: true
            visible: false
            implicitWidth: 520
            implicitHeight: 560
            color: root.colBg

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 12
                spacing: 8

                // ---- tab bar (two-line; Settings only via footer button) ----
                Flickable {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 48
                    contentWidth: tabRow.implicitWidth
                    contentHeight: 48
                    clip: true
                    visible: root.tabIds.length > 0

                    Row {
                        id: tabRow
                        spacing: 6

                        Repeater {
                            model: root.tabIds

                            Rectangle {
                                id: tabBtn
                                readonly property string tabId: modelData
                                readonly property bool selected: root.currentTab === tabId
                                implicitWidth: Math.min(tabCol.implicitWidth + 20, 126)
                                implicitHeight: 48
                                radius: 6
                                color: selected ? "#3a3a4c" : "transparent"

                                ColumnLayout {
                                    id: tabCol
                                    anchors.fill: parent
                                    anchors.leftMargin: 10
                                    anchors.rightMargin: 10
                                    spacing: 1

                                    Text {
                                        Layout.fillWidth: true
                                        Layout.alignment: Qt.AlignHCenter
                                        horizontalAlignment: Text.AlignHCenter
                                        text: root.labelOf(tabBtn.tabId)
                                        color: root.colText
                                        opacity: tabBtn.selected ? 1.0 : 0.7
                                        font.pixelSize: 13
                                        font.bold: tabBtn.selected
                                        elide: Text.ElideRight
                                        maximumLineCount: 1
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        Layout.alignment: Qt.AlignHCenter
                                        horizontalAlignment: Text.AlignHCenter
                                        elide: Text.ElideRight
                                        maximumLineCount: 1
                                        text: root.quotaLine(tabBtn.tabId)
                                        color: root.colText
                                        opacity: tabBtn.selected ? 0.85 : 0.55
                                        font.family: root.numericFont
                                        font.pixelSize: 11
                                    }
                                }

                                Rectangle {
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.bottom: parent.bottom
                                    height: 3
                                    radius: 1
                                    color: root.colText
                                    visible: tabBtn.selected
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.currentTab = tabBtn.tabId
                                }
                            }
                        }
                    }
                }

                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 1
                    color: root.colTrack
                }

                // ---- provider detail body ----
                Flickable {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    contentHeight: detailCol.implicitHeight
                    clip: true
                    visible: root.currentTab !== "settings"

                    ColumnLayout {
                        id: detailCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        spacing: 6

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 8

                            Text {
                                text: root.amountBig(root.currentRecord)
                                color: root.colText
                                font.family: root.numericFont
                                font.pixelSize: 28
                                font.bold: true
                            }

                            Item { Layout.fillWidth: true }

                            Text {
                                text: root.percentText(root.currentRecord)
                                color: root.accentFor(root.fracOf(root.currentRecord))
                                font.family: root.numericFont
                                font.pixelSize: 20
                                font.bold: true
                                horizontalAlignment: Text.AlignRight
                            }

                            Text {
                                text: root.loading ? "…" : ""
                                color: root.colText
                                font.pixelSize: 16
                            }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 10
                            radius: 5
                            color: root.colTrack
                            visible: root.fracOf(root.currentRecord) >= 0

                            Rectangle {
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                width: parent.width * Math.max(0, root.fracOf(root.currentRecord))
                                radius: 5
                                color: root.accentFor(root.fracOf(root.currentRecord))

                                Behavior on width {
                                    NumberAnimation { duration: 300 }
                                }
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 16
                            visible: root.paceText(root.currentRecord) !== ""

                            Text {
                                text: "Pace"
                                color: root.colDim
                            }

                            Item { Layout.fillWidth: true }

                            Text {
                                text: root.paceText(root.currentRecord)
                                color: root.colText
                                font.family: root.numericFont
                                font.bold: true
                            }
                        }

                        Repeater {
                            model: root.buildRows(root.currentRecord)

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 16

                                Text {
                                    text: modelData[0]
                                    color: root.colDim
                                }

                                Item { Layout.fillWidth: true }

                                Text {
                                    text: modelData[1]
                                    color: root.colText
                                    font.family: root.numericFont
                                    font.bold: true
                                }
                            }
                        }

                        Repeater {
                            model: (root.currentRecord && root.currentRecord.windows)
                                ? root.currentRecord.windows : []

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 6

                                Text {
                                    text: String(modelData.scope)
                                    color: root.colDim
                                }

                                Item { Layout.fillWidth: true }

                                Text {
                                    text: root.countFmt(modelData.remaining_requests) + " requests · "
                                        + root.countFmt(modelData.remaining_tokens) + " tokens"
                                    color: root.colText
                                    font.family: root.numericFont
                                    font.bold: true
                                }
                            }
                        }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2
                                    visible: root.notesFor(root.currentRecord).length > 0

                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 1
                                        color: root.colTrack
                                    }

                                    Text {
                                        text: "Notes"
                                        color: root.colText
                                        font.bold: true
                                    }

                                    Repeater {
                                        model: root.notesFor(root.currentRecord)

                                        Text {
                                            Layout.fillWidth: true
                                            text: modelData
                                            color: root.colDim
                                            font.pixelSize: 12
                                            wrapMode: Text.Wrap
                                        }
                                    }
                                }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 1
                            color: root.colTrack
                        }

                        Text {
                            text: "Remaining at each refresh"
                            color: root.colDim
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 36

                            Repeater {
                                model: (root.currentRecord && root.currentRecord.samples)
                                    ? root.currentRecord.samples : []

                                Rectangle {
                                    width: 6
                                    radius: 2
                                    color: root.accentFor(root.sampleFraction(modelData, root.currentRecord))
                                    opacity: (modelData.x && root.currentReset && modelData.x !== root.currentReset) ? 0.35 : 0.85
                                    Layout.alignment: Qt.AlignBottom
                                    Layout.preferredHeight: Math.max(3, 36 * root.sampleFraction(modelData, root.currentRecord))
                                }
                            }

                            Text {
                                text: "No samples yet — refresh populates"
                                color: root.colDim
                                visible: !root.currentRecord || !root.currentRecord.samples || root.currentRecord.samples.length === 0
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            text: (root.currentRecord && root.currentRecord.ok === false)
                                ? String(root.currentRecord.error || "unavailable") : root.errorText
                            color: root.colRed
                            wrapMode: Text.Wrap
                            visible: text.length > 0
                        }
                    }
                }

                // ---- settings body ----
                Flickable {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    contentHeight: settingsCol.implicitHeight
                    clip: true
                    visible: root.currentTab === "settings"

                    ColumnLayout {
                        id: settingsCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        spacing: 6

                        Text {
                            text: "Panel providers"
                            color: root.colText
                            font.bold: true
                            font.pixelSize: 13
                        }

                        Repeater {
                            model: root.registry

                            ColumnLayout {
                                id: provCol
                                Layout.fillWidth: true
                                spacing: 2
                                readonly property var prov: modelData
                                readonly property bool isConfigured: root.configured.indexOf(prov.id) >= 0
                                readonly property var rec: root.providers[prov.id] || null

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 6

                                    Rectangle {
                                        readonly property bool ticked: root.panelTicked(provCol.prov.id)
                                        Layout.preferredWidth: 18
                                        Layout.preferredHeight: 18
                                        radius: 3
                                        color: ticked ? root.colAccent : "transparent"
                                        border.color: root.colDim
                                        border.width: 1
                                        opacity: provCol.isConfigured ? 1.0 : 0.45

                                        Text {
                                            anchors.centerIn: parent
                                            text: "✓"
                                            color: root.colBg
                                            font.pixelSize: 13
                                            font.bold: true
                                            visible: parent.ticked
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            enabled: provCol.isConfigured && !root.loading
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: root.togglePanel(provCol.prov.id, !parent.ticked)
                                        }
                                    }

                                    Text {
                                        text: provCol.prov.label + " (" + provCol.prov.slug + ")"
                                        color: root.colText
                                        opacity: provCol.isConfigured ? 1.0 : 0.55
                                    }

                                    Item { Layout.fillWidth: true }

                                    Text {
                                        text: !provCol.isConfigured ? "not configured"
                                            : (provCol.rec && provCol.rec.ok === false ? "error" : "configured")
                                        color: root.colDim
                                        font.pixelSize: 11
                                    }

                                    Btn {
                                        label: "!"
                                        ok: true
                                        onClicked: root.openGetKey(provCol.prov.url)
                                    }

                                    Btn {
                                        label: "Import"
                                        ok: !root.loading
                                        onClicked: root.storeKeyFor(provCol.prov.id)
                                    }

                                    Btn {
                                        label: "Remove"
                                        visible: provCol.isConfigured
                                        ok: !root.loading
                                        onClicked: root.removeKey(provCol.prov.id)
                                    }
                                }

                                Text {
                                    Layout.fillWidth: true
                                    Layout.leftMargin: 28
                                    text: provCol.prov.hint
                                    color: root.colDim
                                    font.pixelSize: 11
                                    wrapMode: Text.Wrap
                                }
                            }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 1
                            color: root.colTrack
                        }

                        Text {
                            text: "Provider slug on the panel"
                            color: root.colText
                            font.bold: true
                        }

                        RowLayout {
                            spacing: 6

                            Repeater {
                                model: [
                                    { "value": "auto", "label": "Auto" },
                                    { "value": "always", "label": "Always" },
                                    { "value": "never", "label": "Never" }
                                ]

                                Btn {
                                    label: modelData.label
                                    active: root.slugMode() === modelData.value
                                    ok: !root.loading
                                    onClicked: root.runAction(["--set-slug-mode", modelData.value], "config")
                                }
                            }
                        }

                        Text {
                            text: "Tab order"
                            color: root.colText
                            font.bold: true
                        }

                        RowLayout {
                            spacing: 6

                            Btn {
                                label: "Alphabetical"
                                active: ((root.config.popup && root.config.popup.tabOrder) || "alpha") === "alpha"
                                ok: !root.loading
                                onClicked: root.runAction(["--set-tab-order", "alpha"], "config")
                            }

                            Btn {
                                label: "Manual"
                                active: (root.config.popup && root.config.popup.tabOrder) === "manual"
                                ok: !root.loading
                                onClicked: root.runAction(["--set-tab-order", "manual"], "config")
                            }
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            visible: (root.config.popup && root.config.popup.tabOrder) === "manual"
                            spacing: 2

                            Repeater {
                                model: root.manualOrder()

                                RowLayout {
                                    Layout.fillWidth: true
                                    readonly property string pid: modelData

                                    Text {
                                        text: root.labelOf(pid)
                                        color: root.colText
                                    }

                                    Item { Layout.fillWidth: true }

                                    Btn {
                                        label: "↑"
                                        ok: !root.loading
                                        onClicked: root.moveInOrder(pid, -1)
                                    }

                                    Btn {
                                        label: "↓"
                                        ok: !root.loading
                                        onClicked: root.moveInOrder(pid, 1)
                                    }
                                }
                            }
                        }

                        Text {
                            text: "Figures font"
                            color: root.colText
                            font.bold: true
                        }

                        RowLayout {
                            spacing: 6

                            Repeater {
                                model: [
                                    { "preset": "auto", "label": "Auto" },
                                    { "preset": "blexmono", "label": "BlexMono" },
                                    { "preset": "firacode", "label": "Fira Code" },
                                    { "preset": "inter", "label": "Inter" },
                                    { "preset": "system", "label": "System mono" }
                                ]

                                Btn {
                                    label: modelData.label
                                    active: root.fontPreset() === modelData.preset
                                    ok: root.fontAvailable(modelData.preset) && !root.loading
                                    onClicked: root.runAction(["--set-font", modelData.preset], "config")
                                }
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            text: "Amounts and percents use the chosen figure font. Labels stay in your system font."
                            color: root.colDim
                            font.pixelSize: 11
                            wrapMode: Text.Wrap
                        }

                        Text {
                            text: "Display amounts"
                            color: root.colText
                            font.bold: true
                        }

                        RowLayout {
                            spacing: 6

                            Btn {
                                label: "Remaining"
                                active: root.displayMode() === "remaining"
                                ok: !root.loading
                                onClicked: root.runAction(["--set-display-mode", "remaining"], "config")
                            }

                            Btn {
                                label: "Used"
                                active: root.displayMode() === "used"
                                ok: !root.loading
                                onClicked: root.runAction(["--set-display-mode", "used"], "config")
                            }

                            Btn {
                                label: "Show total"
                                active: root.showTotal()
                                ok: !root.loading
                                onClicked: root.runAction(["--set-show-total", root.showTotal() ? "0" : "1"], "config")
                            }
                        }

                        Text {
                            text: "Panel currency"
                            color: root.colText
                            font.bold: true
                        }

                        RowLayout {
                            spacing: 6

                            Btn {
                                label: "$"
                                active: root.panelUnit() !== "%"
                                ok: !root.loading
                                onClicked: root.runAction(["--set-panel-unit", "$"], "config")
                            }

                            Btn {
                                label: "%"
                                active: root.panelUnit() === "%"
                                ok: !root.loading
                                onClicked: root.runAction(["--set-panel-unit", "%"], "config")
                            }
                        }

                        Text {
                            text: "Updates"
                            color: root.colText
                            font.bold: true
                        }

                        RowLayout {
                            spacing: 6

                            Btn {
                                label: "Check for updates"
                                ok: !root.loading
                                onClicked: root.runAction(["--check-update"], "updatecheck")
                            }

                            Btn {
                                label: "Install " + String(root.updateInfo.latest || "")
                                visible: root.updateInfo && root.updateInfo.update_available === true
                                ok: !root.loading
                                onClicked: root.runAction(["--apply-update"], "updateapply")
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            visible: root.updateStatusText() !== ""
                            text: root.updateStatusText()
                            color: root.colDim
                            font.pixelSize: 12
                            wrapMode: Text.Wrap
                        }

                        Text {
                            text: "Panel indicator"
                            color: root.colText
                            font.bold: true
                        }

                        RowLayout {
                            spacing: 6

                            Repeater {
                                model: [
                                    { "value": "none", "label": "None" },
                                    { "value": "circle", "label": "Circle" },
                                    { "value": "left", "label": "Left" },
                                    { "value": "right", "label": "Right" },
                                    { "value": "under", "label": "Under" },
                                    { "value": "above", "label": "Above" }
                                ]

                                Btn {
                                    label: modelData.label
                                    active: root.panelIndicator === modelData.value
                                    ok: !root.loading
                                    onClicked: root.runAction(["--set-panel-indicator", modelData.value], "config")
                                }
                            }
                        }
                    }
                }

                // ---- persistent footer ----
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Btn {
                        label: root.loading ? "Refreshing…" : "Refresh"
                        ok: !root.loading
                        onClicked: root.refresh()
                    }

                    Text {
                        text: root.currentRecord && root.currentRecord.fetched_at
                            ? "Checked " + root.fmtClock(root.currentRecord.fetched_at, "HH:mm:ss")
                            : "Not checked yet"
                        color: root.colDim
                    }

                    Item { Layout.fillWidth: true }

                    Btn {
                        label: root.currentTab === "settings" ? "Back" : "Settings"
                        ok: true
                        onClicked: {
                            if (root.currentTab === "settings") {
                                root.currentTab = (root.tabBeforeSettings && root.tabIds.indexOf(root.tabBeforeSettings) >= 0)
                                    ? root.tabBeforeSettings
                                    : (root.tabIds.length ? root.tabIds[0] : "settings");
                            } else {
                                root.tabBeforeSettings = root.currentTab;
                                root.currentTab = "settings";
                            }
                        }
                    }
                }
            }
        }
    }
}
