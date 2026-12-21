#!/bin/sh
# quwi — Quota Widget universal installer.
#
# Probes the running session (processes first, then session env,
# then installed binaries) and installs the shared core helper
# plus the adapter for your shell/compositor:
#   KDE Plasma   -> plasmoid package (kpackagetool6)
#   Quickshell   -> named profile ~/.config/quickshell/quwi
#   Waybar       -> custom module (covers Hyprland, Niri, wlroots bars)
#   GNOME Shell  -> extension ~/.local/share/gnome-shell/extensions/...
#   Noctalia     -> plugin ~/.local/share/noctalia/plugins/kirijin/...
#
# Nothing here overwrites your whole shell config: Waybar gets an
# example snippet file, merged automatically only with
# --apply-waybar (strict-JSON configs only, with backup).
set -eu

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd -P)
CORE_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/quwi"
QS_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/quickshell/quwi"
WB_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/waybar"
DRY_RUN=0
ONLY=""
APPLY_WAYBAR=0

usage() {
    cat <<EOF
Usage: ./install.sh [--dry-run] [--only kde,quickshell,waybar,omarchy] [--apply-waybar]

  --dry-run       probe and print planned actions, write nothing
  --only LIST     install only these targets (comma-separated)
  --apply-waybar  also merge the Waybar module into config.json
                  when it parses as strict JSON (backup first)
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --only) shift; ONLY="${1:-}" ;;
        --apply-waybar) APPLY_WAYBAR=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

if [ -n "$ONLY" ]; then
    for t in $(printf '%s' "$ONLY" | tr ',' ' '); do
        # shellcheck disable=SC2194  # the constant word is the allowlist
        case ",kde,quickshell,waybar,gnome,noctalia,omarchy," in
            *",$t,"*) ;;
            *) echo "error: unknown --only target: $t (valid: kde,quickshell,waybar,gnome,noctalia,omarchy)" >&2; exit 2 ;;
        esac
    done
fi

say() { printf '%s\n' "$*"; }

run() {
    if [ "$DRY_RUN" = 1 ]; then
        say "dry-run: $*"
    else
        say "+ $*"
        "$@"
    fi
}

has() { command -v "$1" >/dev/null 2>&1; }

is_running() {
    if has pgrep; then
        pgrep -x "$1" >/dev/null 2>&1
    else
        return 1
    fi
}

want() {
    # $1 = detected flag (0/1), $2 = target name
    if [ -z "$ONLY" ]; then
        [ "$1" = 1 ]
        return
    fi
    case ",$ONLY," in
        *",$2,"*) return 0 ;;
        *) return 1 ;;
    esac
}

# --- bootstrap (curl | sh) ---------------------------------------------
# When piped from https://quwi.cache-node.online the script has no
# repo around it. Fetch the pinned signed release tarball (never
# main) and point SCRIPT_DIR at the extraction. QUWI_TARBALL is
# the dev escape hatch (a locally built tarball).
QUWI_TAG="v0.2.38"

verify_tag_signature() {
    _tag="$1"
    _api="https://api.github.com/repos/kirijin/quwi"
    _ref_sha=$(curl -fsSL "${_api}/git/ref/tags/${_tag}" 2>/dev/null | python3 -c "import json,sys; print(json.load(sys.stdin).get('object', {}).get('sha', ''))" 2>/dev/null) || _ref_sha=""
    if [ -z "$_ref_sha" ]; then
        say "warning: could not look up tag ${_tag} signature (network/API); continuing unverified"
        return 0
    fi
    _verified=$(curl -fsSL "${_api}/git/tags/${_ref_sha}" 2>/dev/null | python3 -c "import json,sys; print(str(json.load(sys.stdin).get('verification', {}).get('verified', '')).lower())" 2>/dev/null) || _verified=""
    if [ "$_verified" = "true" ]; then
        say "tag ${_tag} signature verified via GitHub"
        return 0
    fi
    if [ "$_verified" = "false" ]; then
        echo "error: tag ${_tag} signature NOT verified by GitHub; refusing to install" >&2
        return 1
    fi
    say "warning: signature status for tag ${_tag} unavailable; continuing unverified"
    return 0
}

