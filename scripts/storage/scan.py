#!/usr/bin/env python3
"""What takes the space on this Mac, grouped by what it is.

The reference for Eddeh's Storage scan (Sources/Eddeh/Tools/Storage): the
same catalog (catalog.json), the same steps, in plain Python, so the
catalog and the rules can be tried without building the app.

It only reads. It lists folders and adds up file sizes; it opens no file
but apps' Info.plist, and writes nothing unless --json names a file.

  python3 scripts/storage/scan.py                 a table
  python3 scripts/storage/scan.py --json out.json everything, as the app keeps it
  python3 scripts/storage/scan.py --home DIR      a made-up home folder (tests)

Without Full Disk Access for the program that runs it (the terminal), it
stays out of every place macOS would ask about or refuse (other apps'
containers, Mail, Messages, Photos, Desktop, Documents, Downloads) and
says what it left out. --folders adds Desktop, Documents and Downloads.
Python 3.9 or later, nothing to install.
"""
import argparse
import ctypes
import ctypes.util
import fnmatch
import glob
import json
import os
import plistlib
import re
import struct
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
PROMPTING_FOLDERS = ("Desktop", "Documents", "Downloads")
TEAM_PREFIX = re.compile(r"^[A-Z0-9]{10}\.")
UPDATER_ENDINGS = (".shipit", "-updater")
WEAK_WORDS = {"app", "mac", "macos", "osx", "desktop", "client", "helper", "agent", "launcher", "ios", "shared"}
CATEGORY_PREFIX = "public.app-category."
# A file this large or larger is asked whether it is an APFS clone.
CLONE_CHECK_FROM = 16384
# The CACHEDIR.TAG signature (bford.info/cachedir), and what Cargo and
# Swift Package Manager write under it: only theirs say "this is a build".
CACHEDIR_SIGNATURE = b"Signature: 8a477f597d28d172789f06886806bc55"
BUILD_TOOL_TAGS = (b"cargo", b"Swift Package Manager")


class _AttrList(ctypes.Structure):
    _fields_ = [("bitmapcount", ctypes.c_ushort), ("reserved", ctypes.c_ushort),
                ("commonattr", ctypes.c_uint32), ("volattr", ctypes.c_uint32), ("dirattr", ctypes.c_uint32),
                ("fileattr", ctypes.c_uint32), ("forkattr", ctypes.c_uint32)]


class Clones:
    """Which files are APFS clones of each other (a Finder duplicate, a
    copy made with cp -c, pnpm's packages): they share their blocks, so
    the space counts once. getattrlist's extended common attributes give
    a file's clone id and whether it still shares all its blocks
    (sys/attr.h: ATTR_CMNEXT_CLONEID, ATTR_CMNEXT_EXT_FLAGS,
    EF_SHARES_ALL_BLOCKS; they come back in the fork group). Anywhere
    else than on a Mac, or where the volume can't say, nothing is a
    clone."""
    CLONE_ID = 0x00000100
    EXT_FLAGS = 0x00000200
    SHARES_ALL_BLOCKS = 0x00000040
    OPTIONS = 0x00000001 | 0x00000020  # FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED

    def __init__(self):
        self.call = None
        if sys.platform == "darwin":
            try:
                libc = ctypes.CDLL(ctypes.util.find_library("c"), use_errno=True)
                self.call = libc.getattrlist
                self.call.argtypes = [ctypes.c_char_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.c_uint32]
                self.call.restype = ctypes.c_int
            except (OSError, AttributeError):
                self.call = None
        self.wanted = _AttrList(5, 0, 0, 0, 0, 0, self.CLONE_ID | self.EXT_FLAGS)
        self.buffer = ctypes.create_string_buffer(32)

    def identity(self, path):
        """The clone id of a file that shares every block with another,
        else None."""
        if not self.call:
            return None
        if self.call(os.fsencode(path), ctypes.byref(self.wanted), self.buffer, 32, self.OPTIONS) != 0:
            return None
        length, clone, flags = struct.unpack_from("<IQQ", self.buffer.raw)
        if length < 20 or not flags & self.SHARES_ALL_BLOCKS:
            return None
        return clone


