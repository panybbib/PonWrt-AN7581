#!/usr/bin/env python3
"""Static regression checks for AN7581 HTB-to-QDMA descriptor binding.

These checks validate patch intent and queue-field separation. They do not
prove silicon meter selection; that still requires controlled traffic tests.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PATCH = ROOT / "target/linux/airoha/patches-6.18/194-01-net-airoha-bind-htb-meter-to-tx-descriptor.patch"
src = PATCH.read_text(encoding="utf-8")

required = [
    "static u8 airoha_qdma_get_tx_meter",
    "queue_mapping = skb_get_queue_mapping(skb)",
    "meter = airoha_qdma_get_tx_meter(dev, queue_mapping, !!ctrl)",
    "qid = airoha_qdma_get_txq(qdma, queue_mapping)",
    "FIELD_PREP(QDMA_ETH_TXMSG_METER_MASK, meter)",
    "channel = FIELD_GET(AIROHA_PON_QDMA_TCONT_MASK, pon_tag)",
    "nboq = channel;",
    "return 0x7f;",
    "test_bit(channel, dev->qos_sq_bmap)",
]
missing = [token for token in required if token not in src]
assert not missing, f"HTB meter/PON descriptor mapping regression: missing {missing}"

assert "gwan_prepare_tx_message()" not in src, (
    "patch must not refer to a non-existent gwan_prepare_tx_message() helper"
)
print("PASS: HTB virtual queue selects meter; PON CHAN/NBOQ remain T-CONT")
print("NOTE: silicon meter-index semantics and actual shaping require hardware validation.")
