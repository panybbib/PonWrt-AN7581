#!/usr/bin/env python3
"""Static regression checks for AN7581 HTB-to-QDMA descriptor binding.

These checks validate the current Sync kernel source layout and ensure the
HTB virtual queue selects the descriptor meter without rewriting the existing
CHAN/QUEUE/NBOQ routing fields. They do not prove silicon meter selection.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PATCH = ROOT / "target/linux/airoha/patches-6.18/194-01-net-airoha-bind-htb-meter-to-tx-descriptor.patch"
src = PATCH.read_text(encoding="utf-8")
added = [line[1:] for line in src.splitlines() if line.startswith("+") and not line.startswith("+++")]

required = [
    "static u8 airoha_qdma_get_tx_meter",
    "queue_mapping = skb_get_queue_mapping(skb)",
    "meter = airoha_qdma_get_tx_meter(dev, queue_mapping)",
    "qid = airoha_qdma_get_txq(qdma, queue_mapping)",
    "FIELD_PREP(QDMA_ETH_TXMSG_METER_MASK, meter)",
    "return 0x7f;",
    "test_bit(channel, dev->qos_sq_bmap)",
    "FIELD_PREP(QDMA_ETH_TXMSG_CHAN_MASK,",
    "FIELD_PREP(QDMA_ETH_TXMSG_QUEUE_MASK,",
    "FIELD_PREP(QDMA_ETH_TXMSG_NBOQ_MASK, dev->nbq)",
]
missing = [token for token in required if token not in src]
assert not missing, f"HTB meter/QDMA routing regression: missing {missing}"

assert not any("QDMA_ETH_TXMSG_CHAN_MASK" in line or
               "QDMA_ETH_TXMSG_QUEUE_MASK" in line or
               "QDMA_ETH_TXMSG_NBOQ_MASK" in line
               for line in added), "patch must not rewrite CHAN/QUEUE/NBOQ routing fields"
assert any("FIELD_PREP(QDMA_ETH_TXMSG_METER_MASK, meter)" in line for line in added)
assert any("FIELD_PREP(QDMA_ETH_TXMSG_METER_MASK, 0x7f)" in line
           for line in src.splitlines() if line.startswith("-"))
print("PASS: HTB virtual queue selects descriptor meter; existing CHAN/QUEUE/NBOQ mapping is unchanged")
print("NOTE: silicon meter-index semantics and actual shaping require hardware validation.")