class Scan:
    def __init__(self, catalog, home, system_roots=True, full_access=None, folders=False):
        self.catalog = catalog
        self.home = os.path.abspath(home)
        self.system_roots = system_roots
        self.full = self.has_full_access() if full_access is None else full_access
        self.folders = folders or self.full
        self.items = {}          # id -> item
        self.units = []          # what gets walked
        self.claimed = set()     # every place the catalog names, walked or not
        self.left_out = []       # names of what needs Full Disk Access
        self.seen_links = set()  # (device, inode) of files with more than one name
        self.seen_clones = set() # (device, clone id) of APFS clones
        self.clones = Clones()
        self.clone_bytes = 0     # what clones would have added a second time
        self.now = time.time()
        self.files = 0
        self.denied = 0
        self.by_bundle = {}
        self.by_name = {}
        self.apple_names = set() # Apple's folders that don't carry a com.apple name
        self.containers_left_out = False
        self.apps = {}           # bundle id (lower) -> {name, path, bundle}
        self.app_names = {}      # name (lower) -> bundle id (lower)

    # -- paths ---------------------------------------------------------

    def expand(self, path):
        if path.startswith("$TMPDIR"):
            tmp = os.environ.get("TMPDIR") if self.system_roots else None
            if not tmp:
                return None
            return os.path.normpath(os.path.join(tmp, path[len("$TMPDIR"):].lstrip("/")))
        if path == "~":
            return self.home
        if path.startswith("~/"):
            return os.path.join(self.home, path[2:])
        return path if self.system_roots else None

    def has_full_access(self):
        """Reading this file is refused, with no question asked, unless the
        program has Full Disk Access."""
        probe = os.path.join(self.home, "Library/Application Support/com.apple.TCC/TCC.db")
        try:
            with open(probe, "rb") as handle:
                handle.read(1)
            return True
        except OSError:
            return False

    # -- the catalog ---------------------------------------------------

    def kind(self, item, key):
        """A part's name, what it is and whether it can go: the shared
        kind, with the item's own words over it."""
        if key.startswith("b:"):
            return {"name": key[2:], "clear": item.get("clear", "keep"), "what": item.get("what", "")}
        merged = dict(self.catalog["kinds"].get(key, {}))
        merged.update(item.get("kinds", {}).get(key, {}))
        return merged

    def rules(self, spec):
        if not spec:
            return []
        if isinstance(spec, list):
            return spec
        found = []
        for name in spec.split("+"):
            found += self.catalog["rules"][name]
        return found

    def item(self, ident, **fields):
        if ident not in self.items:
            entry = {"id": ident, "name": ident, "group": "other", "about": "", "parts": {}}
            entry.update(fields)
            self.items[ident] = entry
        return self.items[ident]

    def load_items(self):
        for spec in self.catalog["items"]:
            entry = self.item(spec["id"], **{k: v for k, v in spec.items() if k not in ("places", "id")})
            for bundle in spec.get("bundles", []):
                self.by_bundle[bundle.lower()] = entry["id"]
            for name in spec.get("names", []):
                self.by_name[name.lower()] = entry["id"]

    def register(self, path):
        """Notes an app: its bundle id, the names its folders may carry and
        its App Store category, from its Info.plist. Returns the bundle id."""
        info = {}
        try:
            with open(os.path.join(path, "Contents/Info.plist"), "rb") as handle:
                info = plistlib.load(handle)
        except Exception:
            pass
        title = os.path.basename(path)[:-4]
        bundle = str(info.get("CFBundleIdentifier") or "").lower() or "app." + title.lower()
        if bundle not in self.apps:
            category = str(info.get("LSApplicationCategoryType") or "").lower()
            if category.startswith(CATEGORY_PREFIX):
                category = category[len(CATEGORY_PREFIX):]
            if category.endswith("-games"):
                category = "games"
            self.apps[bundle] = {"name": title, "path": path, "bundle": bundle, "category": category}
        self.app_names.setdefault(title.lower(), bundle)
        for key in ("CFBundleName", "CFBundleDisplayName", "CFBundleExecutable"):
            other = str(info.get(key) or "").lower()
            if len(other) >= 3 and other not in WEAK_WORDS:
                self.app_names.setdefault(other, bundle)
        return bundle

    def index_apps(self):
        roots = [os.path.join(self.home, "Applications")]
        if self.system_roots:
            roots += ["/Applications", "/Applications/Utilities", "/System/Applications",
                      "/System/Applications/Utilities"]
        for root in roots:
            for name in self.names_in(root):
                path = os.path.join(root, name)
                if name.endswith(".app"):
                    self.register(path)
                elif os.path.isdir(path) and not os.path.islink(path):
                    # A folder of apps (a suite's folder, Setapp).
                    for inner in self.names_in(path):
                        if inner.endswith(".app"):
                            self.register(os.path.join(path, inner))

    @staticmethod
    def names_in(folder):
        try:
            return sorted(os.listdir(folder))
        except OSError:
            return []

    def app_item(self, bundle):
        """The item for an installed app: the catalog's if it knows the app
        by its bundle id or by its name, else one of its own."""
        app = self.apps[bundle]
        ident = self.by_bundle.get(bundle) or self.by_name.get(app["name"].lower())
        if ident:
            entry = self.items[ident]
        else:
            category = app.get("category", "")
            entry = self.item("app:" + bundle, name=app["name"],
                              group=self.catalog.get("categoryGroups", {}).get(category, "apps"),
                              about=self.catalog.get("categories", {}).get(category, ""))
        entry.setdefault("app", app["path"])
        return entry

    def owner(self, folder):
        """Whose data a folder in Application Support, Caches, Containers
        and the like is, from its name."""
        name = folder
        if name.endswith(".savedState"):
            name = name[:-len(".savedState")]
        name = TEAM_PREFIX.sub("", name)
        if name.startswith("group."):
            name = name[len("group."):]
        for ending in UPDATER_ENDINGS:
            # An app's updater keeps its downloads beside the app's own cache.
            if name.lower().endswith(ending) and len(name) > len(ending):
                name = name[:-len(ending)]
        key = name.lower()
        if key in self.by_bundle:
            return self.items[self.by_bundle[key]]
        if key in self.by_name:
            return self.items[self.by_name[key]]
        if key in self.apps:
            return self.app_item(key)
        if key in self.app_names:
            return self.app_item(self.app_names[key])
        # A helper or extension: com.vendor.App.Helper belongs to com.vendor.App.
        best = None
        for bundle in list(self.by_bundle) + list(self.apps):
            if key.startswith(bundle + ".") and (best is None or len(bundle) > len(best)):
                best = bundle
        if best:
            return self.items[self.by_bundle[best]] if best in self.by_bundle else self.app_item(best)
        if key.startswith("com.apple.") or key in ("apple", "cloudkit", "siri") or name in self.apple_names:
            return self.items["macos-services"]
        words = [w for w in key.split(".") if w]
        short = key
        if len(words) >= 3 and re.match(r"^[a-z]{2,6}$", words[0]):
            short = words[-1] if words[-1] not in WEAK_WORDS else words[-2]
            pretty = name.split(".")[-1] if words[-1] not in WEAK_WORDS else name.split(".")[-2]
        else:
            pretty = name
        return self.item("x:" + short, name=pretty, group="apps",
                         about=self.catalog.get("words", {}).get("left", ""))

    def share_out(self, folder, root):
        """A maker's folder (Application Support/Blackmagic Design) can
        hold a folder per app. One that carries an installed app's bundle
        id or name goes to that app. Apple's own apps are left out: their
        names (Music, Photos, Mail) are also what apps call their folders."""
        if not os.path.isdir(folder) or os.path.islink(folder):
            return
        for name in self.names_in(folder):
            path = os.path.join(folder, name)
            if path in self.claimed or not os.path.isdir(path) or os.path.islink(path):
                continue
            key = name.lower()
            bundle = key if key in self.apps else self.app_names.get(key) if len(key) >= 4 else None
            if bundle and not bundle.startswith("com.apple."):
                self.add_unit(path, self.app_item(bundle), root["kind"], root.get("rules"))

    # -- what to walk --------------------------------------------------

    def add_unit(self, path, item, kind, rules=None):
        self.units.append({"path": path, "item": item["id"], "kind": kind, "rules": self.rules(rules)})

    def plan(self):
        self.load_items()
        self.index_apps()
        macos = self.items["macos-services"]
        for root in self.catalog["roots"]:
            self.apple_names.update(root.get("skipWithoutFullAccess", []))

        # The catalog's own places first: they claim their paths.
        for spec in self.catalog["items"]:
            entry = self.items[spec["id"]]
            for place in spec.get("places", []):
                pattern = self.expand(place["path"])
                if not pattern:
                    continue
                paths = glob.glob(pattern) if "*" in pattern else [pattern]
                for path in paths:
                    path = os.path.normpath(path)
                    if path in self.claimed or not os.path.lexists(path):
                        continue
                    self.claimed.add(path)
                    asks = os.path.basename(path) in PROMPTING_FOLDERS and os.path.dirname(path) == self.home
                    if (place.get("fullAccess") and not self.full) or (asks and not self.folders):
                        self.left_out.append(entry["name"])
                        continue
                    self.add_unit(path, entry, place["kind"], place.get("rules"))

        for root in self.catalog["roots"]:
            base = self.expand(root["path"])
            if not base or not os.path.isdir(base):
                continue
            if root.get("fullAccess") and not self.full:
                if root["type"] == "appdata":
                    self.claimed.add(base)
                    self.containers_left_out = True
                continue
            try:
                names = sorted(os.listdir(base))
            except OSError:
                continue
            skip = set(root.get("skipWithoutFullAccess", [])) if not self.full else set()
            for name in names:
                path = os.path.join(base, name)
                if path in self.claimed or name in (".DS_Store", ".localized"):
                    continue
                kind = root["type"]
                if kind == "apps":
                    if name.endswith(".app"):
                        self.add_app(path)
                    elif os.path.isdir(path) and not os.path.islink(path):
                        # A folder in Applications: a suite's apps, or a
                        # game with its data beside it. The apps in it are
                        # apps; the rest goes to the one app it holds, else
                        # to an item named after the folder.
                        owners = [self.add_app(os.path.join(path, inner))
                                  for inner in self.names_in(path) if inner.endswith(".app")]
                        if len({entry["id"] for entry in owners}) == 1:
                            entry = owners[0]
                        else:
                            entry = self.item("folder:" + name, name=name, group="apps", folder=True, path=path,
                                              about=self.catalog.get("words", {}).get("appFolder", ""))
                        self.add_unit(path, entry, "appfiles")
                elif kind == "appdata":
                    if name in skip:
                        continue
                    entry = self.owner(name)
                    if entry is macos and not self.full and base.endswith("Application Support"):
                        continue
                    if name.lower().endswith(UPDATER_ENDINGS) and not entry["id"].startswith("x:"):
                        self.add_unit(path, entry, "updates")
                    else:
                        if entry["id"].startswith("x:") and not root.get("fullAccess"):
                            self.share_out(path, root)
                        self.add_unit(path, entry, root["kind"], root.get("rules"))
                elif kind == "bucket":
                    if self.is_root(path) or (base == os.path.join(self.home, "Library") and name in ("Application Support", "Caches")):
                        continue
                    label = name
                    if root["item"] == "hidden-other":
                        label = "~/" + os.path.relpath(path, self.home)
                    self.add_unit(path, self.items[root["item"]], "b:" + label)
                elif kind == "home":
                    if name in ("Library", "Applications") or self.is_root(path):
                        continue
                    if name.startswith("."):
                        self.add_unit(path, self.items["hidden-other"], "b:~/" + name)
                    elif os.path.isdir(path) and not os.path.islink(path):
                        entry = self.item("home:" + name, name=name, group="files", folder=True,
                                          about="A folder in your home.", path=path)
                        self.add_unit(path, entry, "files", "projects")
                    else:
                        entry = self.item("home:", name="Loose files in your home", group="files", folder=True, about="")
                        self.add_unit(path, entry, "files")
            self.claimed.add(base)

        # A unit never walks into a place that belongs to another one.
        everything = sorted(self.claimed | {u["path"] for u in self.units})
        for unit in self.units:
            prefix = unit["path"] + "/"
            unit["exclude"] = {p for p in everything if p.startswith(prefix)}

    def is_root(self, path):
        return any(self.expand(r["path"]) == path for r in self.catalog["roots"])

    def add_app(self, path):
        entry = self.app_item(self.register(path))
        self.add_unit(path, entry, "app")
        return entry

    # -- walking -------------------------------------------------------

    def walk(self, unit):
        """Adds up everything under a unit's path, by part. A rule names a
        part for a folder or file by its place under the unit ("*/Cache")
        or by its name anywhere ("**/node_modules"); what is under a
        matched folder goes to that part."""
        placed, named = [], {}
        for rule in unit["rules"]:
            pattern, kind = rule[0], rule[1]
            cond = rule[2] if len(rule) > 2 else None
            if pattern.startswith("**/"):
                named[pattern[3:]] = (kind, cond)
            else:
                placed.append((pattern.split("/"), kind, cond))
        deepest = max([len(p[0]) for p in placed], default=0)
        parts = {}       # kind -> [bytes, matched folders]
        roots = {}       # kind -> {path: bytes}
        default = unit["kind"]
        root = unit["path"]

        def add(kind, origin, size):
            parts.setdefault(kind, [0, 0])[0] += size
            roots.setdefault(kind, {})
            roots[kind][origin] = roots[kind].get(origin, 0) + size

        newest = {}      # (kind, origin) -> the latest change under it

        def touch(kind, origin, info):
            changed = max(info.st_mtime, info.st_ctime)
            if changed > newest.get((kind, origin), 0):
                newest[(kind, origin)] = changed

        def match(rel, path, parent, info):
            for comps, kind, cond in placed:
                if len(comps) == len(rel) and all(fnmatch.fnmatchcase(a, b) for a, b in zip(rel, comps)):
                    if self.holds(cond, path, parent, info):
                        return kind
            if rel and rel[-1] in named:
                kind, cond = named[rel[-1]]
                if self.holds(cond, path, parent, info):
                    return kind
            return None

        def size_of(info, path):
            if info.st_nlink > 1:
                key = (info.st_dev, info.st_ino)
                if key in self.seen_links:
                    return 0
                self.seen_links.add(key)
            size = info.st_blocks * 512
            if size >= CLONE_CHECK_FROM and info.st_nlink == 1:
                clone = self.clones.identity(path)
                if clone is not None:
                    key = (info.st_dev, clone)
                    if key in self.seen_clones:
                        self.clone_bytes += size
                        return 0
                    self.seen_clones.add(key)
            return size

        try:
            top = os.lstat(root)
        except OSError:
            return parts, roots, newest
        if not os.path.isdir(root) or os.path.islink(root):
            self.files += 1
            add(default, root, size_of(top, root))
            touch(default, root, top)
            return parts, roots, newest
        device = top.st_dev
        stack = [(root, (), default, root, False)]
        while stack:
            folder, rel, kind, origin, matched = stack.pop()
            try:
                entries = list(os.scandir(folder))
            except OSError:
                self.denied += 1
                continue
            for entry in entries:
                try:
                    info = entry.stat(follow_symlinks=False)
                except OSError:
                    continue
                inner = rel + (entry.name,) if not matched and (len(rel) < deepest or named) else rel
                if entry.is_dir(follow_symlinks=False):
                    if entry.path in unit["exclude"] or info.st_dev != device:
                        continue
                    found = None
                    if not matched and (len(rel) < deepest or named):
                        found = match(rel + (entry.name,), entry.path, folder, info)
                    if found:
                        parts.setdefault(found, [0, 0])[1] += 1
                        touch(found, entry.path, info)
                        stack.append((entry.path, (), found, entry.path, True))
                    else:
                        if matched:
                            touch(kind, origin, info)
                        stack.append((entry.path, inner, kind, origin, matched))
                else:
                    self.files += 1
                    if not (entry.is_file(follow_symlinks=False)):
                        continue
                    found = None
                    if not matched and len(rel) < deepest:
                        found = match(rel + (entry.name,), entry.path, folder, info)
                    if found:
                        parts.setdefault(found, [0, 0])[1] += 1
                        add(found, entry.path, size_of(info, entry.path))
                        touch(found, entry.path, info)
                    else:
                        add(kind, origin, size_of(info, entry.path))
                        if matched:
                            touch(kind, origin, info)
        return parts, roots, newest

    def holds(self, cond, path, parent, info):
        """A rule's condition: atoms joined by "|" (any) and "," (all).
        child:<name>: the folder holds <name>. sibling:<name>: <name> is
        beside it. buildtag: it holds a CACHEDIR.TAG that Cargo or Swift
        Package Manager wrote. older:<days>: it hasn't changed (contents
        or status) for that many days."""
        if not cond:
            return True
        return all(any(self.atom(one, path, parent, info) for one in each.split("|")) for each in cond.split(","))

    def atom(self, cond, path, parent, info):
        what, _, name = cond.partition(":")
        if what == "child":
            return os.path.exists(os.path.join(path, name))
        if what == "sibling":
            return os.path.exists(os.path.join(parent, name))
        if what == "buildtag":
            return is_build_tag(os.path.join(path, "CACHEDIR.TAG"))
        if what == "older":
            return max(info.st_mtime, info.st_ctime) < self.now - float(name) * 86400
        return True

    def run(self, progress=None):
        self.plan()
        started = time.time()
        for index, unit in enumerate(self.units):
            if progress:
                progress(index, len(self.units), unit["path"])
            parts, roots, newest = self.walk(unit)
            entry = self.items[unit["item"]]
            for kind, (size, count) in parts.items():
                part = entry["parts"].setdefault(kind, {"bytes": 0, "count": 0, "recent": 0, "where": {}})
                part["bytes"] += size
                part["count"] += count
                days = self.recent_days(entry, kind)
                for path, amount in roots.get(kind, {}).items():
                    part["where"][path] = part["where"].get(path, 0) + amount
                    if days and newest.get((kind, path), 0) >= self.now - days * 86400:
                        part["recent"] += amount
        self.seconds = time.time() - started

    def recent_days(self, entry, kind):
        """A part whose folders changed within this many days isn't
        counted as safe to clear: a project worked on this week."""
        return float(self.kind(entry, kind).get("recentDays") or 0)

    # -- the result ----------------------------------------------------

    def result(self):
        listed = []
        for entry in self.items.values():
            total = sum(p["bytes"] for p in entry["parts"].values())
            if total <= 0:
                continue
            parts = []
            for key, part in entry["parts"].items():
                if part["bytes"] <= 0:
                    continue
                words = self.kind(entry, key)
                where = sorted(part["where"].items(), key=lambda kv: (-kv[1], kv[0]))[:5]
                places = []
                for path, size in where:
                    place = {"path": path, "bytes": size}
                    label = simulator_name(path)
                    if label:
                        place["label"] = label
                    places.append(place)
                parts.append({"key": key, "name": words.get("name", key), "clear": words.get("clear", "keep"),
                              "what": words.get("what", ""), "how": words.get("how", ""),
                              "bytes": part["bytes"], "count": part["count"],
                              "recent": min(part.get("recent", 0), part["bytes"]),
                              "where": places})
            parts.sort(key=lambda p: -p["bytes"])
            listed.append({"id": entry["id"], "name": entry["name"], "group": entry["group"],
                           "about": entry.get("about", ""), "app": entry.get("app"),
                           "symbol": entry.get("symbol"), "folder": entry.get("folder", False),
                           "path": entry.get("path"),
                           "bytes": total,
                           "safe": sum(p["bytes"] - p["recent"] for p in parts if p["clear"] == "safe"),
                           "parts": parts})
        listed.sort(key=lambda e: -e["bytes"])
        return {"fullAccess": self.full, "folders": self.folders, "leftOut": sorted(set(self.left_out)),
                "containersLeftOut": self.containers_left_out,
                "files": self.files, "denied": self.denied, "seconds": round(getattr(self, "seconds", 0), 1),
                "units": len(self.units), "counted": sum(e["bytes"] for e in listed),
                "clones": self.clone_bytes,
                "safe": sum(e["safe"] for e in listed), "items": listed}


