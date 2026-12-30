#!/usr/bin/env python3
"""Static regression checks for AN7581 LAN3 downstream HTB mapping.

Run from the repository root:
    python3 tools/airoha-htb-regression/test_lan3_downstream.py
These checks validate patch-series invariants; they do not prove live PPE
traffic is being metered by the programmed TRTCM channel.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PATCH = ROOT / "target/linux/airoha/patches-6.18"
DTS = ROOT / "target/linux/airoha/dts/an758x-nokia_xg-040g-common.dtsi"

def need(path, *tokens):
    data = path.read_text(encoding="utf-8")
    missing = [token for token in tokens if token not in data]
    assert not missing, f"{path.name}: missing {missing}"
    return data

dts = need(DTS, "&gdm1 {", "status = \"okay\";")
ppe = need(PATCH / "158-v7.2-net-airoha-configure-QoS-channel-for-HW-accelerated-.patch",
           "channel = dsa_port >= 0 ? dsa_port : port->id",
           "channel = channel % AIROHA_NUM_QOS_CHANNELS",
           "qdata |= FIELD_PREP(AIROHA_FOE_CHANNEL, channel)")
qdma = need(PATCH / "193-03-v7.2-net-airoha-defer-GDM3-GDM4-WAN-mode-and-GDM2-loopbac.patch",
            "qdma = &eth->qdma[!airoha_is_lan_gdm_dev(dev)]",
            "airoha_qdma_deref(dev)",
            "airoha_qdma_set_trtcm_config(qdma, channel")
htb = need(PATCH / "161-04-v7.2-net-airoha-Move-qos_sq_bmap-in-airoha_gdm_dev-struct.patch",
           "qdma->qos_channel_map", "dev->qos_sq_bmap",
           "opt->qid = AIROHA_NUM_TX_RING + channel")
need(PATCH / "142-02-v7.1-net-airoha-Rely-on-net_device-pointer-in-HTB-callbac.patch",
     "airoha_tc_setup_qdisc_htb(dev, type_data)")
need(PATCH / "177-v7.2-net-airoha-Fix-off-by-one-in-airoha_tc_remove_htb_qu.patch",
     "airoha_qdma_set_tx_rate_limit(netdev, queue, 0, 0)")
need(PATCH / "178-v7.2-net-airoha-fix-netif_set_real_num_tx_queues-for-spar.patch",
     "AIROHA_NUM_TX_RING + channel + 1", "find_last_bit")
need(PATCH / "187-v7.3-net-airoha-Add-retry-mechanism-to-airoha_qdma_set_tr.patch",
     "TRTCM_CONFIG_RETRY_MAX", "airoha_qdma_get_trtcm_param",
     "return -EBUSY")

# LAN GDM1 uses QDMA0. DSA port p3 selects QoS channel 3.
assert "channel = dsa_port >= 0 ? dsa_port : port->id" in ppe
assert "channel = channel % AIROHA_NUM_QOS_CHANNELS" in ppe
assert "opt->qid = AIROHA_NUM_TX_RING + channel" in htb
print("PASS: LAN GDM1 -> QDMA0; DSA egress port index -> PPE QoS channel; HTB/TRTCM lifecycle invariants")
print("NOTE: runtime proof still requires LAN3-only traffic and TRTCM readback/counter correlation.")