if [ ! -f "$SCRIPT_DIR/contents/code/fetch_quota.py" ]; then
    has curl || { echo "error: curl is required to bootstrap quwi" >&2; exit 1; }
    has tar || { echo "error: tar is required to bootstrap quwi" >&2; exit 1; }
    BOOTSTRAP_TMP=$(mktemp -d)
    trap 'rm -rf "$BOOTSTRAP_TMP"' 0 INT TERM
    QUWI_REF="${QUWI_REF:-$QUWI_TAG}"
    if [ -z "${QUWI_TARBALL:-}" ]; then
        verify_tag_signature "$QUWI_REF" || exit 1
    fi
    FQ_TARBALL="${QUWI_TARBALL:-https://github.com/kirijin/quwi/archive/refs/tags/${QUWI_REF}.tar.gz}"
    say "downloading quwi from $FQ_TARBALL"
    curl -fsSL "$FQ_TARBALL" -o "$BOOTSTRAP_TMP/repo.tar.gz"
    tar -xzf "$BOOTSTRAP_TMP/repo.tar.gz" -C "$BOOTSTRAP_TMP"
    SCRIPT_DIR=$(find "$BOOTSTRAP_TMP" -mindepth 1 -maxdepth 1 -type d | head -n 1)
    if [ -z "$SCRIPT_DIR" ] || [ ! -f "$SCRIPT_DIR/contents/code/fetch_quota.py" ]; then
        echo "error: extracted tarball has no quwi tree" >&2
        exit 1
    fi
fi

# --- probe -------------------------------------------------------------
DET_KDE=0; DET_GNOME=0; DET_QS=0; DET_WAYBAR=0; DET_NOCTALIA=0; DET_OMARCHY=0
case "${XDG_CURRENT_DESKTOP:-}" in
    *KDE*) DET_KDE=1 ;;
    *GNOME*) DET_GNOME=1 ;;
esac
[ -n "${KDE_FULL_SESSION:-}" ] && DET_KDE=1
is_running plasmashell && DET_KDE=1
is_running gnome-shell && DET_GNOME=1
{ is_running quickshell || is_running qs; } && DET_QS=1
has quickshell && DET_QS=1
has qs && DET_QS=1
is_running noctalia && DET_NOCTALIA=1
has noctalia && DET_NOCTALIA=1
{ has omarchy || [ -d "${XDG_CONFIG_HOME:-$HOME/.config}/omarchy" ]; } && DET_OMARCHY=1
is_running waybar && DET_WAYBAR=1
has waybar && DET_WAYBAR=1
[ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ] && DET_WAYBAR=1
[ -n "${NIRI_SOCKET:-}" ] && DET_WAYBAR=1

say "== probe =="
say "XDG_CURRENT_DESKTOP=${XDG_CURRENT_DESKTOP:-<unset>}"
[ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ] && say "Hyprland session detected (HYPRLAND_INSTANCE_SIGNATURE set)"
[ -n "${NIRI_SOCKET:-}" ] && say "Niri session detected (NIRI_SOCKET set)"
[ "$DET_KDE" = 1 ] && say "detected: KDE Plasma"
[ "$DET_GNOME" = 1 ] && say "detected: GNOME Shell"
[ "$DET_QS" = 1 ] && say "detected: Quickshell"
[ "$DET_WAYBAR" = 1 ] && say "detected: Waybar target (Hyprland/Niri/wlroots bar)"
[ "$DET_NOCTALIA" = 1 ] && say "detected: Noctalia"
[ "$DET_OMARCHY" = 1 ] && say "detected: Omarchy"
if [ "$DET_KDE" = 0 ] && [ "$DET_GNOME" = 0 ] && [ "$DET_QS" = 0 ] && [ "$DET_WAYBAR" = 0 ] && [ "$DET_NOCTALIA" = 0 ] && [ "$DET_OMARCHY" = 0 ] && [ -z "$ONLY" ]; then
    say "no supported shell detected; core only (use --only <target> to force)"
