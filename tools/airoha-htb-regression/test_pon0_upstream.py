#!/usr/bin/env python3
"""Static regression checks for AN7581 pon0 upstream HTB mapping.

Run from the repository root:
    python3 tools/airoha-htb-regression/test_pon0_upstream.py
These checks validate patch-series invariants; they do not replace on-device
TRTCM readback and traffic-counter verification.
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

dts = need(DTS, "data-path = <&gdm2>;", "airoha,pon-data-path;")
pon_flow = need(PATCH / "925-net-airoha-add-PON-PPE-offload-metadata.patch",
                "airoha_ppe_pon_select_flow", "AIROHA_PON_QDMA_TCONT_MASK",
                "FIELD_PREP(AIROHA_FOE_IB2_NBQ, channel)")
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

# The board attaches PON to GDM2; GDM2 is WAN-side and therefore QDMA1.
assert "data-path = <&gdm2>;" in dts
assert "airoha,pon-data-path;" in dts
# Current bearer channel 1 maps to HTB class 1:1 and hardware qid 33.
assert "TC_H_MIN(opt->classid) % AIROHA_NUM_QOS_CHANNELS" in htb
assert "AIROHA_NUM_TX_RING + channel" in htb
assert "FIELD_GET(AIROHA_PON_QDMA_TCONT_MASK" in pon_flow
print("PASS: pon0/GDM2 -> QDMA1; PON T-CONT -> PPE channel; HTB/TRTCM lifecycle invariants")
print("NOTE: runtime proof still requires TRTCM readback and controlled upstream traffic.")
