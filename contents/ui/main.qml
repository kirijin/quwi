import QtQuick

import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid
import org.kde.plasma.plasma5support as Plasma5Support

PlasmoidItem {
    id: root

    // ---- legacy primary mirror (instant paint from KConfig cache) ----
    property real remaining: -1
    property real spent: -1
    property real limit: -1
    property string resetAt: ""
    property string scope: ""
    property string window: ""
    property real lastCost: -1
    property int lastTokens: -1
    property string fetchedAt: ""
    property bool loading: false
    property string errorText: ""
    property var samples: []
    property string pendingSource: ""

    // ---- multi-provider state from the shared core helper ----
    property var providers: ({})
    property var configured: []
    property var config: ({})
    property var fonts: ({})

    readonly property var registrySlugs: ({
        "freeinference": "FI", "openrouter": "OR", "opencode": "OC",
        "nous": "NP", "deepseek": "DS", "vercel": "VC",
        "cerebras": "CE", "groq": "GQ", "kilocode": "KC",
        "poe": "PO", "cohere": "CO"
    })

    readonly property var panelProviderIds: {
        var list = (config.panel && config.panel.providers && config.panel.providers.length)
            ? config.panel.providers : ["freeinference"];
        if (configured.length === 0) {
            return list;
        }
        var filtered = list.filter(function (id) { return configured.indexOf(id) >= 0; });
        return filtered.length ? filtered : configured.slice(0, 1);
    }
    readonly property string primaryId: panelProviderIds.length ? panelProviderIds[0]
        : (configured.length ? configured[0] : "freeinference")
    readonly property string numericFont: {
        var p = (config.font && config.font.family) || "auto";
        if (p === "blexmono") return "BlexMono Nerd Font Mono";
        if (p === "firacode") return "Fira Code";
        if (p === "inter") return "Inter";
        if (p === "system") return "monospace";
        return "Inter,BlexMono Nerd Font Mono,Fira Code,monospace";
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

    function panelUnit() {
        return (config.display && config.display.panelUnit) || "$";
    }

    function slimMoney(v) {
        var s = "$" + Number(v).toFixed(2);
        return s.slice(-3) === ".00" ? s.slice(0, -3) : s;
    }

    function fracOf(rec) {
        if (!rec || rec.ok === false) return -1;
        var rem = Number(rec.primary_remaining);
        var lim = Number(rec.primary_limit);
        if (!isFinite(rem) || !isFinite(lim) || lim <= 0 || rem < 0) return -1;
        return Math.min(1, Math.max(0, rem / lim));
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

    function buildPanelTokens() {
        var ids = panelProviderIds;
        var mode = (config.panel && config.panel.slugMode) || "auto";
        var showSlug = mode === "always" || (mode === "auto" && ids.length > 1);
        return ids.map(function (id) {
            var rec = providers[id] || null;
            if (!rec && id === primaryId && remaining >= 0) {
                rec = { "ok": true, "unit": "usd", "remaining_usd": remaining, "limit_usd": limit };
            }
            return {
                "id": id,
                "slugText": showSlug ? (registrySlugs[id] || id) + " " : "",
                "amountText": amountText(rec),
                "widestText": widestText(rec),
                "frac": fracOf(rec),
                "dim": !(rec && rec.ok !== false)
            };
        });
    }

    readonly property var panelTokens: buildPanelTokens()
    property var pendingProvider: ""
    property var updateInfo: ({})

    function fmtClock(iso, fmt) {
        var d = new Date(iso);
        return (iso && !isNaN(d.getTime())) ? Qt.formatDateTime(d, fmt) : "--";
    }

    Plasmoid.backgroundHints: PlasmaCore.Types.DefaultBackground
    toolTipMainText: remaining >= 0 ? "$" + remaining.toFixed(2) + " " + i18n("remaining") : i18n("quwi quota")
    toolTipSubText: resetAt ? i18n("Resets ") + fmtClock(resetAt, "ddd HH:mm") : i18n("Open popup for quota details")

    preferredRepresentation: compactRepresentation

    compactRepresentation: CompactRepresentation {
        tokens: root.panelTokens
        panelIndicator: (config.display && config.display.panelIndicator) || "none"
        numericFont: root.numericFont
        onProviderClicked: function (pid) {
            if (root.expanded && root.pendingProvider === pid) {
                root.expanded = false;
            } else {
                root.pendingProvider = pid;
                root.expanded = true;
            }
        }
    }

    fullRepresentation: FullRepresentation {
        wantedTab: root.pendingProvider
        updateInfo: root.updateInfo
        providers: root.providers
        configured: root.configured
        config: root.config
        fonts: root.fonts
        numericFont: root.numericFont
        loading: root.loading
        errorText: root.errorText
        onRefreshRequested: root.refresh()
        onStoreForRequested: function (pid) { root.storeKeyFor(pid); }
        onRemoveRequested: function (pid) { root.removeKey(pid); }
        onPanelChanged: function (ids) { root.startHelper(root.helperCommand("--set-panel " + ids.join(","))); }
        onSlugModeChanged: function (m) { root.startHelper(root.helperCommand("--set-slug-mode " + m)); }
        onTabOrderChanged: function (v) { root.startHelper(root.helperCommand("--set-tab-order " + v)); }
        onFontChanged: function (p) { root.startHelper(root.helperCommand("--set-font " + p)); }
        onDisplayModeChanged: function (m) { root.startHelper(root.helperCommand("--set-display-mode " + m)); }
        onDisplayTotalChanged: function (on) { root.startHelper(root.helperCommand("--set-show-total " + (on ? "1" : "0"))); }
        onPanelUnitChanged: function (u) { root.startHelper(root.helperCommand("--set-panel-unit " + u)); }
        onPanelIndicatorChanged: function (s) { root.startHelper(root.helperCommand("--set-panel-indicator " + s)); }
        onUpdateCheckRequested: root.startHelper(root.helperCommand("--check-update"))
        onUpdateApplyRequested: root.startHelper(root.helperCommand("--apply-update"))
        // Active tab is local UI state only; switching tabs never calls the helper.
    }

    // Manual refresh only: Refresh button (and key import, which
    // refreshes after storing) are the only triggers. Opening the
    // popup never spends quota. Startup load is --cached (local).

    Component.onCompleted: {
        loadCache();
        loading = true;
        startHelper(helperCommand("--cached"));
    }

    function loadCache() {
        if (Plasmoid.configuration.lastRemaining >= 0) {
            remaining = Plasmoid.configuration.lastRemaining;
            spent = Plasmoid.configuration.lastSpent;
            limit = Plasmoid.configuration.lastLimit;
            resetAt = Plasmoid.configuration.lastResetAt;
            fetchedAt = Plasmoid.configuration.lastFetched;
            scope = Plasmoid.configuration.lastScope || "";
            window = Plasmoid.configuration.lastWindow || "";
            lastCost = Plasmoid.configuration.lastCost;
            lastTokens = Plasmoid.configuration.lastTokens;
        }
        try {
            var parsed = JSON.parse(Plasmoid.configuration.history || "[]");
            if (parsed && parsed.length) {
                samples = parsed.filter(function (s) {
                    return s && typeof s === "object" && isFinite(Number(s.r)) && Number(s.r) >= 0;
                }).map(function (s) {
                    return {
                        "t": isFinite(Number(s.t)) ? Number(s.t) : 0,
                        "r": Number(s.r),
                        "l": (isFinite(Number(s.l)) && Number(s.l) > 0) ? Number(s.l) : 0,
                        "x": (typeof s.x === "string") ? s.x : ""
                    };
                }).slice(-48);
            }
        } catch (e) {
            samples = [];
        }
    }

    function saveCache() {
        Plasmoid.configuration.lastRemaining = remaining;
        Plasmoid.configuration.lastSpent = spent;
        Plasmoid.configuration.lastLimit = limit;
        Plasmoid.configuration.lastResetAt = resetAt;
        Plasmoid.configuration.lastFetched = fetchedAt;
        Plasmoid.configuration.lastScope = scope;
        Plasmoid.configuration.lastWindow = window;
        Plasmoid.configuration.lastCost = lastCost;
        Plasmoid.configuration.lastTokens = lastTokens;
        Plasmoid.configuration.history = JSON.stringify(samples);
    }

    function helperCommand(args) {
        var scriptPath = decodeURIComponent(Qt.resolvedUrl("../code/fetch_quota.py").toString().replace("file://", ""));
        var q = String.fromCharCode(39);
        var quoted = q + scriptPath.split(q).join(q + String.fromCharCode(92) + q + q) + q;
        return "python3 " + quoted + (args ? " " + args : "");
    }

    function startHelper(cmd) {
        pendingSource = cmd;
        execSource.connectSource(cmd);
        loadTimer.restart();
    }

    function loadCached() {
        if (loading) {
            return;
        }
        loading = true;
        startHelper(helperCommand("--cached"));
    }

    function refresh() {
        if (loading) {
            return;
        }
        loading = true;
        errorText = "";
        startHelper(helperCommand(""));
    }

    function storeKeyFor(pid) {
        if (loading) {
            return;
        }
        loading = true;
        errorText = "";
        startHelper(helperCommand("--store-clipboard --provider " + pid));
    }

    function removeKey(pid) {
        if (loading) {
            return;
        }
        loading = true;
        errorText = "";
        startHelper(helperCommand("--remove-key " + pid));
    }

    function applyState(data) {
        if (data.config) {
            config = data.config;
        }
        if (data.configured) {
            configured = data.configured;
        }
        if (data.fonts) {
            fonts = data.fonts;
        }
        if (data.providers) {
            providers = data.providers;
        }
        var rec = data.primary && data.providers ? data.providers[data.primary] : null;
        if (rec && rec.ok !== false) {
            remaining = isFinite(Number(rec.remaining_usd)) ? Number(rec.remaining_usd) : -1;
            spent = isFinite(Number(rec.spent_usd)) ? Number(rec.spent_usd) : -1;
            limit = isFinite(Number(rec.limit_usd)) ? Number(rec.limit_usd) : -1;
            resetAt = String(rec.reset_at || "");
            scope = String(rec.scope || "");
            window = String(rec.window || "");
            fetchedAt = String(rec.fetched_at || "");
            var ex = rec.extras || {};
            lastCost = isFinite(Number(ex.cost_usd)) ? Number(ex.cost_usd) : -1;
            lastTokens = isFinite(Number(ex.total_tokens)) ? (Number(ex.total_tokens) | 0) : -1;
            if (rec.samples && rec.samples.length) {
                samples = rec.samples;
            }
            saveCache();
        }
        if (!data.ok && !data.providers) {
            errorText = data.error ? String(data.error) : i18n("Quota fetch failed");
        }
    }

    function applyData(data) {
        if (data && (data.action === "update-check" || data.action === "update")) {
            updateInfo = data;
            if (data.action === "update" && data.ok) {
                loadCached();
            }
            return;
        }
        if (data && (data.action === "store" || data.action === "remove" || data.action === "config")) {
            if (data.ok) {
                errorText = "";
                if (data.providers) {
                    applyState(data);
                } else {
                    loadCached();
                }
            } else {
                errorText = data.error ? String(data.error) : i18n("Key import failed");
            }
            return;
        }
        if (!data) {
            errorText = i18n("Quota fetch failed");
            return;
        }
        applyState(data);
    }

    Timer {
        id: loadTimer
        interval: 30000
        onTriggered: {
            if (root.loading) {
                if (root.pendingSource) {
                    execSource.disconnectSource(root.pendingSource);
                    root.pendingSource = "";
                }
                root.loading = false;
                root.errorText = i18n("Quota fetch timed out");
            }
        }
    }

    Plasma5Support.DataSource {
        id: execSource
        engine: "executable"
        connectedSources: []

        onNewData: function (sourceName, data) {
            if (sourceName === root.pendingSource) {
                root.pendingSource = "";
            }
            disconnectSource(sourceName);
            loadTimer.stop();
            root.loading = false;
            var out = (data && data["stdout"]) ? String(data["stdout"]).trim() : "";
            var parsed = null;
            try {
                parsed = out ? JSON.parse(out) : null;
            } catch (e) {
                parsed = null;
            }
            if (parsed) {
                root.applyData(parsed);
            } else {
                var code = data ? data["exit code"] : -1;
                root.errorText = i18n("Quota helper failed (exit %1)", code);
            }
        }
    }
}
