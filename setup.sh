#!/usr/bin/env bash
# Install or uninstall the version-tracked TB5 udev rules and systemd oneshot
# units from this repository.  The unit ExecStart paths are substituted with
# the installed script path under /opt/th5p4.
#
# Usage: sudo ./setup.sh [--dry-run]
#        sudo ./setup.sh --uninstall [--all] [--dry-run]

set -Eeuo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
RULE_SRC="$REPO_DIR/99-egpu-tb5-slot3.rules"
PM_RULE_SRC="$REPO_DIR/99-egpu-tb5-runtime-pm.rules"
PRIMARY_RULE_SRC="$REPO_DIR/61-mutter-preferred-primary-gpu.rules"
PREPARE_SRC="$REPO_DIR/egpu-tb5-mode-prepare.service"
RESTORE_SRC="$REPO_DIR/egpu-tb5-mode-restore.service"
TB5_MODE="$REPO_DIR/egpu-tb5-mode"
RULE_DST="/etc/udev/rules.d/99-egpu-tb5-slot3.rules"
PM_RULE_DST="/etc/udev/rules.d/99-egpu-tb5-runtime-pm.rules"
PRIMARY_RULE_DST="/etc/udev/rules.d/61-mutter-preferred-primary-gpu.rules"
UNIT_DIR="/etc/systemd/system"
PREPARE_DST="$UNIT_DIR/egpu-tb5-mode-prepare.service"
RESTORE_DST="$UNIT_DIR/egpu-tb5-mode-restore.service"
TB5_MODE_INSTALLED="/opt/th5p4/egpu-tb5-mode"

MODE=install
DRY_RUN=0
REMOVE_PRIMARY=0

usage() {
    cat <<EOF
Usage: sudo $0 [--dry-run]
       sudo $0 --uninstall [--all] [--dry-run]

Install (default) installs:
  $RULE_DST
  $PM_RULE_DST
  $PRIMARY_RULE_DST
  $PREPARE_DST
  $RESTORE_DST
  $TB5_MODE_INSTALLED

The service ExecStart paths are substituted with:
  $TB5_MODE_INSTALLED

Uninstall (--uninstall):
  stops/removes the TB5 oneshot units, TB5 udev rules and installed script;
  reloads systemd/udev and restores runtime PM (power/control=auto) for the
  TB5 host devices.  The non-TB5 Mutter preferred-primary rule is preserved
  unless --all is also given.
EOF
}

while (($#)); do
    case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --uninstall) MODE=uninstall ;;
        --all) REMOVE_PRIMARY=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done

if [[ $REMOVE_PRIMARY -eq 1 && "$MODE" != uninstall ]]; then
    echo "--all is only valid with --uninstall" >&2
    exit 2
fi

if [[ ${EUID} -ne 0 && $DRY_RUN -eq 0 ]]; then
    echo "run as root: sudo $0" >&2
    exit 1
fi

