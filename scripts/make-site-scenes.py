#!/usr/bin/env python3
"""Makes the home page's pictures, site/img/kit/<slug>.webp (1440 x 960).

Each is a scene in scripts/site-scenes/scenes.html: real pictures from the
app (site/img, docs/screenshots) staged on a backdrop. Headless Chromium
renders them (Node with Playwright), Pillow writes the WebP files.

  python3 scripts/make-site-scenes.py            every scene
  python3 scripts/make-site-scenes.py --pages    first take the three web page
                                                 captures again from site/ (the
                                                 Whole web page scene shows them)
"""
import functools
import http.server
import os
import pathlib
import subprocess
import sys
import tempfile
import threading

from PIL import Image

ROOT = pathlib.Path(__file__).resolve().parent.parent
SCENES = ROOT / "scripts" / "site-scenes"
KIT = ROOT / "site" / "img" / "kit"

PAGES_JS = r"""
const { chromium } = require('playwright');
(async () => {
  const [url, out] = process.argv.slice(2);
  const b = await chromium.launch();
  for (const [name, w, h] of [['desktop', 1440, 900], ['tablet', 1024, 1366], ['phone', 390, 844]]) {
    const p = await (await b.newContext({ viewport: { width: w, height: h }, colorScheme: 'light' })).newPage();
    await p.goto(url, { waitUntil: 'networkidle' });
    await p.evaluate(async () => { for (const i of document.images) i.loading = 'eager';
      window.scrollTo(0, document.body.scrollHeight); await new Promise(r => setTimeout(r, 700)); window.scrollTo(0, 0); });
    await p.waitForTimeout(400);
    await p.screenshot({ path: `${out}/page-${name}.png`, fullPage: true });
  }
  await b.close();
})();
"""


def node(args, cwd=None):
    root = subprocess.run(["npm", "root", "-g"], capture_output=True, text=True).stdout.strip()
    subprocess.run(["node", *args], check=True, cwd=cwd, env={**os.environ, "NODE_PATH": root})


def pages(tmp):
    """The site's own home page as Eddeh's Web page capture gives it: whole, at three widths."""
    class Quiet(http.server.SimpleHTTPRequestHandler):
        def log_message(self, *a):
            pass

    handler = functools.partial(Quiet, directory=str(ROOT / "site"))
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    js = pathlib.Path(tmp) / "pages.js"
    js.write_text(PAGES_JS)
    node([str(js), f"http://127.0.0.1:{server.server_port}/", tmp])
    server.shutdown()
    for name, width in (("desktop", 744), ("tablet", 472), ("phone", 256)):
        im = Image.open(f"{tmp}/page-{name}.png").convert("RGB")
        im = im.resize((width, round(im.height * width / im.width)), Image.LANCZOS).crop((0, 0, width, 1000))
        im.save(SCENES / "assets" / f"page-{name}.jpg", quality=88)


def main():
    with tempfile.TemporaryDirectory() as tmp:
        if "--pages" in sys.argv:
            pages(tmp)
        node([str(SCENES / "shoot.js"), tmp])
        KIT.mkdir(parents=True, exist_ok=True)
        for png in sorted(pathlib.Path(tmp).glob("*.png")):
            if png.name.startswith("page-"):
                continue
            im = Image.open(png).convert("RGB")
            assert im.size == (1440, 960), (png.name, im.size)
            im.save(KIT / f"{png.stem}.webp", quality=86, method=6)
            print(png.stem, (KIT / f"{png.stem}.webp").stat().st_size // 1024, "KB")


if __name__ == "__main__":
    main()