def is_build_tag(path):
    """A CACHEDIR.TAG that a build tool wrote. Backup tools honour the
    tag too, and people put it on folders they keep (a VM, Downloads), so
    only Cargo's and Swift Package Manager's count."""
    try:
        with open(path, "rb") as handle:
            head = handle.read(512)
    except OSError:
        return False
    return head.startswith(CACHEDIR_SIGNATURE) and any(tag in head for tag in BUILD_TOOL_TAGS)


def simulator_name(path):
    """"iPhone 15 Pro, iOS 17.2" for a simulator's folder
    (CoreSimulator/Devices/<UUID> or XCTestDevices/<UUID>), from its
    device.plist."""
    parent = os.path.dirname(path)
    if not (parent.endswith("/CoreSimulator/Devices") or parent.endswith("/XCTestDevices")):
        return None
    try:
        with open(os.path.join(path, "device.plist"), "rb") as handle:
            info = plistlib.load(handle)
    except Exception:
        return None
    name = str(info.get("name") or "")
    if not name:
        return None
    runtime = str(info.get("runtime") or "").rsplit(".", 1)[-1]
    words = runtime.split("-")
    if len(words) >= 2 and words[1].isdigit():
        return "%s, %s %s" % (name, words[0], ".".join(words[1:]))
    return name


