#!/bin/sh
# PonWrt AN7581: Nokia XG-040G-MD wired/PON tuning
# Selectively synced from wuziwei/ponwrt-AN7581@4b24245bf34aeccf4534177680a4f56845ccd1ef.
# This board has no Wi-Fi module; wireless and optional-service tuning is intentionally excluded.

tune_netdev() {
    local dev="$1" q eth_port
    [ -n "$dev" ] && [ -d "/sys/class/net/$dev" ] || return 0

    case "$dev" in
        eth0|pon0|lan1|lan2|lan3|lan4|pppoe-wan|pon0.*|br-iptv|br-lan)
            # Keep software RPS disabled on wired/PON interfaces to preserve
            # AN7581 PPE/QDMA processing affinity.
            for q in /sys/class/net/"$dev"/queues/rx-*; do
                [ -f "$q/rps_cpus" ] && echo "0" > "$q/rps_cpus" 2>/dev/null || true
                [ -f "$q/rps_flow_cnt" ] && echo 0 > "$q/rps_flow_cnt" 2>/dev/null || true
            done
            ;;
    esac

    case "$dev" in
        eth0|pon0|lan1|lan2|lan3|lan4)
            # Preserve the wired bridge-port multicast-router state.
            [ -w "/sys/devices/virtual/net/br-lan/brif/$dev/multicast_router" ] && \
                echo 1 > "/sys/devices/virtual/net/br-lan/brif/$dev/multicast_router" 2>/dev/null || true
            if [ "$dev" = "pon0" ]; then
                # Keep pon0 GRO enabled (rx-gro-list remains disabled) to reduce the overhead of syscalls and NEON decryption
                # for large flows entering the CPU proxy
                ethtool -K pon0 gro on rx-gro-list off 2>/dev/null || true
            elif [ "$dev" = "eth0" ]; then
                # GDM1/MT7530 STAG: use software RX checksum validation.
                # Requires patch 952 (NETIF_F_RXCSUM feature handling).
                ethtool -K eth0 rx off 2>/dev/null || true
            fi
            ;;
        br-lan)
            # IPTV is isolated on br-iptv; keep LAN multicast snooping/querier
            # disabled as in the existing XG-040G-MD network policy.
            echo 0x4000 > /sys/devices/virtual/net/br-lan/bridge/group_fwd_mask 2>/dev/null || true
            echo 0 > /sys/devices/virtual/net/br-lan/bridge/multicast_snooping 2>/dev/null || true
            echo 0 > /sys/devices/virtual/net/br-lan/bridge/multicast_querier 2>/dev/null || true
            for eth_port in /sys/devices/virtual/net/br-lan/brif/lan* /sys/devices/virtual/net/br-lan/brif/eth*; do
                [ -w "$eth_port/multicast_router" ] && echo 1 > "$eth_port/multicast_router" 2>/dev/null || true
            done
            ;;
    esac
}

# net hotplug entry: apply per-device tuning without resetting global IRQ policy.
if [ "$1" = "netdev" ] && [ -n "$2" ]; then
    sysctl -w net.core.rps_sock_flow_entries=4096 >/dev/null 2>&1 || true
    tune_netdev "$2"
    exit 0
fi

# Pin all four IRQ banks for each Airoha QDMA group. XG-040G-MD has no WLAN:
# QDMA bank 0-3 -> CPU1 (LAN group), bank 4-7 -> CPU2 (WAN/PON-facing group).
pin_irq() {
    local irq_num
    irq_num=$(awk -v name="$1" '$NF == name { gsub(":", "", $1); print $1; exit }' /proc/interrupts)
    [ -n "$irq_num" ] && [ -w "/proc/irq/$irq_num/smp_affinity_list" ] && \
        echo "$2" > "/proc/irq/$irq_num/smp_affinity_list" 2>/dev/null || true
}

for bank in 0 1 2 3; do
    pin_irq "airoha_eth.$bank" 1
done
for bank in 4 5 6 7; do
    pin_irq "airoha_eth.$bank" 2
done
pin_irq "1fb64000.ethernet" 0
pin_irq "airoha-xpon-phy" 0

# Load the branch-owned sysctl policy and tune interfaces already present.
# Keep buffer sizes and TCP defaults in 99-ponwrt-optimized.conf so UBI/Sync
# can retain their intentional differences without this script overriding them.
sysctl -p /etc/sysctl.d/99-ponwrt-optimized.conf >/dev/null 2>&1 || true
sysctl -w net.core.rps_sock_flow_entries=4096 >/dev/null 2>&1 || true
for d in /sys/class/net/*; do
    tune_netdev "$(basename "$d")"
done

# Protect the PON management daemon from OOM selection.
for p in $(pgrep airoha-pond 2>/dev/null); do
    echo -1000 > "/proc/$p/oom_score_adj" 2>/dev/null || true
done

exit 0
