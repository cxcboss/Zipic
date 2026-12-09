#!/usr/bin/env python3
"""Check string-key parity, format placeholders and shipped language resources."""
import json, pathlib, re, subprocess, sys
root = pathlib.Path(__file__).resolve().parent.parent
path = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else root / "Sources/TuyaCore/Resources"
languages = ("zh-Hans", "zh-Hant", "en")
tables = {
    lang: json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", str(path / (lang + ".lproj") / "Localizable.strings")]))
    for lang in languages
}
base = tables["zh-Hans"]
for lang, table in tables.items():
    assert table.keys() == base.keys(), (lang, table.keys() ^ base.keys())
    for key, value in table.items():
        assert value.strip() and value.count("%@") == base[key].count("%@"), (lang, key)
        assert "%" not in value.replace("%@", ""), (lang, key)
for source in (root / "Sources").rglob("*.swift"):
    for key in re.findall(r'ZipicL10n\.(?:string|format)\("([^"]+)"', source.read_text()):
        assert key in base, (source.name, key)
assert [tables[x]["app.name"] for x in languages] == ["图缩", "圖縮", "Zipic"]
print(f"{len(base)} keys × {len(languages)} native localizations; references and placeholders verified.")