render_unit() {
    local src=$1 content
    content=$(<"$src")
    content=${content//@TB5_MODE@/$TB5_MODE_INSTALLED}
    printf '%s\n' "$content"
}

install_file() {
    local src=$1 dst=$2 mode=${3:-0644}
    if [[ $DRY_RUN -eq 1 ]]; then
        echo "DRY RUN: install $src -> $dst (mode $mode)"
        return 0
    fi
    install -D -m "$mode" "$src" "$dst"
    echo "installed: $dst"
}

install_unit() {
    local src=$1 dst=$2 tmp content
    content=$(render_unit "$src")
    if [[ $DRY_RUN -eq 1 ]]; then
        echo "DRY RUN: render $src -> $dst"
        printf '%s\n' "$content" | sed 's/^/  /'
        return 0
    fi
    tmp=$(mktemp)
    printf '%s\n' "$content" > "$tmp"
    install -D -m 0644 "$tmp" "$dst"
    rm -f "$tmp"
    echo "installed: $dst"
}

remove_path() {
    local dst=$1
    if [[ $DRY_RUN -eq 1 ]]; then
        if [[ -e "$dst" || -L "$dst" ]]; then
            echo "DRY RUN: remove $dst"
        else
            echo "DRY RUN: absent $dst"
        fi
        return 0
    fi
    if [[ -e "$dst" || -L "$dst" ]]; then
        rm -f -- "$dst"
        echo "removed: $dst"
    else
        echo "already absent: $dst"
    fi
}

do_uninstall() {
    local svc d ctl

    if [[ $DRY_RUN -eq 1 ]]; then
        echo "repo: $REPO_DIR"
        echo "DRY RUN: mode=uninstall remove_primary=$REMOVE_PRIMARY"
    fi

    for svc in egpu-tb5-mode-prepare.service egpu-tb5-mode-restore.service; do
        if [[ $DRY_RUN -eq 1 ]]; then
            echo "DRY RUN: would stop/reset $svc"
        else
            systemctl stop "$svc" 2>/dev/null || true
            systemctl reset-failed "$svc" 2>/dev/null || true
        fi
    done

    remove_path "$RULE_DST"
    remove_path "$PM_RULE_DST"
    if [[ $REMOVE_PRIMARY -eq 1 ]]; then
        remove_path "$PRIMARY_RULE_DST"
    else
        echo "preserved: $PRIMARY_RULE_DST (not TB5-specific; use --all to remove)"
    fi
    remove_path "$PREPARE_DST"
    remove_path "$RESTORE_DST"
    remove_path "$TB5_MODE_INSTALLED"

    if [[ $DRY_RUN -eq 1 ]]; then
        echo "DRY RUN: remove /opt/th5p4 if empty"
        echo "DRY RUN: would run: systemctl daemon-reload"
        echo "DRY RUN: would run: udevadm control --reload-rules"
        echo "DRY RUN: would restore runtime PM to auto for: 0000:00:06.2 0000:04:00.0 0000:05:00.0 0000:06:00.0"
        return 0
    fi

    rmdir /opt/th5p4 2>/dev/null || true

    if command -v systemctl >/dev/null 2>&1; then
        systemctl daemon-reload
        echo "systemd units reloaded"
    fi
    if command -v udevadm >/dev/null 2>&1; then
        udevadm control --reload-rules
        echo "udev rules reloaded"
    fi

    for d in 0000:00:06.2 0000:04:00.0 0000:05:00.0 0000:06:00.0; do
        ctl="/sys/bus/pci/devices/$d/power/control"
        if [[ -w "$ctl" ]]; then
            if [[ "$(cat "$ctl" 2>/dev/null || true)" != "auto" ]]; then
                echo auto > "$ctl" 2>/dev/null || true
            fi
            echo "runtime PM restored: $d ($(cat "$ctl" 2>/dev/null || echo '?'))"
        fi
    done

    echo "done. TB5 udev rules and systemd units removed."
}

if [[ "$MODE" == uninstall ]]; then
    do_uninstall
    exit 0
fi

for f in "$RULE_SRC" "$PM_RULE_SRC" "$PRIMARY_RULE_SRC" "$PREPARE_SRC" "$RESTORE_SRC" "$TB5_MODE"; do
    [[ -r "$f" ]] || { echo "missing required file: $f" >&2; exit 1; }
done

if [[ $DRY_RUN -eq 1 ]]; then
    echo "repo: $REPO_DIR"
    echo "script source: $TB5_MODE"
    echo "script install target: $TB5_MODE_INSTALLED"
fi

install_file "$RULE_SRC" "$RULE_DST"
install_file "$PM_RULE_SRC" "$PM_RULE_DST"
install_file "$PRIMARY_RULE_SRC" "$PRIMARY_RULE_DST"
install_file "$TB5_MODE" "$TB5_MODE_INSTALLED" 0755
install_unit "$PREPARE_SRC" "$PREPARE_DST"
install_unit "$RESTORE_SRC" "$RESTORE_DST"

if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY RUN: would run: systemctl daemon-reload"
    echo "DRY RUN: would run: udevadm control --reload-rules"
    exit 0
fi

if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload
    echo "systemd units reloaded"
fi
if command -v udevadm >/dev/null 2>&1; then
    udevadm control --reload-rules
    echo "udev rules reloaded"
fi

# The udev rule applies at device add/boot.  For devices already present now,
# apply the same runtime-PM setting immediately (avoids requiring a second
# reboot after installing/updating the rule).
for d in 0000:00:06.2 0000:04:00.0 0000:05:00.0 0000:06:00.0; do
    ctl="/sys/bus/pci/devices/$d/power/control"
    if [[ -w "$ctl" ]]; then
        if [[ "$(cat "$ctl" 2>/dev/null || true)" != "on" ]]; then
            echo on > "$ctl" 2>/dev/null || true
        fi
        echo "runtime PM disabled: $d ($(cat "$ctl" 2>/dev/null || echo '?'))"
    fi
done

echo "done. Existing TB5 devices are not retriggered; plug TH5P4 into either left TB5 slot to exercise the rule."