fi

if ! has python3; then
    echo "error: python3 is required" >&2
    exit 1
fi

# --- shared core -------------------------------------------------------
install_core() {
    run mkdir -p "$CORE_DIR" "${XDG_CONFIG_HOME:-$HOME/.config}/quwi" "$HOME/.local/share/icons/hicolor/scalable/apps"
    run cp "$SCRIPT_DIR/contents/code/fetch_quota.py" "$CORE_DIR/fetch_quota.py"
    run cp "$SCRIPT_DIR/assets/quwi.svg" "$HOME/.local/share/icons/hicolor/scalable/apps/quwi.svg"
    run chmod +x "$CORE_DIR/fetch_quota.py"
    say "core target: $CORE_DIR/fetch_quota.py"
    say "put your key at ~/.config/quwi/.env (see README)"
}

# --- KDE Plasma ----------------------------------------------------------
install_kde() {
    if ! has kpackagetool6; then
        say "kpackagetool6 not found; skipping KDE plasmoid"
        return 0
    fi
    if [ "$DRY_RUN" = 1 ]; then
        say "dry-run: kpackagetool6 -t Plasma/Applet --upgrade $SCRIPT_DIR (fallback --install)"
        return 0
    fi
    if ! kpackagetool6 -t Plasma/Applet -u "$SCRIPT_DIR" >/dev/null 2>&1; then
        kpackagetool6 -t Plasma/Applet -i "$SCRIPT_DIR"
    fi
    say "KDE plasmoid installed/updated; restart plasmashell or re-add the widget"
}

# --- Quickshell ----------------------------------------------------------
install_quickshell() {
    run mkdir -p "$QS_DIR"
    run cp "$SCRIPT_DIR/adapters/quickshell/shell.qml" "$SCRIPT_DIR/adapters/quickshell/QuotaWidget.qml" "$QS_DIR/"
    say "Quickshell profile target: $QS_DIR"
    if is_running quickshell || is_running qs; then
        say "Quickshell is already running as a shell: import QuotaWidget.qml"
        say "into your own bar instead of starting a second profile."
    else
        say "run it with: quickshell -c quwi"
    fi
}

# --- GNOME Shell -----------------------------------------------------------
install_gnome() {
    dest="$HOME/.local/share/gnome-shell/extensions/quwi@kirijin"
    run mkdir -p "$dest"
    run cp "$SCRIPT_DIR/adapters/gnome/ext-metadata.json" "$SCRIPT_DIR/adapters/gnome/extension.js" "$SCRIPT_DIR/adapters/gnome/stylesheet.css" "$dest/"
    run mv "$dest/ext-metadata.json" "$dest/metadata.json"
    say "GNOME extension target: $dest"
    say "enable after restarting GNOME Shell (logout on Wayland):"
    say "  gnome-extensions enable quwi@kirijin"
}

install_noctalia() {
    dest="$HOME/.local/share/noctalia/plugins/kirijin/quwi"
    run mkdir -p "$dest"
    run cp "$SCRIPT_DIR/adapters/noctalia/plugin.toml" "$SCRIPT_DIR/adapters/noctalia/widget.luau" "$dest/"
    say "Noctalia plugin target: $dest"
    say "enable with: noctalia msg plugins enable kirijin/quwi"
    say "then add widget type kirijin/quwi:quota to a bar"
}

