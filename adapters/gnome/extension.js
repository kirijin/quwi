/* quwi — GNOME Shell extension.
 *
 * Panel label shows remaining quota USD; the popup menu shows
 * details. Data comes from the shared core helper installed at
 * ~/.local/share/quwi/fetch_quota.py:
 *   --cached           read state file, no network (startup)
 *   (no args)          one manual ping, writes state file
 *   --store-clipboard  import API key from clipboard (wl-paste)
 * Refresh happens only from the menu item (and once after a
 * successful key import). No timers touch the network.
 */

import St from 'gi://St';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PanelMenu from 'resource:///org/gnome/shell/ui/panelMenu.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';

Gio._promisify(Gio.Subprocess.prototype, 'communicate_utf8_async');

const HELPER = GLib.build_filenamev([
    GLib.get_home_dir(), '.local', 'share', 'quwi', 'fetch_quota.py',
]);

function fmtMoney(v, digits = 2) {
    return (typeof v === 'number' && Number.isFinite(v) && v >= 0)
        ? '$' + v.toFixed(digits) : '--';
}

function sparkline(samples, limit) {
    const levels = ' ▁▂▃▄▅▆▇█';
    let out = '';
    for (const s of samples || []) {
        const r = Number(s?.r);
        const lim = Number(s?.l) > 0 ? Number(s.l) : limit;
        if (!Number.isFinite(r) || !(lim > 0))
            continue;
        const f = Math.min(1, Math.max(0, r / lim));
        out += levels[Math.round(f * (levels.length - 1))];
    }
    return out;
}

class QuwiIndicator extends PanelMenu.Button {
    constructor() {
        super(0.0, 'quwi');

        this._state = null;
        this._loading = false;
        this._tickId = 0;

        this._label = new St.Label({text: '$--', style_class: 'fiq-panel-label'});
        this.add_child(this._label);

        this._header = new PopupMenu.PopupMenuItem('', {reactive: false, style_class: 'fiq-header'});
        this.menu.addMenuItem(this._header);

        this._barItem = new PopupMenu.PopupMenuItem('', {reactive: false, style_class: 'fiq-bar'});
        this.menu.addMenuItem(this._barItem);

        this.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());

        this._rows = {};
        const rowKeys = ['limit', 'spent', 'remaining', 'scope', 'resets',
            'countdown', 'cost', 'tokens', 'checked', 'samples'];
        for (const key of rowKeys) {
            const item = new PopupMenu.PopupMenuItem('', {reactive: false});
            this._rows[key] = item;
            this.menu.addMenuItem(item);
        }

        this._errorItem = new PopupMenu.PopupMenuItem('', {reactive: false, style_class: 'fiq-error'});
        this._errorItem.visible = false;
        this.menu.addMenuItem(this._errorItem);

