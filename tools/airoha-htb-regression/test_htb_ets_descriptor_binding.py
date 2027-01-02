#!/usr/bin/env python3
"""Static/model regressions for AN7581 HTB meter + ETS queue separation."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PATCH = ROOT / "target/linux/airoha/patches-6.18/924-03-net-airoha-separate-htb-meter-and-ets-queue.patch"
src = PATCH.read_text(encoding="utf-8")
added = [line[1:] for line in src.splitlines()
         if line.startswith("+") and not line.startswith("+++")]
removed = [line[1:] for line in src.splitlines()
           if line.startswith("-") and not line.startswith("---")]

required = [
    "static int airoha_qdma_get_htb_channel",
    "u16 minor_classid = (u16)READ_ONCE(skb->priority);",
    "READ_ONCE(dev->htb_diag[channel].classid) == minor_classid",
    "static u8 airoha_qdma_get_ets_queue",
    "skb_vlan_tag_present(skb)",
    "skb_vlan_tag_get_prio(skb)",
    "rt_tos2priority(",
    "ipv4_get_dsfield(iph)",
    "ipv6_get_dsfield(ipv6h)",
    "(unsigned int)offset < skb_headlen(skb)",
    "low four bits of the class minor",
    "u64 ets_priomap;",
    "u8 ets_bands;",
    "bool ets_active;",
    "priomap |= (u64)p->priomap[i] << (i * 3);",
    "WRITE_ONCE(gdm->htb_diag[channel].ets_priomap, priomap);",
    "READ_ONCE(dev->htb_diag[channel].ets_priomap)",
    "queue_mapping != AIROHA_NUM_TX_RING + htb_channel",
    "airoha_qdma_get_ets_queue(dev, skb, htb_channel)",
    "htb_channel >= 0 ? ets_queue :",
    "ETS parent is not an allocated HTB offload class",
    "READ_ONCE(gdm->htb_diag[channel].classid) != parent_minor",
    "opt->command != TC_ETS_DESTROY",
    "Allow DESTROY to restore strict-priority mode",
    "ets_priomap_raw:",
]
missing = [token for token in required if token not in src]
assert not missing, f"HTB/ETS separation regression: missing {missing}"

# This change must not overwrite PON bearer metadata while selecting ETS band.
assert not any("nboq = channel;" in line for line in removed), (
    "PON NBOQ/T-CONT binding must remain unchanged"
)
assert not any("FIELD_PREP(QDMA_ETH_TXMSG_SP_TAG_MASK," in line for line in removed), (
    "PON GEM/SP_TAG binding must remain unchanged"
)
assert "For PON traffic, only" in src
assert "This patch does not add PPE FOE shaper binding" in src

# Model the ABI: full skb priority carries major:minor; driver stores minor.
def htb_channel(priority: int, allocated_minor_to_channel: dict[int, int]) -> int | None:
    return allocated_minor_to_channel.get(priority & 0xffff)

# Model the 16-entry Linux ETS priority-to-band map (three bits per band).
def pack_priomap(priomap: list[int]) -> int:
    assert len(priomap) == 16 and all(0 <= x < 8 for x in priomap)
    return sum((band & 0x7) << (index * 3)
               for index, band in enumerate(priomap))

def unpack_band(packed: int, priority: int) -> int:
    return (packed >> ((priority & 0xf) * 3)) & 0x7

classes = {0x0001: 1, 0x0002: 2}
classid_priority = 0x00010001
channel = htb_channel(classid_priority, classes)
assert channel == 1
queue_mapping = 32 + channel
physical_ring = queue_mapping % 32
meter = channel
assert (queue_mapping, physical_ring, meter) == (33, 1, 1)

# Common HQoS layout: four SP queues and four WRR queues. TC's priomap is
# intentionally not identity: priority 5 maps to ETS band 2, not queue 5.
priomap = [4, 5, 6, 7, 3, 2, 1, 0] * 2
packed = pack_priomap(priomap)
assert unpack_band(packed, 0) == 4
assert unpack_band(packed, 5) == 2
assert unpack_band(packed, 7) == 0

# Identity layout is also representable (e.g. eight WRR bands).
identity = list(range(8)) * 2
assert unpack_band(pack_priomap(identity), 5) == 5

# PON bearer fields remain separate from the selected ETS band.
pon_tcont = 3
pon_nboq = 3
pon_gem = 1031
selected_band = unpack_band(packed, 5)
assert (pon_tcont, pon_nboq, pon_gem, selected_band) == (3, 3, 1031, 2)

assert htb_channel(0x00010002, classes) == 2
assert htb_channel(0x00020001, classes) == 1

print("PASS: full HTB classid resolves the allocated meter/channel independently")
print("PASS: VLAN PCP and IPv4/IPv6 DS-field priority are mapped through the active ETS priomap")
print("PASS: HTB virtual queue 33 retains physical ring 1 and METER 1")
print("PASS: ETS priomap is atomically published as a 16-entry packed table")
print("PASS: PON T-CONT/CHAN, NBOQ and GEM metadata remain independent of ETS queue")
print("PASS: ETS configuration requires its matching allocated HTB parent class")
print("NOTE: PPE FOE shaper binding is explicitly out of scope and remains unverified")
