#!/bin/sh
# Lets members of a group read the RAPL energy counters, so power_rapl_erl
# runs as an ordinary user. Run it once, with sudo:
#
#   sudo scripts/linux-grant-energy-access.sh            # group "power", adds $SUDO_USER
#   sudo scripts/linux-grant-energy-access.sh -g energy -u alice
#   sudo scripts/linux-grant-energy-access.sh --remove
#
# It installs a udev rule that makes /sys/class/powercap/intel-rapl:*/energy_uj
# readable by the group (root only by default since Linux 5.10), applies it
# now, and keeps applying it at every boot.
#
# Why not /dev/cpu/*/msr? The msr driver checks CAP_SYS_RAWIO when the file
# is opened, whatever its mode, and granting that capability to beam.smp
# would give the whole VM raw hardware access. powercap reads the same RAPL
# registers through the kernel and needs only file permissions.
#
# Security note: Linux made energy_uj root-only because fine-grained energy
# readings can leak data from other processes (CVE-2020-8694, "Platypus").
# Only add users you trust to the group, and prefer doing this on
# development and benchmark machines.

set -eu

GROUP=power
TARGET_USER=${SUDO_USER:-}
RULE=/etc/udev/rules.d/60-power-rapl-erl.rules
REMOVE=0

while [ $# -gt 0 ]; do
  case "$1" in
    -g|--group) GROUP=$2; shift 2 ;;
    -u|--user)  TARGET_USER=$2; shift 2 ;;
    --remove)   REMOVE=1; shift ;;
    -h|--help)  sed -n '2,21p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

if [ "$(id -u)" -ne 0 ]; then
  echo "run with sudo: sudo $0 $*" >&2
  exit 1
fi

if [ "$REMOVE" -eq 1 ]; then
  rm -f "$RULE"
  udevadm control --reload
  for f in /sys/class/powercap/intel-rapl:*/energy_uj; do
    [ -e "$f" ] || continue
    chgrp root "$f" && chmod 0400 "$f"
  done
  echo "removed $RULE; energy_uj is root-only again"
  exit 0
fi

if ! ls /sys/class/powercap/intel-rapl:* >/dev/null 2>&1; then
  echo "no /sys/class/powercap/intel-rapl:* zones: is the intel_rapl_common" >&2
  echo "module loaded (modprobe intel_rapl_msr)? Virtual machines usually" >&2
  echo "have no RAPL." >&2
  exit 1
fi

getent group "$GROUP" >/dev/null || groupadd --system "$GROUP"

cat > "$RULE" <<EOF
# Installed by power_rapl_erl scripts/linux-grant-energy-access.sh
# Members of group "$GROUP" may read the RAPL energy counters.
ACTION=="add", SUBSYSTEM=="powercap", KERNEL=="intel-rapl:*", RUN+="/bin/chgrp $GROUP /sys%p/energy_uj", RUN+="/bin/chmod g+r /sys%p/energy_uj"
EOF

udevadm control --reload
udevadm trigger --action=add --subsystem-match=powercap
udevadm settle

if [ -n "$TARGET_USER" ] && [ "$TARGET_USER" != root ]; then
  usermod -aG "$GROUP" "$TARGET_USER"
  echo "added $TARGET_USER to group $GROUP"
fi

ls -l /sys/class/powercap/intel-rapl:*/energy_uj
echo
echo "done. Log out and back in (or run: newgrp $GROUP) for the group to apply."
