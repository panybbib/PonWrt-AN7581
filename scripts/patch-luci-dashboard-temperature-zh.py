#!/usr/bin/env python3
"""Ensure the Dashboard temperature UI has complete Simplified Chinese strings."""
import json
import re
import sys
from pathlib import Path

PO = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(
    "feeds/luci/modules/luci-mod-dashboard/po/zh_Hans/dashboard.po"
)

TRANSLATIONS = {
    "Temperatures": "温度",
    "Temperature": "温度",
    "Temperature history": "温度历史",
    "Component": "部件",
    "Sensor": "传感器",
    "No supported temperature sensors found": "未找到受支持的温度传感器",
    "Processor temperature unavailable": "处理器温度不可用",
    "Temperature temporarily unavailable": "温度暂时不可用",
    "Some temperature sensors are unavailable": "部分温度传感器暂不可用",
    "Selected temperature sensors are unavailable": "所选温度传感器不可用",
    "Reading age: %d seconds": "数据读取时间：%d 秒前",
    "Select at least one sensor.": "请至少选择一个传感器。",
    "Select no more than %d sensors.": "最多只能选择 %d 个传感器。",
    "Unavailable": "不可用",
    "CPU": "CPU",
    "SoC": "SoC",
    "Wi-Fi": "无线网络",
    "NPU": "NPU",
    "GPU": "GPU",
    "Ethernet": "以太网",
    "Storage": "存储",
    "System": "系统",
}

def main():
    if not PO.is_file():
        raise SystemExit(f"Dashboard Chinese translation file not found: {PO}")

    text = PO.read_text(encoding="utf-8")
    blocks = re.split(r"(\n[ \t]*\n)", text)
    seen = set()
    changed = set()

    for index in range(0, len(blocks), 2):
        block = blocks[index]
        match = re.search(r'^msgid "((?:\\.|[^"\\])*)"$', block, re.M)
        if not match:
            continue
        msgid = json.loads('"' + match.group(1) + '"')
        if msgid not in TRANSLATIONS:
            continue

        seen.add(msgid)
        translation = TRANSLATIONS[msgid]
        wanted = json.dumps(translation, ensure_ascii=False)
        msgstr = re.search(r'^msgstr "(.*)"$', block, re.M)
        if not msgstr:
            raise SystemExit(f"Malformed PO entry for {msgid!r}")

        current = json.loads('"' + msgstr.group(1) + '"')
        if current != translation:
            block = block[:msgstr.start()] + "msgstr " + wanted + block[msgstr.end():]
            blocks[index] = block
            changed.add(msgid)

    missing = sorted(set(TRANSLATIONS) - seen)
    if missing:
        additions = []
        for msgid in missing:
            additions.append(
                "msgid " + json.dumps(msgid, ensure_ascii=False) + "\n"
                "msgstr " + json.dumps(TRANSLATIONS[msgid], ensure_ascii=False)
            )
        text = "".join(blocks).rstrip() + "\n\n" + "\n\n".join(additions) + "\n"
        changed.update(missing)
    else:
        text = "".join(blocks)

    PO.write_text(text.rstrip() + "\n", encoding="utf-8")

    final_text = PO.read_text(encoding="utf-8")
    for msgid, translation in TRANSLATIONS.items():
        expected = (
            "msgid " + json.dumps(msgid, ensure_ascii=False) + "\n"
            "msgstr " + json.dumps(translation, ensure_ascii=False)
        )
        if expected not in final_text:
            raise SystemExit(f"Translation verification failed: {msgid!r}")

    print(f"[Dashboard i18n] verified {len(TRANSLATIONS)} strings; updated {len(changed)}")

if __name__ == "__main__":
    main()
