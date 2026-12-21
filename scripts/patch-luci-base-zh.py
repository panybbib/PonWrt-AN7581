#!/usr/bin/env python3
"""Complete Simplified Chinese translations for LuCI's odhcpd-generated IPv6 status."""
from pathlib import Path
import json
import re
import sys

TRANSLATIONS = {
    "Self-generated IPv6 Addresses": "自行生成的 IPv6 地址",
    "No self-generated addresses found": "未发现自行生成的地址",
}


def decode_po_string(value):
    return json.loads(value)


def encode_po_string(value):
    return json.dumps(value, ensure_ascii=False)


def update_entry(block, msgid, translation):
    """Replace msgstr and any continuation lines in one matching PO entry."""
    lines = block.splitlines(keepends=True)
    msgid_pattern = re.compile(r'^msgid ("(?:\\.|[^"\\])*")\s*$')

    parsed_msgid = None
    for line in lines:
        match = msgid_pattern.match(line.rstrip("\r\n"))
        if match:
            parsed_msgid = decode_po_string(match.group(1))
            break

    if parsed_msgid != msgid:
        return block, False

    msgstr_index = next(
        (i for i, line in enumerate(lines) if line.startswith("msgstr ")),
        None,
    )
    if msgstr_index is None:
        raise SystemExit(f"PO entry has no msgstr for {msgid!r}")

    end = msgstr_index + 1
    while end < len(lines) and lines[end].startswith('"'):
        end += 1

    lines[msgstr_index:end] = [
        "msgstr " + encode_po_string(translation) + "\n"
    ]
    return "".join(lines), True


def entry_msgid(block):
    for line in block.splitlines():
        match = re.match(r'^msgid ("(?:\\.|[^"\\])*")$', line)
        if match:
            return decode_po_string(match.group(1))
    return None


def entry_msgstr(block):
    lines = block.splitlines()
    for index, line in enumerate(lines):
        if line.startswith("msgstr "):
            value = decode_po_string(line[len("msgstr "):])
            index += 1
            while index < len(lines) and lines[index].startswith('"'):
                value += decode_po_string(lines[index])
                index += 1
            return value
    return None


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: patch-luci-base-zh.py <luci-feed-directory>")

    po = Path(sys.argv[1]) / "modules/luci-base/po/zh_Hans/base.po"
    if not po.is_file():
        raise SystemExit(f"missing LuCI Simplified Chinese catalogue: {po}")

    original = po.read_text(encoding="utf-8")
    blocks = re.split(r"(\n[ \t]*\n)", original)
    seen = {msgid: 0 for msgid in TRANSLATIONS}
    updated = set()

    for index in range(0, len(blocks), 2):
        block = blocks[index]
        for msgid, translation in TRANSLATIONS.items():
            block, matched = update_entry(block, msgid, translation)
            if matched:
                seen[msgid] += 1
                updated.add(msgid)
        blocks[index] = block

    duplicates = [msgid for msgid, count in seen.items() if count > 1]
    if duplicates:
        raise SystemExit("duplicate PO entries: " + ", ".join(duplicates))

    missing = [msgid for msgid, count in seen.items() if count == 0]
    if missing:
        additions = [
            "msgid " + encode_po_string(msgid) + "\n"
            "msgstr " + encode_po_string(TRANSLATIONS[msgid])
            for msgid in missing
        ]
        text = "".join(blocks).rstrip() + "\n\n" + "\n\n".join(additions) + "\n"
        updated.update(missing)
    else:
        text = "".join(blocks)

    verified = {msgid: 0 for msgid in TRANSLATIONS}
    for block in re.split(r"\n[ \t]*\n", text):
        msgid = entry_msgid(block)
        if msgid not in TRANSLATIONS:
            continue
        if entry_msgstr(block) != TRANSLATIONS[msgid]:
            raise SystemExit(f"translation verification failed: {msgid}")
        verified[msgid] += 1

    invalid = [msgid for msgid, count in verified.items() if count != 1]
    if invalid:
        raise SystemExit("translation entry count invalid: " + ", ".join(invalid))

    po.write_text(text, encoding="utf-8")
    print(f"[LuCI i18n] verified {len(TRANSLATIONS)} strings; updated {len(updated)}")


if __name__ == "__main__":
    main()
