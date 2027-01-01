#!/usr/bin/env python3
"""Writes the eddeh.app site into site/: the landing page, one page per tool,
sitemap.xml and robots.txt. Plain Python, no packages.

    python3 scripts/make-site.py

Edit the TOOLS list below (and scripts/site-hero.html for the hero), run this,
and commit the result. site/styles.css and site/favicon.svg are edited by hand.
The search terms each page is written for are in docs/seo-keywords.md.
"""
import html
import json
import re
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SITE = ROOT / "site"
BASE = "https://eddeh.app/"
# Google Analytics 4 (the "gaps labs" account), beside gaps labs' own Counterscale.
GA_ID = "G-YEZ688CTXP"
# GitHub sends the newest release's asset of this name, so this link never goes
# stale: upload a release's DMG as Eddeh.dmg (see make-release.sh).
DOWNLOAD = "https://github.com/xgaps/eddeh-app/releases/latest/download/Eddeh.dmg"
REPO = "https://github.com/xgaps/eddeh-app"
# Every Download button goes to the download page, which names the version.
# The version comes from GitHub's list of releases when this script runs
# (kept in RELEASES for a run with no network), so after publishing a
# release: run this script and push. See CLAUDE.md, "Releases".
RELEASES = Path(__file__).resolve().parent / "site-release.json"
REL = []  # newest first; filled in by load_releases()


MARK = ('<svg viewBox="0 0 16 16" aria-hidden="true"><rect width="7" height="7" rx="1.8" fill="currentColor"/>'
        '<rect x="9" width="7" height="7" rx="1.8" fill="#33a6ff"/><rect y="9" width="7" height="7" rx="1.8" fill="currentColor"/>'
        '<rect x="9" y="9" width="7" height="7" rx="1.8" fill="currentColor"/></svg>')


sys.path.insert(0, str(Path(__file__).resolve().parent))
from site_articles_tools import TOOLS  # noqa: E402  one article per tool, with its home card
from site_articles_guides import GUIDES  # noqa: E402  articles written for a search

ALL = TOOLS + GUIDES
BY_SLUG = {t["slug"]: t for t in ALL}

ON_THE_WAY = "Paste as plain text, word count, a JSON formatter and a presentation mode."

# The landing page lists every tool once, in this order, each with a
# staged picture: site/img/kit/<slug>.webp, 1440 x 960, made by
# scripts/make-site-scenes.py from scripts/site-scenes/scenes.html (real
# pictures from the app on a backdrop). A tool that is not listed here
# comes last, without a picture.
LIST = [
    "screenshot-app",
    "annotate-screenshot-mac",
    "full-page-screenshot",
    "copy-text-from-screen",
    "video-downloader",
    "clipboard-manager",
    "send-files",
    "voice-typing",
    "translate-selected-text",
    "color-picker",
    "qr-code-scanner-mac",
    "screen-ruler",
    "password-generator",
    "hide-menu-bar-icons",
    "window-manager-mac",
    "external-monitor-brightness",
    "mute-microphone-mac",
    "keep-mac-awake",
    "lock-keyboard-to-clean-mac",
    "cpu-memory-monitor",
    "mac-ssd-battery-health",
    "internet-speed-test",
]


def png_size(path):
    with open(path, "rb") as f:
        head = f.read(24)
    return struct.unpack(">II", head[16:24])


e = html.escape