def snapshots():
    """The startup disk's local snapshots that keep deleted files: Time
    Machine's and other backup apps' (reverse-DNS names), not Apple's
    own short-lived ones. Names only: macOS doesn't say how much each
    holds. diskutil touches no other volume (tmutil opens every mounted
    one, which with a network share makes macOS ask)."""
    try:
        listing = plistlib.loads(subprocess.run(
            ["/usr/sbin/diskutil", "apfs", "listSnapshots", "/System/Volumes/Data", "-plist"],
            capture_output=True, timeout=30).stdout)
    except Exception:
        return None
    return snapshot_owners(listing)


def snapshot_owners(listing):
    found = []
    for entry in listing.get("Snapshots", []) if isinstance(listing, dict) else []:
        name = str(entry.get("SnapshotName") or entry.get("Name") or "")
        owner = snapshot_owner(name)
        if owner:
            found.append({"name": name, "owner": owner})
    return found


def snapshot_owner(name):
    if not re.match(r"^[A-Za-z0-9-]+(\.[A-Za-z0-9_-]+){2,}", name):
        return None
    if name.startswith("com.apple.TimeMachine."):
        return "Time Machine"
    if name.startswith("com.apple."):
        return None
    return ".".join(name.split(".")[:3])


def volumes():
    """The startup disk's volumes, as diskutil counts them: what macOS
    itself takes (System, Preboot, Recovery, VM), what the Data volume
    holds, and what is free."""
    try:
        listing = plistlib.loads(subprocess.run(["/usr/sbin/diskutil", "apfs", "list", "-plist"],
                                                capture_output=True, timeout=30).stdout)
        root = plistlib.loads(subprocess.run(["/usr/sbin/diskutil", "info", "-plist", "/"],
                                             capture_output=True, timeout=30).stdout)
    except Exception:
        return None
    container = root.get("APFSContainerReference") or root.get("ParentWholeDisk")
    for entry in listing.get("Containers", []):
        if entry.get("ContainerReference") != container:
            continue
        found = {"total": entry.get("CapacityCeiling", 0), "free": entry.get("CapacityFree", 0),
                 "system": 0, "data": 0, "volumes": []}
        for volume in entry.get("Volumes", []):
            roles = volume.get("Roles", [])
            used = volume.get("CapacityInUse", 0)
            found["volumes"].append({"name": volume.get("Name"), "roles": roles, "used": used})
            if "Data" in roles:
                found["data"] += used
            else:
                found["system"] += used
        return found
    return None


