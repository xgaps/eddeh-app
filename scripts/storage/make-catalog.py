#!/usr/bin/env python3
"""Writes Sources/Eddeh/Tools/Storage/StorageCatalogData.swift from
catalog.json, so the app carries the catalog inside its binary (the
package has no resources).

  python3 scripts/storage/make-catalog.py

Run it after every change to catalog.json and commit both files.
"""
import json
import os

HERE = os.path.dirname(os.path.abspath(__file__))
SOURCE = os.path.join(HERE, "catalog.json")
TARGET = os.path.normpath(os.path.join(HERE, "../../Sources/Eddeh/Tools/Storage/StorageCatalogData.swift"))

HEAD = '''// Written by scripts/storage/make-catalog.py from scripts/storage/catalog.json.
// Don't edit: change catalog.json and run the script.

/// What Storage knows about where space goes, as JSON. StorageCatalog
/// reads it once.
enum StorageCatalogData {
    static let json = #"""
'''
TAIL = '''
"""#
}
'''


def compact(catalog):
    """The catalog with one group, kind, rule set, root and item a line."""
    def one(value):
        return json.dumps(value, ensure_ascii=False, separators=(", ", ": "))

    def rows(values):
        return "[\n" + ",\n".join("  " + one(v) for v in values) + "\n ]"

    def named(values):
        return "{\n" + ",\n".join("  %s: %s" % (one(k), one(v)) for k, v in values.items()) + "\n }"

    parts = []
    for key, value in catalog.items():
        body = rows(value) if isinstance(value, list) else named(value)
        parts.append(" %s: %s" % (one(key), body))
    return "{\n" + ",\n".join(parts) + "\n}"


def main():
    with open(SOURCE) as handle:
        catalog = json.load(handle)
    catalog.pop("note", None)
    text = compact(catalog)
    assert json.loads(text) == catalog
    # Inside #"""…"""# only these two could end the string or start an escape.
    assert '"""#' not in text and "\\#" not in text
    os.makedirs(os.path.dirname(TARGET), exist_ok=True)
    with open(TARGET, "w") as handle:
        handle.write(HEAD + text + TAIL)
    print("%s: %d items, %d bytes" % (os.path.relpath(TARGET, os.path.join(HERE, "../..")),
                                      len(catalog["items"]), len(text.encode())))


if __name__ == "__main__":
    main()