def load_releases():
    """The published releases, newest first: version, day, file, size, sha256, notes."""
    import urllib.request
    try:
        req = urllib.request.Request("https://api.github.com/repos/xgaps/eddeh-app/releases?per_page=50",
                                     headers={"Accept": "application/vnd.github+json", "User-Agent": "eddeh-site"})
        raw = json.load(urllib.request.urlopen(req, timeout=20))
    except Exception as err:  # offline: the last list this script saw
        print(f"releases: GitHub unreachable ({err}), using {RELEASES.name}")
        return json.loads(RELEASES.read_text())
    out = []
    for r in raw:
        if r["draft"] or r["prerelease"]:
            continue
        dmgs = [a for a in r["assets"] if a["name"].endswith(".dmg")]
        if not dmgs:
            continue
        a = next((a for a in dmgs if a["name"] == "Eddeh.dmg"), dmgs[0])
        sha = (a.get("digest") or "").removeprefix("sha256:")
        out.append({"version": r["tag_name"].lstrip("v"), "tag": r["tag_name"], "day": r["published_at"][:10],
                    "file": a["name"], "size": a["size"], "sha256": sha, "url": a["browser_download_url"],
                    "notes": r["html_url"], "new": release_news(r.get("body") or "")})
    out.sort(key=lambda r: tuple(int(x) for x in re.findall(r"\d+", r["version"])), reverse=True)
    RELEASES.write_text(json.dumps(out, indent=1, ensure_ascii=False) + "\n")
    return out


def release_news(body):
    """The list under "New since …" in a release's notes, as Markdown lines."""
    lines, on = [], False
    for ln in body.splitlines():
        if ln.lower().startswith("new since"):
            on = True
        elif on and ln.startswith("- "):
            lines.append(ln[2:].strip())
        elif on and lines and not ln.strip():
            break
    return lines


def mini_md(s):
    s = e(s)
    s = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", s)
    return re.sub(r"`(.+?)`", r"<code>\1</code>", s)


def mb(n):
    return f"{n / 1e6:.1f} MB"


