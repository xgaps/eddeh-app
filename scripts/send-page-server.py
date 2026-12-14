#!/usr/bin/env python3
"""Look at the Send link's page without a Mac.

Serves the page template from Sources/Eddeh/Tools/Send/SendPage.swift the
way Eddeh does (same addresses, same data), with the files of a folder you
give it. It stands in for Eddeh's server only: pictures of the files are
made with Pillow (photos), ffmpeg (a video's frame) and pdftoppm (a PDF's
first page) when those are installed, where Eddeh asks macOS. Changes to
the page's HTML, CSS and script can be checked here; the Swift side
(SendPreview, parts of a file, HEAD) only on the Mac.

    python3 scripts/send-page-server.py <folder of sample files> [port]

Then open http://127.0.0.1:8765/all (every file), /few (the first four,
shown large) or /one. Needs Pillow. Use sample files, never Ahmed's own.
"""
import html, http.server, io, json, mimetypes, os, re, shutil, socketserver, subprocess, sys

from PIL import Image, ImageOps

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SWIFT = os.path.join(REPO, "Sources", "Eddeh", "Tools", "Send", "SendPage.swift")
FOLDER = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else sys.exit(__doc__)
PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 8765
SETS = {"one": 1, "few": 4, "all": None}
KINDS = {"image": "jpg jpeg png gif webp heic tif tiff bmp svg", "video": "mp4 mov m4v webm mkv avi",
         "audio": "mp3 m4a wav aac flac ogg opus", "pdf": "pdf",
         "text": "txt md csv json xml html swift py js css sh log"}
KIND = {ext: kind for kind, exts in KINDS.items() for ext in exts.split()}
TYPES = {"webm": "video/webm", "mkv": "video/x-matroska", "md": "text/markdown", "heic": "image/heic"}
POLICY = ("default-src 'none'; img-src 'self'; media-src 'self'; connect-src 'self'; "
          "style-src 'unsafe-inline'; script-src 'unsafe-inline'; base-uri 'none'; form-action 'none'")


def template():
    text = open(SWIFT, encoding="utf-8").read()
    return text[text.index('#"""\n') + 5:text.index('\n"""#')]


def size_text(count):
    for unit, one in (("GB", 1e9), ("MB", 1e6), ("KB", 1e3)):
        if count >= one:
            return ("%.1f" % (count / one)).rstrip("0").rstrip(".") + " " + unit
    return "%d bytes" % count


def entries(token):
    names = sorted(n for n in os.listdir(FOLDER) if not n.startswith(".") and os.path.isfile(os.path.join(FOLDER, n)))
    names = names[:SETS[token]]
    feed = len(names) <= 4
    out = []
    for index, name in enumerate(names):
        path = os.path.join(FOLDER, name)
        ext = name.rsplit(".", 1)[-1].lower() if "." in name else ""
        kind = KIND.get(ext, "file")
        kept = mimetypes.guess_type(name)[0] or "application/octet-stream"
        item = {"id": "f%03d" % index, "name": name, "file": name, "size": os.path.getsize(path),
                "sizeText": size_text(os.path.getsize(path)), "kind": kind, "ext": ext,
                "type": TYPES.get(ext, kept), "thumb": kind in ("image", "video", "pdf")}
        if feed and kind == "image":
            try:
                width, height = ImageOps.exif_transpose(Image.open(path)).size
                item["ratio"] = width / height
            except Exception:
                pass
        out.append(item)
    return feed, out


def picture(path, kind, side):
    try:
        if kind == "image":
            image = Image.open(path)
        elif kind == "video" and shutil.which("ffmpeg"):
            shot = subprocess.run(["ffmpeg", "-loglevel", "error", "-ss", "1", "-i", path, "-frames:v", "1",
                                   "-f", "image2pipe", "-c:v", "png", "-"], capture_output=True).stdout
            image = Image.open(io.BytesIO(shot))
        elif kind == "pdf" and shutil.which("pdftoppm"):
            shot = subprocess.run(["pdftoppm", "-png", "-r", "80", "-f", "1", "-l", "1", path], capture_output=True).stdout
            image = Image.open(io.BytesIO(shot))
        else:
            return None
        image = ImageOps.exif_transpose(image).convert("RGBA")
        flat = Image.new("RGB", image.size, "white")
        flat.paste(image, mask=image.split()[3])
        flat.thumbnail((side, side))
        out = io.BytesIO()
        flat.save(out, "JPEG", quality=80)
        return out.getvalue()
    except Exception:
        return None


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def answer(self, status, headers, body, head=False):
        self.send_response(status)
        for name, value in headers.items():
            self.send_header(name, value)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        if not head:
            self.wfile.write(body)

    def do_HEAD(self):
        self.do_GET(head=True)

    def do_GET(self, head=False):
        path, _, query = self.path.partition("?")
        pieces = [piece for piece in path.split("/") if piece]
        if not pieces or pieces[0] not in SETS:
            return self.answer(404, {}, b"Nothing here.", head)
        feed, files = entries(pieces[0])
        if len(pieces) == 1:
            data = json.dumps({"base": "/" + pieces[0], "feed": feed, "files": files}).replace("<", "\\u003c")
            count = "1 file" if len(files) == 1 else "%d files" % len(files)
            parts = {"TITLE": html.escape("Sample Mac"), "ROWS": "", "DATA": data,
                     "SUMMARY": count + " · " + size_text(sum(f["size"] for f in files))}
            page = "".join(parts.get(piece, "") if index % 2 else piece
                           for index, piece in enumerate(template().split("%%")))
            return self.answer(200, {"Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store",
                                     "Content-Security-Policy": POLICY}, page.encode(), head)
        file = next((f for f in files if f["id"] == pieces[2]), None) if len(pieces) == 3 else None
        if not file:
            return self.answer(404, {}, b"", head)
        full = os.path.join(FOLDER, file["name"])
        if pieces[1] == "t":
            body = picture(full, file["kind"], 1600 if query == "s=l" else 640)
            if not body:
                return self.answer(404, {}, b"", head)
            return self.answer(200, {"Content-Type": "image/jpeg", "Cache-Control": "private, max-age=3600"}, body, head)
        body = open(full, "rb").read()
        kept = pieces[1] == "f"
        shown = "text/plain; charset=utf-8" if file["kind"] == "text" and not file["type"].startswith("text/") else file["type"]
        headers = {"Content-Type": file["type"] if kept else shown, "Accept-Ranges": "bytes", "Cache-Control": "no-store",
                   "Content-Disposition": ("attachment" if kept else "inline")}
        status = 200
        wanted = re.match(r"bytes=(\d*)-(\d*)$", self.headers.get("Range", ""))
        if wanted and (wanted.group(1) or wanted.group(2)):
            size = len(body)
            if wanted.group(1):
                first = int(wanted.group(1))
                last = min(int(wanted.group(2)), size - 1) if wanted.group(2) else size - 1
            else:
                first, last = max(size - int(wanted.group(2)), 0), size - 1
            if first >= size:
                return self.answer(416, {"Content-Range": "bytes */%d" % size}, b"", head)
            headers["Content-Range"] = "bytes %d-%d/%d" % (first, last, size)
            body, status = body[first:last + 1], 206
        self.answer(status, headers, body, head)


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


print("http://127.0.0.1:%d/all  /few  /one   (files from %s)" % (PORT, FOLDER))
Server(("127.0.0.1", PORT), Handler).serve_forever()
