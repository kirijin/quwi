import QtQuick
import QtQuick.Controls
import QtQuick.Controls as Controls
import QtQuick.Layouts

import org.kde.kirigami as Kirigami
import org.kde.plasma.components as PlasmaComponents

Item {
    id: full

    // Multi-provider state from main.qml (shared core helper output).
    property var providers: ({})
    property var configured: []
    property var config: ({})
    property var fonts: ({})
    property string numericFont: "monospace"
    property bool loading: false
    property string errorText: ""
    property real nowMs: Date.now()

    signal refreshRequested
    signal storeForRequested(string pid)
    signal removeRequested(string pid)
    signal panelChanged(var ids)
    signal slugModeChanged(string mode)
    signal tabOrderChanged(string value)
    signal fontChanged(string preset)
    signal displayModeChanged(string mode)
    signal displayTotalChanged(bool on)
    signal panelUnitChanged(string unit)
    signal panelIndicatorChanged(string style)
    signal updateCheckRequested
    signal updateApplyRequested

    implicitWidth: Kirigami.Units.gridUnit * 28
    implicitHeight: Kirigami.Units.gridUnit * 24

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
    property string wantedTab: ""
    onWantedTabChanged: if (wantedTab) currentTab = wantedTab;
    property var updateInfo: ({})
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
    Component.onCompleted: ensureTab()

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
        if (f < 0) return "#808080";
        return f < 0.20 ? Kirigami.Theme.negativeTextColor
             : (f < 0.50 ? Kirigami.Theme.neutralTextColor : Kirigami.Theme.positiveTextColor);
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

    function panelUnit() {
        return (config.display && config.display.panelUnit) || "$";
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
            if (!u.ok) return u.error ? String(u.error) : i18n("Update check failed");
            if (u.update_available) {
                return i18n("Version %1 available (current %2)%3", String(u.latest), String(u.current || ""), u.verified === true ? i18n(" — signature verified") : u.verified === false ? i18n(" — signature NOT verified") : "");
            }
            return i18n("Up to date (%1)", String(u.current || ""));
        }
        if (u.action === "update") {
            if (!u.ok) return u.error ? String(u.error) : i18n("Update failed");
            return i18n("Updated to %1 — restart plasmashell to apply", String(u.to || u.latest || ""));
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
            return i18n("finishes with %1", fmtAmount(rec, finish));
        }
        return i18n("runs out ~%1", Qt.formatDateTime(new Date(depleteAt), "HH:mm"));
    }

    function buildRows(rec) {
        if (!rec) return [];
        var rows = [];
        var unit = rec.unit || "usd";
        if (unit === "usd") {
            if (Number(rec.limit_usd) >= 0) rows.push([i18n("Limit"), fmtMoney(rec.limit_usd, 2)]);
            if (Number(rec.spent_usd) >= 0) rows.push([i18n("Spent"), fmtMoney(rec.spent_usd, 4)]);
            rows.push([i18n("Remaining"), fmtMoney(rec.remaining_usd, 4)]);
        } else if (unit === "requests") {
            rows.push([i18n("Remaining requests"), countFmt(rec.primary_remaining) + " requests"]);
            if (Number(rec.primary_limit) >= 0) rows.push([i18n("Limit requests"), countFmt(rec.primary_limit) + " requests"]);
            var exr = rec.extras || {};
            if (Number(exr.free_used) >= 0) rows.push([i18n("Used today"), countFmt(exr.free_used) + " requests"]);
        } else if (unit === "tokens") {
            rows.push([i18n("Remaining tokens"), countFmt(rec.primary_remaining) + " tokens"]);
            if (Number(rec.primary_limit) >= 0) rows.push([i18n("Limit tokens"), countFmt(rec.primary_limit) + " tokens"]);
        } else if (unit === "points") {
            rows.push([i18n("Remaining points"), countFmt(rec.primary_remaining) + " points"]);
            if (Number(rec.primary_limit) >= 0) rows.push([i18n("Limit points"), countFmt(rec.primary_limit) + " points"]);
        }
        if (rec.scope || rec.window) {
            rows.push([i18n("Scope / window"), (rec.scope || "?") + " / " + (rec.window || "?")]);
        }
        if (rec.reset_at) {
            var rd = new Date(rec.reset_at);
            rows.push([i18n("Resets at"), isNaN(rd.getTime()) ? "--" : Qt.formatDateTime(rd, "yyyy-MM-dd HH:mm")]);
            rows.push([i18n("Reset in"), countdownFor(rec)]);
        }
        var ex = rec.extras || {};
        if (Number(ex.cost_usd) >= 0) rows.push([i18n("Probe ping cost"), "$" + Number(ex.cost_usd).toFixed(6)]);
        if (Number(ex.total_tokens) >= 0) rows.push([i18n("Probe ping tokens"), countFmt(ex.total_tokens)]);
        if (ex.currency) rows.push([i18n("Currency"), String(ex.currency)]);
        if (ex.plan) rows.push([i18n("Plan"), String(ex.plan)]);
        if (ex.exceeded === true) rows.push([i18n("Budget exceeded"), i18n("yes")]);
        return rows;
    }

    function sampleFraction(s, rec) {
        var lim = (s && Number(s.l) > 0) ? Number(s.l) : (rec ? Number(rec.primary_limit) : 0);
        if (!s || !isFinite(Number(s.r)) || !(lim > 0)) return 0;
        return Math.max(0, Math.min(1, Number(s.r) / lim));
    }

    function panelTicked(id) {
        var list = (config.panel && config.panel.providers) || [];
        return list.indexOf(id) >= 0;
    }

    function togglePanel(id, checked) {
        var list = ((config.panel && config.panel.providers) || []).slice();
        var idx = list.indexOf(id);
        if (checked && idx < 0) list.push(id);
        if (!checked && idx >= 0) list.splice(idx, 1);
        panelChanged(list);
    }

    function slugMode() {
        return (config.panel && config.panel.slugMode) || "auto";
    }

    function fontPreset() {
        return (config.font && config.font.family) || "auto";
    }

    function fontAvailable(preset) {
        if (preset === "auto" || preset === "system") return true;
        return !!(fonts && fonts[preset]);
    }

    Timer {
        interval: 1000
        running: full.visible
        repeat: true
        onTriggered: full.nowMs = Date.now()
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Kirigami.Units.smallSpacing * 2
        spacing: Kirigami.Units.smallSpacing

        // ---- tab bar (two-line descending tabs, providers only;
        //      Settings is reachable only via the gear button) ----
        Flickable {
            Layout.fillWidth: true
            Layout.preferredHeight: 48
            contentWidth: tabRow.implicitWidth
            contentHeight: 48
            clip: true
            visible: full.tabIds.length > 0

            Row {
                id: tabRow
                spacing: Kirigami.Units.smallSpacing

            Repeater {
                model: full.tabIds

                Rectangle {
                    id: tabBtn
                    readonly property string tabId: modelData
                    readonly property bool selected: full.currentTab === tabId
                    implicitWidth: Math.min(tabCol.implicitWidth + 20, Kirigami.Units.gridUnit * 7)
                    implicitHeight: 48
                    radius: 6
                    color: selected ? Qt.alpha(Kirigami.Theme.textColor, 0.12) : "transparent"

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
                            text: tabBtn.tabId === "settings" ? i18n("Settings") : full.labelOf(tabBtn.tabId)
                            color: Kirigami.Theme.textColor
                            opacity: tabBtn.selected ? 1.0 : 0.7
                            font.pixelSize: (Kirigami.Units.fontSize | 0)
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
                            text: tabBtn.tabId === "settings" ? i18n("panel & keys") : full.quotaLine(tabBtn.tabId)
                            color: Kirigami.Theme.textColor
                            opacity: tabBtn.selected ? 0.85 : 0.55
                            font.family: full.numericFont
                            font.pixelSize: (Kirigami.Units.fontSize - 2) | 0
                        }
                    }

                    Rectangle {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        height: 3
                        radius: 1
                        color: Kirigami.Theme.highlightColor
                        visible: tabBtn.selected
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: full.currentTab = tabBtn.tabId
                    }
                }
            }
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 1
            color: Qt.alpha(Kirigami.Theme.textColor, 0.25)
        }

        // ---- provider detail body ----
        Flickable {
            Layout.fillWidth: true
            Layout.fillHeight: true
            contentHeight: detailCol.implicitHeight
            clip: true
            visible: full.currentTab !== "settings"

            ColumnLayout {
                id: detailCol
                anchors.left: parent.left
                anchors.right: parent.right
                spacing: Kirigami.Units.smallSpacing

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Kirigami.Units.smallSpacing

                    Text {
                        text: full.amountBig(full.currentRecord)
                        color: Kirigami.Theme.textColor
                        font.family: full.numericFont
                        font.pixelSize: (Kirigami.Units.fontSize * 2) | 0
                        font.bold: true
                    }

                    Item { Layout.fillWidth: true }

                    Text {
                        text: full.percentText(full.currentRecord)
                        color: full.accentFor(full.fracOf(full.currentRecord))
                        font.family: full.numericFont
                        font.pixelSize: ((Kirigami.Units.fontSize * 3) / 2) | 0
                        font.bold: true
                        horizontalAlignment: Text.AlignRight
                    }

                    Controls.BusyIndicator {
                        visible: full.loading
                        running: full.loading
                        Layout.preferredWidth: Kirigami.Units.gridUnit * 0.75
                        Layout.preferredHeight: Kirigami.Units.gridUnit * 0.75
                    }
                }

                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 10
                    radius: 5
                    color: Qt.alpha(Kirigami.Theme.textColor, 0.15)
                    visible: full.fracOf(full.currentRecord) >= 0

                    Rectangle {
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: parent.width * Math.max(0, full.fracOf(full.currentRecord))
                        radius: 5
                        color: full.accentFor(full.fracOf(full.currentRecord))

                        Behavior on width {
                            NumberAnimation { duration: 300 }
                        }
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Kirigami.Units.largeSpacing
                    visible: full.paceText(full.currentRecord) !== ""

                    Text {
                        text: i18n("Pace")
                        color: Kirigami.Theme.textColor
                        opacity: 0.7
                    }

                    Item { Layout.fillWidth: true }

                    Text {
                        text: full.paceText(full.currentRecord)
                        color: Kirigami.Theme.textColor
                        font.family: full.numericFont
                        font.bold: true
                    }
                }

                Repeater {
                    model: full.buildRows(full.currentRecord)

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Kirigami.Units.largeSpacing

                        Text {
                            text: modelData[0]
                            color: Kirigami.Theme.textColor
                            opacity: 0.7
                        }

                        Item { Layout.fillWidth: true }

                        Text {
                            text: modelData[1]
                            color: Kirigami.Theme.textColor
                            font.family: full.numericFont
                            font.bold: true
                        }
                    }
                }

                Repeater {
                    model: (full.currentRecord && full.currentRecord.windows)
                        ? full.currentRecord.windows : []

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Kirigami.Units.smallSpacing

                        Text {
                            text: String(modelData.scope)
                            color: Kirigami.Theme.textColor
                            opacity: 0.7
                        }

                        Item { Layout.fillWidth: true }

                        Text {
                            text: full.countFmt(modelData.remaining_requests) + " requests · "
                                + full.countFmt(modelData.remaining_tokens) + " tokens"
                            color: Kirigami.Theme.textColor
                            font.family: full.numericFont
                            font.bold: true
                        }
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Kirigami.Units.smallSpacing / 2
                    visible: full.notesFor(full.currentRecord).length > 0

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 1
                        color: Qt.alpha(Kirigami.Theme.textColor, 0.25)
                    }

                    Text {
                        text: i18n("Notes")
                        color: Kirigami.Theme.textColor
                        font.bold: true
                    }

                    Repeater {
                        model: full.notesFor(full.currentRecord)

                        Text {
                            Layout.fillWidth: true
                            text: modelData
                            color: Kirigami.Theme.textColor
                            opacity: 0.85
                            font.pixelSize: (Kirigami.Units.fontSize - 1) | 0
                            wrapMode: Text.Wrap
                        }
                    }
                }

                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 1
                    color: Qt.alpha(Kirigami.Theme.textColor, 0.25)
                }

                Text {
                    text: i18n("Remaining at each refresh")
                    color: Kirigami.Theme.textColor
                    opacity: 0.7
                }

                RowLayout {
                    Layout.fillWidth: true
                    Layout.preferredHeight: Kirigami.Units.gridUnit

                    Repeater {
                        model: (full.currentRecord && full.currentRecord.samples)
                            ? full.currentRecord.samples : []

                        Rectangle {
                            width: 6
                            radius: 2
                            color: full.accentFor(full.sampleFraction(modelData, full.currentRecord))
                            opacity: (modelData.x && full.currentReset && modelData.x !== full.currentReset) ? 0.35 : 0.85
                            Layout.alignment: Qt.AlignBottom
                            Layout.preferredHeight: Math.max(3, Kirigami.Units.gridUnit * full.sampleFraction(modelData, full.currentRecord))
                        }
                    }

                    Text {
                        text: i18n("No samples yet — refresh populates")
                        color: Kirigami.Theme.textColor
                        visible: !full.currentRecord || !full.currentRecord.samples || full.currentRecord.samples.length === 0
                    }
                }

                Text {
                    Layout.fillWidth: true
                    text: (full.currentRecord && full.currentRecord.ok === false)
                        ? String(full.currentRecord.error || "unavailable") : full.errorText
                    color: Kirigami.Theme.negativeTextColor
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
            visible: full.currentTab === "settings"

            ColumnLayout {
                id: settingsCol
                anchors.left: parent.left
                anchors.right: parent.right
                spacing: Kirigami.Units.smallSpacing

                Text {
                    text: i18n("Panel providers")
                    color: Kirigami.Theme.textColor
                    font.bold: true
                    font.pixelSize: (Kirigami.Units.fontSize | 0)
                }

                Repeater {
                    model: full.registry

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2
                        readonly property var prov: modelData
                        readonly property bool isConfigured: full.configured.indexOf(prov.id) >= 0
                        readonly property var rec: full.providers[prov.id] || null

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Kirigami.Units.smallSpacing

                            PlasmaComponents.CheckBox {
                                checked: full.panelTicked(parent.parent.prov.id)
                                Accessible.name: parent.parent.prov.label
                                enabled: parent.parent.isConfigured
                                onToggled: full.togglePanel(parent.parent.prov.id, checked)
                            }

                            Text {
                                text: parent.parent.prov.label + " (" + parent.parent.prov.slug + ")"
                                color: Kirigami.Theme.textColor
                                opacity: parent.parent.isConfigured ? 1.0 : 0.55
                            }

                            Item { Layout.fillWidth: true }

                            Text {
                                text: !parent.parent.isConfigured ? i18n("not configured")
                                    : (parent.parent.rec && parent.parent.rec.ok === false ? i18n("error") : i18n("configured"))
                                color: Kirigami.Theme.textColor
                                opacity: 0.6
                                font.pixelSize: (Kirigami.Units.fontSize - 2) | 0
                            }

                            PlasmaComponents.Button {
                                text: "!"
                                Accessible.name: i18n("Get an API key for %1", parent.parent.prov.label)
                                ToolTip.delay: Kirigami.Units.toolTipDelay
                                ToolTip.visible: hovered && ToolTip.text.length > 0
                                ToolTip.text: i18n("Get an API key for %1", parent.parent.prov.label)
                                onClicked: Qt.openUrlExternally(parent.parent.prov.url)
                            }

                            PlasmaComponents.Button {
                                text: i18n("Import")
                                enabled: !full.loading
                                onClicked: full.storeForRequested(parent.parent.prov.id)
                            }

                            PlasmaComponents.Button {
                                text: i18n("Remove")
                                visible: parent.parent.isConfigured
                                enabled: !full.loading
                                onClicked: full.removeRequested(parent.parent.prov.id)
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            Layout.leftMargin: Kirigami.Units.gridUnit * 1.6
                            text: parent.prov.hint
                            color: Kirigami.Theme.textColor
                            opacity: 0.65
                            font.pixelSize: (Kirigami.Units.fontSize - 2) | 0
                            wrapMode: Text.Wrap
                        }
                    }
                }

                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 1
                    color: Qt.alpha(Kirigami.Theme.textColor, 0.25)
                }

                Text {
                    text: i18n("Provider slug on the panel")
                    color: Kirigami.Theme.textColor
                    font.bold: true
                }

                RowLayout {
                    spacing: Kirigami.Units.smallSpacing

                    Repeater {
                        model: [
                            { "value": "auto", "label": i18n("Auto") },
                            { "value": "always", "label": i18n("Always") },
                            { "value": "never", "label": i18n("Never") }
                        ]

                        PlasmaComponents.Button {
                            text: modelData.label
                            checkable: true
                            checked: full.slugMode() === modelData.value
                            onClicked: full.slugModeChanged(modelData.value)
                        }
                    }
                }

                Text {
                    text: i18n("Tab order")
                    color: Kirigami.Theme.textColor
                    font.bold: true
                }

                RowLayout {
                    spacing: Kirigami.Units.smallSpacing

                    PlasmaComponents.Button {
                        text: i18n("Alphabetical")
                        checkable: true
                        checked: ((full.config.popup && full.config.popup.tabOrder) || "alpha") === "alpha"
                        onClicked: full.tabOrderChanged("alpha")
                    }

                    PlasmaComponents.Button {
                        text: i18n("Manual")
                        checkable: true
                        checked: (full.config.popup && full.config.popup.tabOrder) === "manual"
                        onClicked: full.tabOrderChanged("manual:" + full.manualOrder().join(","))
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    visible: (full.config.popup && full.config.popup.tabOrder) === "manual"
                    spacing: 2

                    Repeater {
                        model: full.manualOrder()

                        RowLayout {
                            Layout.fillWidth: true
                            readonly property string pid: modelData

                            Text {
                                text: full.labelOf(pid)
                                color: Kirigami.Theme.textColor
                            }

                            Item { Layout.fillWidth: true }

                            PlasmaComponents.Button {
                                text: "↑"
                                Accessible.name: i18n("Move up")
                                ToolTip.delay: Kirigami.Units.toolTipDelay
                                ToolTip.visible: hovered && ToolTip.text.length > 0
                                ToolTip.text: i18n("Move up")
                                onClicked: full.moveInOrder(pid, -1)
                            }

                            PlasmaComponents.Button {
                                text: "↓"
                                Accessible.name: i18n("Move down")
                                ToolTip.delay: Kirigami.Units.toolTipDelay
                                ToolTip.visible: hovered && ToolTip.text.length > 0
                                ToolTip.text: i18n("Move down")
                                onClicked: full.moveInOrder(pid, 1)
                            }
                        }
                    }
                }

                Text {
                    text: i18n("Figures font")
                    color: Kirigami.Theme.textColor
                    font.bold: true
                }

                RowLayout {
                    spacing: Kirigami.Units.smallSpacing

                    Repeater {
                        model: [
                            { "preset": "auto", "label": "Auto" },
                            { "preset": "blexmono", "label": "BlexMono" },
                            { "preset": "firacode", "label": "Fira Code" },
                            { "preset": "inter", "label": "Inter" },
                            { "preset": "system", "label": "System mono" }
                        ]

                        PlasmaComponents.Button {
                            text: modelData.label
                            checkable: true
                            checked: full.fontPreset() === modelData.preset
                            enabled: full.fontAvailable(modelData.preset)
                            onClicked: full.fontChanged(modelData.preset)
                        }
                    }
                }

                Text {
                    Layout.fillWidth: true
                    text: i18n("Amounts and percents use the chosen figure font. Labels stay in your system font.")
                    color: Kirigami.Theme.textColor
                    opacity: 0.65
                    font.pixelSize: (Kirigami.Units.fontSize - 2) | 0
                    wrapMode: Text.Wrap
                }

                Text {
                    text: i18n("Display amounts")
                    color: Kirigami.Theme.textColor
                    font.bold: true
                }

                RowLayout {
                    spacing: Kirigami.Units.smallSpacing

                    PlasmaComponents.Button {
                        text: i18n("Remaining")
                        checkable: true
                        checked: full.displayMode() === "remaining"
                        onClicked: full.displayModeChanged("remaining")
                    }

                    PlasmaComponents.Button {
                        text: i18n("Used")
                        checkable: true
                        checked: full.displayMode() === "used"
                        onClicked: full.displayModeChanged("used")
                    }
                }

                PlasmaComponents.CheckBox {
                    text: i18n("Show total next to amount")
                    checked: full.showTotal()
                    onToggled: full.displayTotalChanged(checked)
                }

                Text {
                    text: i18n("Updates")
                    color: Kirigami.Theme.textColor
                    font.bold: true
                }

                RowLayout {
                    spacing: Kirigami.Units.smallSpacing

                    PlasmaComponents.Button {
                        text: i18n("Check for updates")
                        enabled: !full.loading
                        onClicked: full.updateCheckRequested()
                    }

                    PlasmaComponents.Button {
                        visible: full.updateInfo && full.updateInfo.update_available === true
                        text: i18n("Install %1", String(full.updateInfo.latest || ""))
                        enabled: !full.loading
                        onClicked: full.updateApplyRequested()
                    }
                }

                Text {
                    Layout.fillWidth: true
                    visible: full.updateStatusText() !== ""
                    text: full.updateStatusText()
                    color: Kirigami.Theme.textColor
                    opacity: 0.85
                    wrapMode: Text.Wrap
                }

                Text {
                    text: i18n("Panel indicator")
                    color: Kirigami.Theme.textColor
                    font.bold: true
                }

                RowLayout {
                    spacing: Kirigami.Units.smallSpacing

                    Repeater {
                        model: [
                            { "value": "none", "label": i18n("None") },
                            { "value": "circle", "label": i18n("Circle") },
                            { "value": "left", "label": i18n("Left") },
                            { "value": "right", "label": i18n("Right") },
                            { "value": "under", "label": i18n("Under") },
                            { "value": "above", "label": i18n("Above") }
                        ]

                        PlasmaComponents.Button {
                            text: modelData.label
                            checkable: true
                            checked: (((full.config.display && full.config.display.panelIndicator) || "none")) === modelData.value
                            onClicked: full.panelIndicatorChanged(modelData.value)
                        }
                    }
                }

                Text {
                    text: i18n("Panel currency")
                    color: Kirigami.Theme.textColor
                    font.bold: true
                }

                RowLayout {
                    spacing: Kirigami.Units.smallSpacing

                    Repeater {
                        model: [
                            { "value": "$", "label": "$" },
                            { "value": "%", "label": "%" }
                        ]

                        PlasmaComponents.Button {
                            text: modelData.label
                            checkable: true
                            checked: modelData.value === "%"
                                ? full.panelUnit() === "%"
                                : full.panelUnit() !== "%"
                            onClicked: full.panelUnitChanged(modelData.value)
                        }
                    }
                }
            }
        }

        // ---- persistent footer ----
        RowLayout {
            Layout.fillWidth: true
            spacing: Kirigami.Units.smallSpacing

            PlasmaComponents.Button {
                text: full.loading ? i18n("Refreshing…") : i18n("Refresh")
                icon.name: "view-refresh"
                enabled: !full.loading
                onClicked: full.refreshRequested()
            }

            Text {
                text: full.currentRecord && full.currentRecord.fetched_at
                    ? i18n("Checked %1", full.fmtClock(full.currentRecord.fetched_at, "HH:mm:ss"))
                    : i18n("Not checked yet")
                color: Kirigami.Theme.textColor
                opacity: 0.7
            }

            Item { Layout.fillWidth: true }

            PlasmaComponents.Button {
                icon.name: "configure-symbolic"
                text: ""
                Accessible.name: i18n("Settings")
                ToolTip.delay: Kirigami.Units.toolTipDelay
                ToolTip.visible: hovered && ToolTip.text.length > 0
                ToolTip.text: i18n("Settings")
                onClicked: {
                    if (full.currentTab === "settings") {
                        full.currentTab = (full.tabBeforeSettings && full.tabIds.indexOf(full.tabBeforeSettings) >= 0)
                            ? full.tabBeforeSettings
                            : (full.tabIds.length ? full.tabIds[0] : "settings");
                    } else {
                        full.tabBeforeSettings = full.currentTab;
                        full.currentTab = "settings";
                    }
                }
            }
        }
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
        tabOrderChanged("manual:" + order.join(","));
    }
}
