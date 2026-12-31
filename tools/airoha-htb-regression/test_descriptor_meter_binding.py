#!/usr/bin/env python3
"""Static regression checks for AN7581 HTB-to-QDMA descriptor binding.

The meter selection is integrated into the PON TX refactor patch (922), so
patch application order cannot let an earlier standalone TX edit conflict
with the subsequent airoha_dev_xmit_common() conversion.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PATCH = ROOT / "target/linux/airoha/patches-6.18/922-net-airoha-add-AN7581-PON-data-and-control-paths.patch"
src = PATCH.read_text(encoding="utf-8")
added = [line[1:] for line in src.splitlines() if line.startswith("+") and not line.startswith("+++")]

required = [
    "static u8 airoha_qdma_get_tx_meter",
    "queue_mapping = skb_get_queue_mapping(skb)",
    "meter = airoha_qdma_get_tx_meter(dev, queue_mapping, !!ctrl)",
    "qid = airoha_qdma_get_txq(qdma, queue_mapping)",
    "FIELD_PREP(QDMA_ETH_TXMSG_METER_MASK, meter)",
    "FIELD_PREP(QDMA_ETH_TXMSG_NBOQ_MASK, nboq)",
    "nboq = channel;",
    "FIELD_PREP(QDMA_ETH_TXMSG_CHAN_MASK,",
    "return 0x7f;",
    "test_bit(channel, dev->qos_sq_bmap)",
]
missing = [token for token in required if token not in src]
assert not missing, f"HTB meter/PON routing regression: missing {missing}"

assert any("FIELD_PREP(QDMA_ETH_TXMSG_METER_MASK, meter)" in line for line in added)
assert any("meter = airoha_qdma_get_tx_meter(dev, queue_mapping, !!ctrl)" in line for line in added)
assert "-\tqid = airoha_qdma_get_txq(qdma, skb_get_queue_mapping(skb));" in src.splitlines(), (
    "PON TX refactor must explicitly replace the pre-existing queue lookup before selecting meter"
)
assert "@@ -902,6 +902,13 @@" in src, "RX descriptor register hunk counts must be exact"
assert not (ROOT / "target/linux/airoha/patches-6.18/194-01-net-airoha-bind-htb-meter-to-tx-descriptor.patch").exists(), (
    "standalone early TX patch must remain removed; meter selection belongs after PON TX refactor"
)
print("PASS: HTB queue mapping selects descriptor METER in the PON TX refactor")
print("PASS: PON CHAN/NBOQ continue to carry T-CONT independently of HTB meter")
print("NOTE: silicon meter-index semantics and actual shaping still require hardware validation.")