def head(title, desc, path, root):
    url = BASE + path
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{e(title)}</title>
<meta name="description" content="{e(desc)}">
<link rel="canonical" href="{url}">
<meta property="og:type" content="website">
<meta property="og:site_name" content="Eddeh">
<meta property="og:title" content="{e(title)}">
<meta property="og:description" content="{e(desc)}">
<meta property="og:url" content="{url}">
<meta property="og:image" content="{BASE}hero.jpg">
<meta name="twitter:card" content="summary_large_image">
<meta name="theme-color" content="#f4f2ee" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="#131314" media="(prefers-color-scheme: dark)">
<link rel="icon" href="{root}favicon.svg" type="image/svg+xml">
<link rel="preconnect" href="https://fonts.googleapis.com">
<link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
<link href="https://fonts.googleapis.com/css2?family=IBM+Plex+Mono:wght@400;500&family=IBM+Plex+Sans:wght@400;500;600;700&family=IBM+Plex+Sans+Arabic:wght@600&family=IBM+Plex+Serif:ital,wght@0,400;0,600;1,400;1,500&family=Caveat:wght@500&display=swap" rel="stylesheet">
<link rel="stylesheet" href="{root}styles.css">
<script id="counterscale-script" data-site-id="eddeh" src="https://analytics.gapsinc.xyz/tracker.js" defer></script>
<script async src="https://www.googletagmanager.com/gtag/js?id={GA_ID}"></script>
<script>
  window.dataLayer = window.dataLayer || [];
  function gtag(){{dataLayer.push(arguments);}}
  gtag('js', new Date());
  gtag('config', '{GA_ID}');
  // download_click: every click on a Download button. link_type "file" is
  // the DMG itself (the download page's button and its table of releases),
  // "download_page" a click through to eddeh.app/download/.
  document.addEventListener('click', function (ev) {{
    var a = ev.target.closest ? ev.target.closest('a[href]') : null;
    if (!a) return;
    var href = a.getAttribute('href') || '';
    var file = /\.dmg([?#]|$)/i.test(href);
    if (!file && !/(^|\/)download\/?([?#]|$)/.test(href)) return;
    gtag('event', 'download_click', {{
      button_location: a.getAttribute('data-dl') || 'other',
      link_type: file ? 'file' : 'download_page',
      file_name: file ? new URL(a.href, location.href).pathname.split('/').pop() : '(download page)',
      app_version: a.getAttribute('data-v') || '{REL[0]["version"]}',
      link_url: a.href,
      transport_type: 'beacon'
    }});
  }}, true);
</script>
"""


def top(root):
    return f"""<header class="top">
  <a class="brand" href="{root or './'}" aria-label="Eddeh home">
    {MARK}
    Eddeh
  </a>
  <nav class="nav" aria-label="Site">
    <a class="by" href="https://gapslabs.co/">by gaps labs</a>
    <a class="pill dark" href="{root or './'}download/" data-dl="top_bar">Download <span class="v">{REL[0]["version"]}</span></a>
  </nav>
</header>
"""


# gaps labs' other apps, linked from the home page's footer only (Ahmed's ask
# from the gapsinc project, 2026-12-24): plain links, each with the app's name
# and a few words in the app's own home page's wording.
SISTERS = [
    ("TidyShow", "screen recorder for Mac", "https://tidyshow.com"),
    ("Camlight", "webcam filters for Mac", "https://camlight.io"),
    ("HootNote", "meeting notes for Mac", "https://hootnote.ai"),
    ("referred", "the professional network run by AI agents", "https://referred.io"),
]


def sisters():
    links = "\n".join(f'    <li><a href="{u}"><b>{n}</b>, {d}</a></li>' for n, d, u in SISTERS)
    return f"""  <nav class="sisters" aria-label="More from gaps labs">
    <span>More from gaps labs</span>
    <ul>
{links}
    </ul>
  </nav>
"""


def foot(root, with_sisters=False):
    return f"""<footer class="foot">
{sisters() if with_sisters else ""}  <a href="{root or './'}">eddeh.app</a>
  <span>© 2026 gaps labs</span>
</footer>

</body>
</html>
"""


def ld(data):
    return '<script type="application/ld+json">' + json.dumps(data, ensure_ascii=False) + "</script>\n"


def plain(text):
    """Text with [[slug|link text]] reduced to the link text."""
    return re.sub(r"\[\[[^|\]]+\|([^\]]+)\]\]", r"\1", text)


def rich(text, root="../"):
    """Escaped text with [[slug|link text]] turned into links."""
    def link(m):
        assert m.group(1) in BY_SLUG, m.group(1)
        return f'<a href="{root}{m.group(1)}/">{m.group(2)}</a>'
    return re.sub(r"\[\[([^|\]]+)\|([^\]]+)\]\]", link, e(text).replace("&amp;", "&amp;"))


def keys(t, sep=" · "):
    return sep.join(t["keys"])



def anchor(text):
    return re.sub(r"[^a-z0-9]+", "-", plain(text).lower()).strip("-")


def block(b):
    """One body block as HTML (see the block syntax in site_articles_tools.py)."""
    if isinstance(b, str):
        if b.startswith("## "):
            return f'<h2 id="{anchor(b[3:])}">{rich(b[3:])}</h2>'
        if b.startswith("### "):
            return f"<h3>{rich(b[4:])}</h3>"
        return f"<p>{rich(b)}</p>"
    kind = b[0]
    if kind in ("ul", "ol"):
        return f"<{kind}>" + "".join(f"<li>{rich(i)}</li>" for i in b[1]) + f"</{kind}>"
    if kind == "table":
        hd = "".join(f"<th>{rich(c)}</th>" for c in b[1])
        rows = "".join("<tr>" + "".join(f"<td>{rich(c)}</td>" for c in r) + "</tr>" for r in b[2])
        return f'<div class="table"><table><thead><tr>{hd}</tr></thead><tbody>{rows}</tbody></table></div>'
    if kind == "img":
        _, f, alt, cap = b
        assert (SITE / "img" / f).exists(), f
        from struct import unpack
        with open(SITE / "img" / f, "rb") as fh:
            w, h = unpack(">II", fh.read(24)[16:24])
        kind = "shot-app strip" if h // 2 < 90 else "shot-app"  # a strip of the screen's top edge: smaller corners
        return (f'<figure class="{kind}"><img src="../img/{f}" alt="{e(alt)}" width="{w // 2}" height="{h // 2}" loading="lazy">'
                f"<figcaption>{rich(cap)}</figcaption></figure>")
    if kind == "tip":
        return f'<p class="tip">{rich(b[1])}</p>'
    raise ValueError(b)


def article_page(t):
    root = "../"
    path = t["slug"] + "/"
    title = t["title"] + " | Eddeh"
    out = head(title, t["desc"], path, root)
    imgs = [b[1] for b in t["body"] if isinstance(b, tuple) and b[0] == "img"]
    out += ld({
        "@context": "https://schema.org", "@type": "Article", "headline": t["h1"],
        "description": t["desc"], "dateModified": "@@DATE@@", "mainEntityOfPage": BASE + path,
        "image": BASE + ("img/" + imgs[0] if imgs else "hero.jpg"),
        "author": {"@type": "Organization", "@id": "https://gapslabs.co/#organization", "name": "gaps labs", "url": "https://gapslabs.co/"},
        "publisher": {"@type": "Organization", "@id": "https://gapslabs.co/#organization", "name": "gaps labs", "url": "https://gapslabs.co/"},
    })
    out += ld({
        "@context": "https://schema.org", "@type": "FAQPage",
        "mainEntity": [{"@type": "Question", "name": q,
                        "acceptedAnswer": {"@type": "Answer", "text": plain(a)}} for q, a in t["faq"]],
    })
    out += ld({
        "@context": "https://schema.org", "@type": "BreadcrumbList",
        "itemListElement": [
            {"@type": "ListItem", "position": 1, "name": "Eddeh", "item": BASE},
            {"@type": "ListItem", "position": 2, "name": t["name"], "item": BASE + path},
        ],
    })
    out += "</head>\n<body>\n\n" + top(root)
    intro = "\n".join(f'    <p class="lede">{rich(p)}</p>' for p in t["intro"])
    h2s = [b[3:] for b in t["body"] if isinstance(b, str) and b.startswith("## ")]
    toc = "\n".join(f'        <li><a href="#{anchor(h)}">{rich(h)}</a></li>' for h in h2s)
    toc += '\n        <li><a href="#questions">Common questions</a></li>'
    body = "\n".join("    " + block(b) for b in t["body"])
    faq = "\n".join(f"      <div><h3>{e(q)}</h3><p>{rich(a)}</p></div>" for q, a in t["faq"])
    more = "\n".join(
        f'      <li><a href="../{s}/"><b>{e(BY_SLUG[s]["name"])}</b><span>{e(BY_SLUG[s].get("card") or BY_SLUG[s]["desc"])}</span></a></li>'
        for s in t["related"])
    tool = BY_SLUG.get(t["slug"] if "keys" in t else t.get("tool") or "")
    if tool:
        kbds = "".join(f"<kbd>{e(k)}</kbd>" for k in tool["keys"])  # a tool without a hotkey has none
        side_tool = (f'<p class="side-label">In Eddeh</p><p class="side-name">'
                     + (e(tool["name"]) if tool is t else f'<a href="../{tool["slug"]}/">{e(tool["name"])}</a>')
                     + "</p>" + (f'<p class="keys">{kbds}</p>' if kbds else "") + f'<p class="side-card">{e(tool["card"])}</p>')
    else:
        side_tool = ('<p class="side-label">Eddeh</p><p class="side-name"><a href="../">A kit of small tools</a></p>'
                     '<p class="side-card">Everyday Mac tools behind one menu bar icon, each with a hotkey.</p>')
    out += f"""
<main class="tool article">
  <header>
    <ol class="crumbs"><li><a href="../">Eddeh</a></li><li>{e(t["name"])}</li></ol>
    <h1>{e(t["h1"])}</h1>
{intro}
  </header>

  <div class="layout">
    <aside class="side">
      <div class="side-box">
        {side_tool}
        <p><a class="soon" href="../download/" data-dl="side_box">Download for Mac <span class="v">{REL[0]["version"]}</span></a></p>
        <p class="req">Free, always · macOS 13 or later, Apple silicon</p>
      </div>
      <nav class="toc" aria-label="On this page">
        <p class="side-label">On this page</p>
        <ol>
{toc}
        </ol>
      </nav>
    </aside>

    <article class="body">
{body}

    <h2 id="questions">Common questions</h2>
    <div class="faq">
{faq}
    </div>
    </article>
  </div>

  <section class="keep">
    <h2>Keep reading</h2>
    <ul class="cards">
{more}
    </ul>
  </section>
</main>

"""
    out += foot(root)
    return out


def download_page():
    """eddeh.app/download/: the newest version, how to check it, the code, every release."""
    r, root = REL[0], "../"
    v, path = r["version"], "download/"
    title = f"Download Eddeh {v} for Mac: free, signed, notarized"
    desc = (f"Download Eddeh {v}, the free kit of small Mac menu bar tools. Notarized by Apple, "
            "for macOS 13+ on Apple silicon. Checksums, past releases, MIT code.")
    assert len(title) <= 60 and len(desc) <= 160, (len(title), len(desc))
    out = head(title, desc, path, root)
    out += ld({
        "@context": "https://schema.org", "@type": "SoftwareApplication", "name": "Eddeh",
        "softwareVersion": v, "operatingSystem": "macOS 13 or later", "applicationCategory": "UtilitiesApplication",
        "processorRequirements": "Apple silicon", "fileSize": mb(r["size"]), "downloadUrl": r["url"],
        "releaseNotes": r["notes"], "license": "https://opensource.org/licenses/MIT",
        "offers": {"@type": "Offer", "price": "0", "priceCurrency": "USD"}, "url": BASE + path,
        "publisher": {"@type": "Organization", "@id": "https://gapslabs.co/#organization", "name": "gaps labs", "url": "https://gapslabs.co/"},
    })
    out += ld({
        "@context": "https://schema.org", "@type": "BreadcrumbList",
        "itemListElement": [
            {"@type": "ListItem", "position": 1, "name": "Eddeh", "item": BASE},
            {"@type": "ListItem", "position": 2, "name": "Download", "item": BASE + path},
        ],
    })
    out += "</head>\n<body>\n\n" + top(root)
    rows = [("version", f'{v}'), ("released", r["day"]), ("file", r["file"]), ("size", f'{r["size"]:,} bytes'),
            ("sha256", f'<span class="hash">{r["sha256"]}</span>'), ("needs", "macOS 13 or later, Apple silicon (M1 or later)"),
            ("signed", "Developer ID, notarized and stapled by Apple"), ("price", "free, always. No account"),
            ("license", f'<a href="{REPO}/blob/main/LICENSE">MIT</a>')]
    spec = "\n".join(f'      <div><dt>{k}</dt><dd>{val}</dd></div>' for k, val in rows)
    news = "\n".join(f"      <li>{mini_md(x)}</li>" for x in r["new"])
    news_block = (f'<ul class="news">\n{news}\n    </ul>\n    ' if news else "")
    LATEST = ' <span class="tag">latest</span>'
    hist = "\n".join(
        f'      <tr><td><a href="{x["notes"]}">{x["version"]}</a>{LATEST if x is r else ""}</td>'
        f'<td>{x["day"]}</td><td>{mb(x["size"])}</td><td><a href="{x["url"]}" data-dl="release_table" data-v="{x["version"]}">{x["file"]}</a></td></tr>'
        for x in REL)
    out += f"""
<main class="tool dl">
  <header>
    <ol class="crumbs"><li><a href="../">Eddeh</a></li><li>Download</li></ol>
    <h1>Download Eddeh <span class="ver">{v}</span></h1>
    <p class="lede">Free, signed and notarized by Apple. For macOS 13 or later on Apple silicon Macs.</p>
    <div class="get">
      <a class="pill sky big" href="{r["url"]}" data-dl="download_page" data-v="{v}">Download Eddeh {v}<span class="size">{r["file"]} · {mb(r["size"])}</span></a>
      <a class="pill light" href="{REPO}">Source on GitHub</a>
    </div>
  </header>

  <section class="term" aria-label="This release">
    <p class="tbar"><i></i><i></i><i></i><span>~/Downloads $ eddeh --version</span></p>
    <dl class="spec">
{spec}
    </dl>
  </section>

  <div class="dl-body">
    <h2>Install</h2>
    <ol class="steps">
      <li><span>Open <code>{r["file"]}</code> from your Downloads.</span></li>
      <li><span>Drag Eddeh onto the Applications folder in the window that opens.</span></li>
      <li><span>Open Eddeh from Applications. Its icon shows up in the menu bar,
        and it walks you through the permissions it needs, one at a time.</span></li>
    </ol>

    <h2>Check the download</h2>
    <p>The file should match the checksum above, and macOS should call it notarized.
      In Terminal:</p>
    <pre class="code"><span class="c"># the checksum</span>
<b>$</b> shasum -a 256 ~/Downloads/{r["file"]}
{r["sha256"]}  {r["file"]}

<span class="c"># Apple's notarization</span>
<b>$</b> spctl -a -t open --context context:primary-signature -v ~/Downloads/{r["file"]}
{r["file"]}: accepted
source=Notarized Developer ID</pre>

    <h2>What's new in {v}</h2>
    {news_block}<p><a href="{r["notes"]}">Release notes on GitHub</a></p>

    <h2>Build it yourself</h2>
    <p>Eddeh is open source under the MIT license: Swift, AppKit and SwiftUI,
      no third-party code. You need macOS 13 or later and Xcode 16 or its command line tools.</p>
    <pre class="code"><b>$</b> git clone {REPO}.git
<b>$</b> cd eddeh-app
<b>$</b> ./scripts/build-app.sh --open</pre>
    <p>Issues and pull requests are welcome at <a href="{REPO}">github.com/xgaps/eddeh-app</a>.</p>

    <h2>Every release</h2>
    <table class="releases">
      <thead><tr><th>Version</th><th>Released</th><th>Size</th><th>File</th></tr></thead>
      <tbody>
{hist}
      </tbody>
    </table>
    <p class="later">The newest is always at
      <code>github.com/xgaps/eddeh-app/releases/latest</code>.</p>
  </div>
</main>

"""
    out += foot(root)
    return out


def index_page():
    title = "Eddeh: a free kit of small tools for your Mac menu bar"
    desc = ("Eddeh is a Mac menu bar app from gaps labs: screenshots and screen recording, clipboard history, "
            "window snapping, files sent to any phone, hidden menu bar icons and more. Free, always.")
    out = head(title, desc, "", "")
    out += ld({
        "@context": "https://schema.org", "@type": "SoftwareApplication", "name": "Eddeh",
        "operatingSystem": "macOS 13 or later", "applicationCategory": "UtilitiesApplication",
        "description": desc, "url": BASE,
        "offers": {"@type": "Offer", "price": "0", "priceCurrency": "USD"},
        "downloadUrl": DOWNLOAD, "softwareVersion": REL[0]["version"],
        "publisher": {"@type": "Organization", "@id": "https://gapslabs.co/#organization", "name": "gaps labs", "url": "https://gapslabs.co/"},
        "featureList": [t["name"] for t in TOOLS],
    })
    out += '</head>\n<body class="home">\n\n<main>\n'
    out += (ROOT / "scripts" / "site-hero.html").read_text().replace("@@VERSION@@", REL[0]["version"])
    # The bar that stays at the top once the hero is passed. No script: it
    # waits behind the hero's last 60 px and sticks as the hero leaves.
    out += f"""<div class="stick" aria-hidden="true">
  <div class="stick-in">
    <a class="brand" href="./" tabindex="-1">
      {MARK}
      Eddeh
    </a>
    <nav class="nav">
      <a class="by" href="https://gapslabs.co/" tabindex="-1">by gaps labs</a>
      <a class="pill dark" href="download/" data-dl="sticky_bar" tabindex="-1">Download free <span class="v">{REL[0]["version"]}</span></a>
    </nav>
  </div>
</div>
"""

    order = {slug: i for i, slug in enumerate(LIST)}

    def row(t):
        link = f'{t["slug"]}/'
        kbds = "".join(f"<kbd>{e(k)}</kbd>" for k in t["keys"])
        pic = ""
        if t["slug"] in order:
            assert (SITE / "img" / "kit" / f'{t["slug"]}.webp').exists(), t["slug"]
            pic = (f'\n      <a class="pic" href="{link}" tabindex="-1" aria-hidden="true">'
                   f'<img src="img/kit/{t["slug"]}.webp" alt="" width="720" height="480" loading="lazy"></a>')
        return (f'    <li>\n      <div class="txt"><h3><a href="{link}">{e(t["name"])}</a></h3>'
                f'<p>{e(t["card"])}</p>' + (f'<p class="keys">{kbds}</p>' if kbds else "")
                + f'<p class="how"><a href="{link}">How it works</a></p></div>{pic}\n    </li>')

    def card(t):
        """A tool with no picture yet: a card in the row under the list."""
        link = f'{t["slug"]}/'
        kbds = "".join(f"<kbd>{e(k)}</kbd>" for k in t["keys"])
        return (f'    <li><h3><a href="{link}">{e(t["name"])}</a></h3><p>{e(t["card"])}</p>'
                + (f'<p class="keys">{kbds}</p>' if kbds else "")
                + f'<p class="how"><a href="{link}">How it works</a></p></li>')

    rows = "\n".join(row(t) for t in sorted((t for t in TOOLS if t["slug"] in order), key=lambda t: order[t["slug"]]))
    cards = "\n".join(card(t) for t in TOOLS if t["slug"] not in order)
    guides = "\n".join(f'        <li><a href="{g["slug"]}/">{e(g["name"])}</a></li>' for g in GUIDES)
    out += f"""
<section class="kit" id="kit" aria-label="The tools in Eddeh">
  <h2>Everything in the kit.</h2>
  <p class="sub">Every tool is free, always. Pick one to see how it works.</p>
  <ul class="list">
{rows}
  </ul>
  <ul class="cards" aria-label="More tools">
{cards}
  </ul>
  <div class="next">
    <h3>On the way</h3>
    <p>{e(ON_THE_WAY)}</p>
  </div>
  <div class="next">
    <h3>Guides</h3>
    <ul class="more">
{guides}
    </ul>
  </div>
</section>
</main>

"""
    out += foot("", with_sisters=True)
    return out


def md(text):
    """Text with [[slug|link text]] as Markdown links to the live pages."""
    return re.sub(r"\[\[([^|\]]+)\|([^\]]+)\]\]", lambda m: f"[{m.group(2)}]({BASE}{m.group(1)}/)", text)


def md_block(b):
    if isinstance(b, str):
        return md(b)
    kind = b[0]
    if kind == "ul":
        return "\n".join(f"- {md(i)}" for i in b[1])
    if kind == "ol":
        return "\n".join(f"{n}. {md(i)}" for n, i in enumerate(b[1], 1))
    if kind == "table":
        rows = [b[1], ["---"] * len(b[1])] + list(b[2])
        return "\n".join("| " + " | ".join(md(c) for c in r) + " |" for r in rows)
    if kind == "img":
        return f"![{b[2]}]({BASE}img/{b[1]})\n\n{md(b[3])}"
    if kind == "tip":
        return f"Tip: {md(b[1])}"
    raise ValueError(b)


SUMMARY = ("Eddeh is a Mac menu bar app from gaps labs with many small everyday tools behind one icon: "
           "screenshots with markup, screen recording, text from screen, drawing on the screen, clipboard history "
           "and a clipboard icon beside every text box, window snapping and layouts, files sent to any phone or computer on the network, "
           "voice typing, video and transcript downloads, QR codes read from the screen or made from a link or Wi-Fi, "
           "links cleaned of tracking, pictures and videos made smaller or into GIFs, apps uninstalled with their leftovers, "
           "a keyboard lock for cleaning, a process list with quit and force quit, keep awake, "
           "display brightness, volume and microphone mute, menu bar cleanup and more. Its panel opens out of the "
           "MacBook's notch or under its menu bar arrow. Nearly every tool has a ⌃⌥ hotkey. It works on the Mac, "
           "with no account.")


def llms_txt():
    out = ["# Eddeh", "", f"> {SUMMARY}", "",
           f"Eddeh is free, always, with every tool included. It is for macOS 13 and later on Apple silicon Macs. Download it at {DOWNLOAD} (the newest release, now {REL[0]['version']}; versions, checksums and the code at {BASE}download/). "
           "The name is Levantine Arabic عدّة (eddeh): a kit of tools. Each page below is an article with steps, "
           "tables and common questions. The full text of every page is in "
           f"[llms-full.txt]({BASE}llms-full.txt).", "", "## Tools", ""]
    out += [f"- [{t['name']}]({BASE}{t['slug']}/): {t.get('card') or t['desc']}" for t in TOOLS]
    out += ["", "## Guides", ""]
    out += [f"- [{t['h1']}]({BASE}{t['slug']}/): {t['desc']}" for t in GUIDES]
    out += ["", "## Optional", "", f"- [Home page]({BASE}): all tools by group, with hotkeys",
            f"- [Download]({BASE}download/): the newest version, its checksum and every release",
            f"- [Sitemap]({BASE}sitemap.xml): every page", ""]
    return "\n".join(out)


def llms_full_txt():
    out = ["# Eddeh", "", f"> {SUMMARY}", ""]
    for t in ALL:
        out += ["", "---", "", f"# {t['h1']}", "", f"Source: {BASE}{t['slug']}/", ""]
        if t.get("keys"):
            out += [f"Hotkey: {keys(t)}", ""]
        out += [md(p) + "\n" for p in t["intro"]]
        for b in t["body"]:
            out += [md_block(b), ""]
        out += ["## Common questions", ""]
        for q, a in t["faq"]:
            out += [f"### {q}", "", md(a), ""]
    return "\n".join(out)


DATES = ROOT / "scripts" / "site-dates.json"  # per page: a hash of its text and the day that text last changed


def dated(path, html, dates, today):
    """Fill in the page's own last-changed day: the day its content last differed."""
    import hashlib
    h = hashlib.sha256(html.encode()).hexdigest()[:16]
    if dates.get(path, [None])[0] != h:
        dates[path] = [h, today]
    return html.replace("@@DATE@@", dates[path][1])


def main():
    import datetime
    REL[:] = load_releases()
    print(f"newest release: {REL[0]['version']} ({REL[0]['day']})")
    today = datetime.datetime.now(datetime.timezone.utc).date().isoformat()
    dates = json.loads(DATES.read_text()) if DATES.exists() else {}
    (SITE / "index.html").write_text(dated("", index_page(), dates, today))
    for t in ALL:
        assert len(t["desc"]) <= 160, (t["slug"], len(t["desc"]))
        assert len(t["title"]) <= 60, (t["slug"], len(t["title"]))
        assert all(s in BY_SLUG for s in t["related"]), t["slug"]
        d = SITE / t["slug"]
        d.mkdir(exist_ok=True)
        (d / "index.html").write_text(dated(t["slug"] + "/", article_page(t), dates, today))
    (SITE / "download").mkdir(exist_ok=True)
    (SITE / "download" / "index.html").write_text(dated("download/", download_page(), dates, today))
    urls = ["", "download/"] + [t["slug"] + "/" for t in ALL]
    (SITE / "sitemap.xml").write_text(
        '<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n'
        + "".join(f"  <url><loc>{BASE}{u}</loc><lastmod>{dates[u][1]}</lastmod></url>\n" for u in urls)
        + "</urlset>\n")
    (SITE / "robots.txt").write_text(f"User-agent: *\nAllow: /\n\nSitemap: {BASE}sitemap.xml\n")
    DATES.write_text(json.dumps(dates, indent=1, sort_keys=True) + "\n")
    (SITE / "llms.txt").write_text(llms_txt())
    (SITE / "llms-full.txt").write_text(llms_full_txt())
    print(f"wrote {len(urls)} pages, llms.txt and llms-full.txt")


if __name__ == "__main__":
    main()
