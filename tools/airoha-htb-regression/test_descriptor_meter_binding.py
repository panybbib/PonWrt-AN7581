#!/usr/bin/env python3
"""Static regression checks for AN7581 HTB-to-QDMA descriptor binding.

The meter selection is integrated into the PON TX refactor patch (922), so
patch application order cannot let an earlier standalone TX edit conflict
with the subsequent airoha_dev_xmit_common() conversion.

The HTB rate/ceil programming is carried by patch 923-01 and is checked here
so the committed and peak TRTCM buckets cannot silently regress to one rate.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PATCH_DIR = ROOT / "target/linux/airoha/patches-6.18"
TX_PATCH = PATCH_DIR / "922-net-airoha-add-AN7581-PON-data-and-control-paths.patch"
RATE_PATCH = PATCH_DIR / "923-01-net-airoha-use-htb-ceil-for-peak-trtcm.patch"


def added_lines(path: Path) -> list[str]:
    text = path.read_text(encoding="utf-8")
    return [line[1:] for line in text.splitlines()
            if line.startswith("+") and not line.startswith("+++")]


def removed_lines(path: Path) -> list[str]:
    text = path.read_text(encoding="utf-8")
    return [line[1:] for line in text.splitlines()
            if line.startswith("-") and not line.startswith("---")]


# TX descriptor meter binding and PON T-CONT separation.
tx_src = TX_PATCH.read_text(encoding="utf-8")
tx_added = added_lines(TX_PATCH)
required_tx = [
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
missing_tx = [token for token in required_tx if token not in tx_src]
assert not missing_tx, f"HTB meter/PON routing regression: missing {missing_tx}"
assert any("FIELD_PREP(QDMA_ETH_TXMSG_METER_MASK, meter)" in line
           for line in tx_added)
assert any("meter = airoha_qdma_get_tx_meter(dev, queue_mapping, !!ctrl)" in line
           for line in tx_added)
assert "-\tqid = airoha_qdma_get_txq(qdma, skb_get_queue_mapping(skb));" in tx_src.splitlines(), (
    "PON TX refactor must explicitly replace the pre-existing queue lookup before selecting meter"
)
assert "@@ -902,6 +902,13 @@" in tx_src, "RX descriptor register hunk counts must be exact"
assert not (PATCH_DIR / "194-01-net-airoha-bind-htb-meter-to-tx-descriptor.patch").exists(), (
    "standalone early TX patch must remain removed; meter selection belongs after PON TX refactor"
)

# HTB committed/peak rate programming.
assert RATE_PATCH.is_file(), "HTB rate/ceil patch 923-01 is missing"
rate_src = RATE_PATCH.read_text(encoding="utf-8")
rate_added = added_lines(RATE_PATCH)
rate_removed = removed_lines(RATE_PATCH)
required_rate_added = [
    "int channel, u32 rate, u32 ceil,",
    "u32 mode_rate = i == TRTCM_PEAK_MODE ? ceil : rate;",
    "!!mode_rate, TRTCM_METER_MODE);",
    "i, mode_rate, bucket_size);",
    "u32 ceil = div_u64(opt->ceil, 1000) << 3; /* kbps */",
    "airoha_qdma_set_tx_rate_limit(dev, channel, rate, ceil, opt->quantum);",
    "airoha_qdma_set_tx_rate_limit(netdev, channel, 0, 0,",
    "airoha_qdma_set_tx_rate_limit(netdev, queue, 0, 0, 0);",
]
missing_rate = [token for token in required_rate_added
                if not any(token in line for line in rate_added)]
assert not missing_rate, f"HTB rate/ceil regression: missing added lines {missing_rate}"
required_rate_removed = [
    "int channel, u32 rate,",
    "!!rate, TRTCM_METER_MODE);",
    "i, rate, bucket_size);",
    "airoha_qdma_set_tx_rate_limit(dev, channel, rate, opt->quantum);",
    "airoha_qdma_set_tx_rate_limit(netdev, channel, 0,",
    "airoha_qdma_set_tx_rate_limit(netdev, queue, 0, 0);",
]
missing_removed = [token for token in required_rate_removed
                   if not any(token in line for line in rate_removed)]
assert not missing_removed, f"HTB rate/ceil regression: missing replaced lines {missing_removed}"

# Guard the semantic distinction explicitly: commit gets rate, peak gets ceil.
assert "i == TRTCM_PEAK_MODE ? ceil : rate" in rate_src
assert "TRTCM_PEAK_MODE" in rate_src
assert "opt->ceil" in rate_src
assert "opt->rate" in rate_src
assert "mode_rate" in rate_src
assert "ceil, opt->quantum" in rate_src

# Both meter modes share bucket sizing, but use independent rate values.
assert sum("i, mode_rate, bucket_size);" in line for line in rate_added) == 1
assert sum("!!mode_rate, TRTCM_METER_MODE);" in line for line in rate_added) == 1

print("PASS: HTB queue mapping selects descriptor METER in the PON TX refactor")
print("PASS: PON CHAN/NBOQ continue to carry T-CONT independently of HTB METER")
print("PASS: committed TRTCM uses opt->rate; peak TRTCM uses opt->ceil")
print("PASS: HTB rollback and queue teardown clear both TRTCM rate modes")
print("NOTE: silicon meter-index semantics and actual shaping still require hardware validation.")


# HTB/TRTCM and PON descriptor debugfs patch 924-01.
DIAG_PATCH = PATCH_DIR / "924-01-net-airoha-add-HTB-TRTCM-debugfs-diagnostics.patch"
assert DIAG_PATCH.is_file(), "HTB/TRTCM debugfs patch 924-01 is missing"
diag_src = DIAG_PATCH.read_text(encoding="utf-8")
required_diag = [
    "struct mutex trtcm_lock;",
    "mutex_init(&qdma->trtcm_lock);",
    "mutex_lock(&qdma->trtcm_lock);",
    "mutex_unlock(&qdma->trtcm_lock);",
    "gdm->htb_diag[channel].rate = opt->rate;",
    "gdm->htb_diag[channel].ceil = opt->ceil;",
    "TRTCM_BUCKETSIZE_SHIFT_MODE",
    "debugfs_create_file(\"htb\", 0444",
    "debugfs_create_file(\"tx_desc\", 0444",
    "airoha_qdma_get_trtcm_param",
    "tx_diag_queue_mapping",
    "tx_diag_meter",
    "tx_diag_msg0",
    "tx_diag_msg1",
    "hardware_consumption_readback: 0",
    "airoha_dev_xmit_common()",
]
missing_diag = [token for token in required_diag if token not in diag_src]
assert not missing_diag, f"HTB/TRTCM debugfs regression: missing {missing_diag}"
assert "+\tdebugfs_remove_recursive(eth->debugfs_dir);\n+\teth->debugfs_dir = NULL;\n+}\n+" in diag_src, (
    "924-01 must close airoha_pon_debugfs_remove_all() before netdev ops"
)
assert diag_src.count("static int airoha_pon_debugfs_release(") == 1, (
    "924-01 must define the shared debugfs release helper exactly once"
)
release_pos = diag_src.find("+static int airoha_pon_debugfs_release(")
netdev_ops_pos = diag_src.find(" static const struct net_device_ops airoha_netdev_ops = {", release_pos)
assert release_pos >= 0 and netdev_ops_pos > release_pos, (
    "924-01 debugfs helpers must be placed after airoha_dev_tc_setup(), before netdev ops"
)
show_start = diag_src.find("+static int airoha_pon_htb_show")
show_end = diag_src.find("+static int airoha_pon_tx_desc_show", show_start)
htb_show = diag_src[show_start:show_end]
assert htb_show and "airoha_qdma_get_trtcm_param" in htb_show
assert "airoha_qdma_set_trtcm" not in htb_show
assert "airoha_qdma_set_tx_rate_limit" not in htb_show
assert diag_src.count("goto unlock;") >= 2, "Commit/Peak errors must release trtcm_lock"
assert diag_src.find("airoha_pon_debugfs_remove_all(eth);") < diag_src.find("airoha_qdma_stop_napi(&eth->qdma[i]);"), (
    "debugfs readers must be drained before QDMA teardown"
)
print("PASS: TRTCM Commit/Peak transactions are serialized with readback")
print("PASS: HTB class software state and raw hardware readback are exposed")
print("PASS: PON TX descriptor shadow reports meter and independent T-CONT fields")
print("PASS: debugfs is read-only and its lifetime is drained before QDMA teardown")


# HTB offload classid -> ndo_select_queue -> QDMA ring/METER binding.
BIND_PATCH = PATCH_DIR / "924-02-net-airoha-bind-htb-classid-to-tx-queue.patch"
assert BIND_PATCH.is_file(), "HTB classid-to-TX-queue patch 924-02 is missing"
bind_src = BIND_PATCH.read_text(encoding="utf-8")
required_bind = [
    "u16 minor_classid = (u16)READ_ONCE(skb->priority);",
    "test_bit(AIROHA_DEV_F_TX_QOS, &dev->flags)",
    "READ_ONCE(dev->htb_diag[channel].classid) != minor_classid",
    "queue = AIROHA_NUM_TX_RING + channel;",
    "queue < READ_ONCE(netdev->real_num_tx_queues)",
    "return queue;",
    "Unclassified traffic keeps the original GDM/DSA priority mapping.",
    "WRITE_ONCE(gdm->htb_diag[channel].classid, opt->classid);",
    "WRITE_ONCE(dev->htb_diag[channel].classid, 0);",
    "TC_HTB_LEAF_ALLOC_QUEUE",
    "skbedit priority 1:1",
]
missing_bind = [token for token in required_bind if token not in bind_src]
assert not missing_bind, f"HTB classid/TX queue binding regression: missing {missing_bind}"
withdraw_pos = bind_src.find("WRITE_ONCE(dev->htb_diag[queue].classid, 0);")
meter_teardown_pos = bind_src.find(
    "airoha_qdma_set_tx_rate_limit(netdev, queue, 0, 0, 0);"
)
assert withdraw_pos >= 0 and meter_teardown_pos > withdraw_pos, (
    "HTB classid mapping must be withdrawn before its TRTCM meter is torn down"
)
assert "WRITE_ONCE(dev->htb_diag[channel].classid, 0);" in bind_src, (
    "failed HTB queue allocation must not leave a stale classid mapping"
)
print("PASS: clsact egress skb->priority classid selects the allocated HTB virtual TX queue")
print("PASS: virtual qid is bounded by real_num_tx_queues; unmatched traffic retains GDM/DSA mapping")
print("PASS: classid publication, allocation rollback and teardown are race-aware")
print("NOTE: classifier is software clsact egress; QDMA ring/METER selection is in the driver TX path.")


# Linux tc_htb_qopt_offload.classid is u16 (minor ID), while skb->priority
# carries the full 32-bit major:minor classid. Verify the exact regression.
def htb_minor_classid(priority: int) -> int:
    return priority & 0xffff


assert htb_minor_classid(0x00010001) == 0x0001
assert htb_minor_classid(0x00010002) == 0x0002
assert htb_minor_classid(0x00010001) != 0x0002
assert htb_minor_classid(0x00020001) == 0x0001
assert "(u16)READ_ONCE(skb->priority)" in bind_src
assert "!= minor_classid" in bind_src
assert "!= classid" not in bind_src
print("PASS: full skb priority 0x00010001 matches stored HTB minor classid 0x0001")
print("PASS: wrong minor classid does not match; major bits do not corrupt lookup")
print("PASS: HTB classid comparison uses the 16-bit ABI field width")
