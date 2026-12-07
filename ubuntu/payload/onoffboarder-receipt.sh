#!/bin/sh
# OnOffBoarder install receipt for Ubuntu. The autoinstall late-commands put
# this script into the new system and run it at the end of the install.
#
#   onoffboarder-receipt write "<apt packages>" "<snaps>"
#       Runs inside the new system (curtin in-target). Writes
#       /var/log/onoffboarder/receipt.txt: OS, kernel, patch level, and
#       whether each package from the config is installed.
#
#   onoffboarder-receipt save <file>...
#       Runs in the installer. Copies the files to the receipts folder of the
#       OnOffBoarder stick (a FAT volume with onoffboarder-stick.json at its
#       root), if it can be written. Never fails the install.
#
# Run "sudo onoffboarder-receipt write" again on the installed PC at any time.

set -u

write_receipt() {
    apt_pkgs="${1:-}"
    snaps="${2:-}"
    out=/var/log/onoffboarder
    mkdir -p "$out"
    pretty="Ubuntu"
    if [ -r /etc/os-release ]; then
        # shellcheck disable=SC1091
        pretty=$(. /etc/os-release && echo "$PRETTY_NAME")
    fi
    kernel=$(find /boot -maxdepth 1 -name 'vmlinuz-*' 2>/dev/null | sed 's#.*/vmlinuz-##' | sort -V | tail -n 1)
    # Patch level: how many updates apt still sees after the installer's own updates.
    pending=$(apt-get -s -o Debug::NoLocking=1 upgrade 2>/dev/null | grep -c '^Inst ')
    security=$(apt-get -s -o Debug::NoLocking=1 upgrade 2>/dev/null | grep '^Inst ' | grep -c -i 'security')
    {
        echo "OnOffBoarder install receipt"
        echo "============================"
        echo "Computer:    $(cat /etc/hostname 2>/dev/null)"
        echo "Written:     $(date -u +%Y-%m-%dT%H:%M:%SZ)"
        echo "OS:          $pretty"
        echo "Kernel:      $kernel"
        echo "Patch level: $pending update(s) pending, $security of them security"
        if [ -r /etc/onoffboarder/build.txt ]; then
            echo "Stick:       $(cat /etc/onoffboarder/build.txt)"
        fi
        echo
        count=0
        missing=0
        for p in $apt_pkgs; do
            count=$((count + 1))
            if ! dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'install ok installed'; then
                missing=$((missing + 1))
            fi
        done
        echo "Packages ($count, $missing missing):"
        [ "$count" -eq 0 ] && echo "  (none)"
        for p in $apt_pkgs; do
            if dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'install ok installed'; then
                printf '  %-40s %s\n' "$p" "$(dpkg-query -W -f='${Version}' "$p")"
            else
                printf '  %-40s %s\n' "$p" "MISSING"
            fi
        done
        echo
        echo "Snaps (installed by the installer; check with 'snap list'):"
        [ -z "$snaps" ] && echo "  (none)"
        for s in $snaps; do
            echo "  $s"
        done
        echo
        echo "Logs: /var/log/installer/ (installer), /var/log/onoffboarder/receipt.txt"
    } > "$out/receipt.txt"
    cat "$out/receipt.txt"
}

copy_to() {
    dest="$1/receipts"
    shift
    mkdir -p "$dest" || return 1
    for f in "$@"; do
        [ -f "$f" ] || continue
        cp "$f" "$dest/$host-$(basename "$f")" || return 1
    done
    sync
    echo "onoffboarder: saved $* to $dest"
}

save_to_stick() {
    host=$(cat /target/etc/hostname 2>/dev/null || hostname)
    # 1. The stick the installer booted from is mounted read-only at /cdrom.
    if [ -f /cdrom/onoffboarder-stick.json ] && mount -o remount,rw /cdrom 2>/dev/null; then
        copy_to /cdrom "$@"
        mount -o remount,ro /cdrom 2>/dev/null
        return 0
    fi
    # 2. Any other FAT volume with the marker file (for example the VM test's seed disk).
    for dev in $(blkid -o device -t TYPE=vfat 2>/dev/null); do
        m=$(mktemp -d) || continue
        if mount "$dev" "$m" 2>/dev/null; then
            if [ -f "$m/onoffboarder-stick.json" ]; then
                copy_to "$m" "$@"
                umount "$m"
                rmdir "$m"
                return 0
            fi
            umount "$m"
        fi
        rmdir "$m"
    done
    echo "onoffboarder: no writable OnOffBoarder stick found; the receipt stays in /var/log/onoffboarder on the new system" >&2
    return 0
}

case "${1:-}" in
    write) shift; write_receipt "$@" ;;
    save) shift; save_to_stick "$@" ;;
    *) echo "usage: $0 write \"<apt packages>\" \"<snaps>\" | save <file>..." >&2; exit 2 ;;
esac
exit 0
