# quwi — Quota Widget

<img src="assets/quwi.svg" width="96" alt="quwi icon">

Checking your remaining quota meant opening a browser tab every time.
quwi sits in your panel as a compact number — `$37.02` — and a click
opens the full picture. One widget tracks quotas from FreeInference,
OpenRouter, Nous Portal, OpenCode, DeepSeek, Vercel, Cerebras, Groq,
Kilo Code, Poe and Cohere. Import a key per provider and tick the ones
you want on the panel.

Supports KDE Plasma, Quickshell, Waybar (Hyprland/Niri), GNOME Shell,
Noctalia and Omarchy.

## Install

```sh
curl -fsSL https://quwi.cache-node.online | sh
```

The installer probes your running shell and installs the matching
adapter. A dry run (`| sh -s -- --dry-run`) shows the plan without
writing anything. From a cloned repo root, `./install.sh` works too,
or just the KDE piece: `kpackagetool6 -t Plasma/Applet -i .` (update
later with `-u .`).

> [!WARNING]
> `curl | sh` runs code from this repo with your user's rights. The
> fetch is TLS to github.com and installs pin to a **signed tag** —
> that is the trust model, stated plainly.

## Dependencies

Python 3 (standard library only) for the shared core, plus the shell
you run: KDE Plasma 6, Quickshell, GNOME Shell 45+, Waybar, Noctalia
or Omarchy. Clipboard import uses `wl-paste` (Wayland) or `xclip`
(X11). Font detection uses `fontconfig` — both optional, used when
present.

## Keys

**No key ships with this repo.** Copy a key, open the popup, press the
gear button, use Import on that provider's row in Settings. quwi reads
nothing until you press it. The helper probes the token against the
provider with a read-only request and stores it only if the probe
succeeds. The `!` button on each row opens the exact page where that
key lives.

Manual setup: create `~/.config/quwi/.env` with one variable per
provider — `FREEINFERENCE_API_KEY`, `OPENROUTER_API_KEY`,
`OPENCODE_CONSOLE_API_KEY`, `NOUS_API_KEY`, `DEEPSEEK_API_KEY`,
`AI_GATEWAY_API_KEY`, `CEREBRAS_API_KEY`, `GROQ_API_KEY`,
`KILOCODE_API_KEY`, `POE_API_KEY`, `COHERE_API_KEY` — and `chmod 600`
it.

> [!CAUTION]
> The `.env` holds live keys. The repo's `.gitignore` covers it, but
> git history is forever — **never commit it**.

Provider quirks:

- OpenCode needs a Console key on an owner or admin account with
  `budgets:read` and `usage:read` — not your Zen inference key.
- Nous needs your Hermes agent key or OAuth token, not a portal API
  key. With Hermes logged in, quwi reads the live token from your
  agent config automatically — no import needed.
- Kilo exposes per-request cost only — there is no remaining balance
  to show.

Keys are read at runtime only, never printed. The widget itself stores
nothing. KWallet has no QML binding plasmoids can call — that is why
the file exists.

## Refresh and popup

**Manual only.** No timers poll providers. Opening the popup refreshes
nothing by itself. The Refresh button is the only trigger — a
successful key import also refreshes its provider once from the probe
result. Until you press something, the panel shows the last refresh's
cache from `~/.local/state/quwi/state.json`.

The popup opens on the tab you left last (or the first provider). Each
tab shows the provider name, a quota summary, and the percent left at
the right edge. Providers reporting several windows get a row per
window. Sample bars keep the last 48 refreshes per provider and dim
when a new window starts.

## Configuration

Presentation settings live in `~/.config/quwi/config.json`, separate
from keys. The Settings panel holds panel ticks, slug mode, tab
ordering and the figures font. You can tick a provider only after its
key import succeeded once — every panel token has real probed values
behind it. Slugs (FI, OR, OC, NP, DS, VC, CE, GQ, KC,
PO, CO) appear only when more than one provider is ticked.

## Ports

One shared core (`contents/code/fetch_quota.py`) drives every port.
Adapters read the same state file without touching the network.

- **KDE Plasma** — the canonical plasmoid in this repo.
- **Quickshell** — a profile in `adapters/quickshell/`: `quickshell -c
  quwi`, or instantiate `QuotaWidget.qml` in your own bar layout.
- **Waybar** (Hyprland, Niri and other wlroots bars) — the custom
  module in `adapters/waybar/`. A click refreshes with one ping. The
  tooltip shows the details. `--apply-waybar` merges strict-JSON
  configs with a backup first.
- **GNOME Shell** — a GJS extension in `adapters/gnome/`:
  `./install.sh --only gnome`, restart GNOME Shell, then
  `gnome-extensions enable quwi@[NAME]`.
- **Noctalia** — a Luau plugin in `adapters/noctalia/` with bar text
  and a details tooltip: `./install.sh --only noctalia`, then
  `noctalia msg plugins enable [NAME]/quwi`, then add the
  `[NAME]/quwi:quota` widget to a bar.
- **Omarchy** (Quattro shell) — a shell plugin:
  `./install.sh --only omarchy` (it checks the manifest, then runs
  `omarchy plugin add https://github.com/[NAME]/quwi.git --enable`),
  then add Quwi Quota to a bar section. The plugin can also run from
  its own clone without the installed core.

## Removal

KDE: `kpackagetool6 -t Plasma/Applet -r quwi`. Everywhere else: delete
`~/.config/quwi`, `~/.local/state/quwi` and `~/.local/share/quwi` to
drop keys, settings and cache, then delete the adapter you installed.

## License

AGPL-3.0-or-later, full text in `LICENSE`. For the GitHub share card,
upload `assets/social-preview.png` under repo Settings → General →
Social preview — GitHub generates its own card until you do and
ignores the SVG.

## Releases

Installs pin to a signed git tag (`QUWI_TAG` in `install.sh`), never
to `main`. A release cuts a signed tag, bumps `QUWI_TAG`, and repoints
the `quwi.cache-node.online` redirect. The bootstrap checks the tag
signature through the GitHub API and refuses tags GitHub marks
unverified. If the status is unavailable (network or API error), it
says so and continues.
`QUWI_TARBALL` overrides the download URL for local tarballs.

## Companion project

[frs](https://github.com/[NAME]/frs) is the model-routing stack behind
the same provider set quwi displays — a local proxy and catalog that
routes model calls across providers with failover.

```sh
curl -fsSL frs.cache-node.online | sh
```