def human(size):
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if abs(size) < 1000 or unit == "TB":
            return ("%.0f %s" if unit in ("B", "KB", "MB") else "%.1f %s") % (size, unit)
        size /= 1000.0


def table(result, disk, least, rows):
    lines = []
    if disk:
        lines.append("Disk %s: macOS %s, your data %s, free %s" % (
            human(disk["total"]), human(disk["system"]), human(disk["data"]), human(disk["free"])))
        lines.append("Counted %s of your data, not counted %s" % (
            human(result["counted"]), human(max(disk["data"] - result["counted"], 0))))
    else:
        lines.append("Counted %s" % human(result["counted"]))
    lines.append("Safe to clear: %s" % human(result["safe"]))
    if result.get("clones"):
        lines.append("Copies that share their space (APFS clones), counted once: %s" % human(result["clones"]))
    if result.get("snapshots"):
        owners = sorted({s["owner"] for s in result["snapshots"]})
        lines.append("Local snapshots: %d (%s). They keep deleted files on the disk." % (len(result["snapshots"]), ", ".join(owners)))
    lines.append("Full Disk Access: %s. %d places, %d files, %d folders refused, %.0f s" % (
        "yes" if result["fullAccess"] else "no", result["units"], result["files"], result["denied"], result["seconds"]))
    if result["leftOut"] or result["containersLeftOut"]:
        lines.append("Left out: " + ", ".join(result["leftOut"])
                     + (", and apps that keep their data in a private container" if result["containersLeftOut"] else ""))
    lines.append("")
    for entry in result["items"][:rows]:
        if entry["bytes"] < least:
            break
        lines.append("%10s  %-34s [%s]" % (human(entry["bytes"]), entry["name"][:34], entry["group"]))
        for part in entry["parts"]:
            if part["bytes"] < max(least / 4, entry["bytes"] * 0.02):
                continue
            count = " x%d" % part["count"] if part["count"] > 1 else ""
            lines.append("%10s      %s%s (%s)" % (human(part["bytes"]), part["name"], count, part["clear"]))
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--home", default=os.path.expanduser("~"))
    parser.add_argument("--catalog", default=os.path.join(HERE, "catalog.json"))
    parser.add_argument("--json")
    parser.add_argument("--folders", action="store_true", help="also Desktop, Documents and Downloads")
    parser.add_argument("--no-system", action="store_true", help="only the home folder (tests)")
    parser.add_argument("--full-access", choices=["yes", "no"], help="don't test, take this")
    parser.add_argument("--least", type=float, default=200, help="smallest item in the table, MB")
    parser.add_argument("--rows", type=int, default=60)
    parser.add_argument("--quiet", action="store_true")
    args = parser.parse_args()

    with open(args.catalog) as handle:
        catalog = json.load(handle)
    full = None if args.full_access is None else args.full_access == "yes"
    scan = Scan(catalog, args.home, system_roots=not args.no_system, full_access=full, folders=args.folders)

    def progress(index, count, path):
        if not args.quiet and index % 25 == 0:
            sys.stderr.write("\r%d of %d  %s\033[K" % (index, count, path[-60:]))
            sys.stderr.flush()

    scan.run(progress)
    if not args.quiet:
        sys.stderr.write("\r\033[K")
    result = scan.result()
    disk = None if args.no_system else volumes()
    result["disk"] = disk
    if not args.no_system:
        result["snapshots"] = snapshots()
    if args.json:
        with open(args.json, "w") as handle:
            json.dump(result, handle, indent=1)
    print(table(result, disk, args.least * 1e6, args.rows))


if __name__ == "__main__":
    main()