        this.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());

        const refreshItem = new PopupMenu.PopupImageMenuItem('Refresh', 'view-refresh-symbolic');
        refreshItem.connect('activate', () => this._refresh());
        this.menu.addMenuItem(refreshItem);

        const keyItem = new PopupMenu.PopupImageMenuItem('Import API key', 'dialog-password');
        this._keyItem = keyItem;
        keyItem.connect('activate', () => this._storeKey());
        this.menu.addMenuItem(keyItem);

        this.menu.connect('open-state-changed', (_menu, open) => {
            if (open) {
                this._apply(this._state);
                this._tickId = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, 1, () => {
                    this._updateCountdown();
                    return GLib.SOURCE_CONTINUE;
                });
            } else if (this._tickId) {
                GLib.source_remove(this._tickId);
                this._tickId = 0;
            }
        });

        this._loadCached();
    }

    destroy() {
        if (this._tickId) {
            GLib.source_remove(this._tickId);
            this._tickId = 0;
        }
        super.destroy();
    }

    async _run(args) {
        const proc = Gio.Subprocess.new(
            ['python3', HELPER, ...args],
            Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_PIPE);
        const [stdout, stderr] = await proc.communicate_utf8_async(null, null);
        return {success: proc.get_successful(), stdout, stderr};
    }

    _parse(text) {
        try {
            return JSON.parse(String(text).trim());
        } catch (e) {
            return null;
        }
    }

    _setError(message) {
        this._errorItem.label.text = message || '';
        this._errorItem.visible = !!message;
    }

    async _loadCached() {
        try {
            const r = await this._run(['--cached']);
            const data = this._parse(r.stdout);
            if (data?.ok)
                this._apply(data);
        } catch (e) {
            logError(e);
        }
    }

    async _refresh() {
        if (this._loading)
            return;
        this._loading = true;
        try {
            const r = await this._run([]);
            const data = this._parse(r.stdout);
            if (data?.ok) {
                this._setError('');
                this._apply(data);
            } else {
                this._setError(data?.error || (r.stderr || '').trim() || 'Quota fetch failed');
            }
        } catch (e) {
            this._setError(e.message);
        } finally {
            this._loading = false;
        }
    }

    async _storeKey() {
        if (this._loading)
            return;
        this._loading = true;
        try {
            const pid = this._state?.primary || 'freeinference';
            const r = await this._run(['--store-clipboard', '--provider', pid]);
            const data = this._parse(r.stdout);
            if (data?.ok) {
                this._setError('');
                this._loading = false;
                await this._refresh();
            } else {
                this._setError(data?.error || 'Key import failed');
            }
        } catch (e) {
            this._setError(e.message);
        } finally {
            this._loading = false;
        }
    }

    _countdownText() {
        const reset = this._state?.reset_at ? new Date(this._state.reset_at) : null;
        if (!reset || isNaN(reset.getTime()))
            return '--';
        const diffMs = reset.getTime() - Date.now();
        if (diffMs <= 0)
            return 'now';
        const totalSec = Math.floor(diffMs / 1000);
        const h = Math.floor(totalSec / 3600);
        const m = Math.floor((totalSec % 3600) / 60);
        const s = totalSec % 60;
        return `${h}h ${m}m ${String(s).padStart(2, '0')}s`;
    }

    _updateCountdown() {
        if (this._state)
            this._rows.countdown.label.text = `Reset in: ${this._countdownText()}`;
    }

    _apply(data) {
        this._state = data;
        if (!data)
            return;
        const providers = data.providers || {};
        const primary = data.primary || '';
        const rec = providers[primary] || null;
        const label = (rec && rec.label) ? String(rec.label) : 'quwi';
        const remaining = Number(data.remaining_usd);
        const spent = Number(data.spent_usd);
        const limit = Number(data.quota_usd);
        const frac = (limit > 0 && remaining >= 0)
            ? Math.min(1, Math.max(0, remaining / limit)) : -1;

        this._label.text = remaining >= 0 ? '$' + remaining.toFixed(2) : '$--';
        this._header.label.text = frac >= 0
            ? `${label}: ${fmtMoney(remaining, 4)}  (${(frac * 100).toFixed(2)}% left)`
            : `${label}: ${fmtMoney(remaining, 4)}`;
        if (this._keyItem)
            this._keyItem.label.text = `Import API key for ${label}`;

        const filled = frac >= 0 ? Math.round(frac * 20) : 0;
        this._barItem.label.text = '█'.repeat(filled) + '░'.repeat(20 - filled);

        this._rows.limit.label.text = `Limit: ${fmtMoney(limit, 2)}`;
        this._rows.spent.label.text = `Spent: ${fmtMoney(spent, 4)}`;
        this._rows.remaining.label.text = `Remaining: ${fmtMoney(remaining, 4)}`;
        this._rows.scope.label.text =
            `Scope / window: ${data.scope || '?'} / ${data.window || '?'}`;
        const reset = data.reset_at ? new Date(data.reset_at) : null;
        this._rows.resets.label.text = `Resets at: ${
            reset && !isNaN(reset.getTime())
                ? reset.toLocaleString() : '--'}`;
        this._updateCountdown();
        this._rows.cost.label.text = `Probe ping cost: ${
            Number(data.cost_usd) >= 0 ? '$' + Number(data.cost_usd).toFixed(6) : '--'}`;
        this._rows.tokens.label.text = `Probe ping tokens: ${
            Number(data.total_tokens) >= 0 ? Number(data.total_tokens).toLocaleString() : '--'}`;
        this._rows.checked.label.text = `Checked: ${data.fetched_at || '--'}`;

        const spark = sparkline(data.samples, limit);
        this._rows.samples.label.text = spark
            ? `History: ${spark}`
            : 'No samples yet — refresh populates';
    }
}

export default class QuwiExtension extends Extension {
    enable() {
        this._indicator = new QuwiIndicator();
        Main.panel.addToStatusArea(this.uuid, this._indicator);
    }

    disable() {
        this._indicator?.destroy();
        this._indicator = null;
    }
}