# --- Waybar --------------------------------------------------------------
apply_waybar_config() {
    cfg="$WB_DIR/config.json"
    if [ ! -f "$cfg" ]; then
        say "waybar config not found: $cfg (skipped)"
        return 0
    fi
    if [ "$DRY_RUN" = 1 ]; then
        say "dry-run: merge custom/freeinference into $cfg"
        return 0
    fi
    python3 - "$cfg" "$SCRIPT_DIR/adapters/waybar/module.jsonc" <<'PY'
import json, shutil, sys, time
cfg, snippet_path = sys.argv[1], sys.argv[2]
try:
    data = json.load(open(cfg, encoding="utf-8"))
except Exception as exc:
    print(f"waybar config is not strict JSON ({exc}); merge manually from {snippet_path}")
    sys.exit(0)
text = "\n".join(
    line for line in open(snippet_path, encoding="utf-8")
    if not line.lstrip().startswith("//")
)
module = json.loads("{" + text.strip().rstrip(",") + "}")["custom/freeinference"]
backup = cfg + ".bak-freeinference-" + str(int(time.time()))
shutil.copyfile(cfg, backup)
data["custom/freeinference"] = module
placed = False
for key in ("modules-right", "modules-left", "modules-center"):
    arr = data.get(key)
    if isinstance(arr, list):
        if "custom/freeinference" not in arr:
            arr.append("custom/freeinference")
        placed = True
        break
with open(cfg, "w", encoding="utf-8") as fh:
    json.dump(data, fh, indent=2)
    fh.write("\n")
print(f"merged into {cfg} (backup: {backup})")
if not placed:
    print("module key added; add custom/freeinference to a modules-* list manually")
PY
}

install_waybar() {
    run mkdir -p "$CORE_DIR" "$WB_DIR"
    run cp "$SCRIPT_DIR/adapters/waybar/freeinference_bar.py" "$CORE_DIR/waybar.py"
    if [ -e "$WB_DIR/quwi-module.jsonc" ]; then
        say "waybar snippet already exists: $WB_DIR/quwi-module.jsonc"
    else
        run cp "$SCRIPT_DIR/adapters/waybar/module.jsonc" "$WB_DIR/quwi-module.jsonc"
    fi
    if [ "$APPLY_WAYBAR" = 1 ]; then
        apply_waybar_config
    else
        say "waybar: merge $WB_DIR/quwi-module.jsonc into your config,"
        say "add custom/freeinference to modules-right (or rerun with --apply-waybar)"
    fi
}

# --- Omarchy (shell plugin; the plugin system clones the repo itself) ---
install_omarchy() {
    if has omarchy; then
        if [ "$DRY_RUN" = 1 ]; then
            say "dry-run: omarchy plugin validate $SCRIPT_DIR && omarchy plugin add https://github.com/kirijin/quwi.git --enable"
            return 0
        fi
        omarchy plugin validate "$SCRIPT_DIR" || say "warning: manifest validation failed; continuing"
        if omarchy plugin add https://github.com/kirijin/quwi.git --enable; then
            say "Omarchy plugin kirijin.quwi installed; add Quwi Quota to a bar section if not placed"
        else
            say "plugin add failed (it usually needs an interactive confirm); run manually:"
            say "  omarchy plugin add https://github.com/kirijin/quwi.git --enable"
        fi
    else
        say "Omarchy CLI not found; install the plugin manually:"
        say "  omarchy plugin add https://github.com/kirijin/quwi.git --enable"
    fi
}

# --- main ----------------------------------------------------------------
install_core

if want "$DET_KDE" kde; then
    install_kde
fi

if want "$DET_QS" quickshell; then
    install_quickshell
fi

if want "$DET_WAYBAR" waybar; then
    install_waybar
fi

if want "$DET_GNOME" gnome; then
    install_gnome
fi

if want "$DET_NOCTALIA" noctalia; then
    install_noctalia
fi

if want "$DET_OMARCHY" omarchy; then
    install_omarchy
fi

say "done. Import your key via the popup key button or ~/.config/quwi/.env"
