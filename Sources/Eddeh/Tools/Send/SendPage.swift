import Foundation

/// The page a phone or computer gets from the Send link. It shows each
/// file before anything is downloaded: photos, a video's frame, a
/// document's first page (pictures the Mac makes, see SendPreview) and
/// the first lines of text. A tap opens the file large: a photo as it is,
/// a video or a sound in a player, text to read. Up to four files come
/// one under the other with large pictures; more come as a grid.
///
/// The page is one template: the files go in as JSON and a script lays
/// them out. Without scripts the plain list in <noscript> shows. To look
/// at it without a Mac, see "Send files" in CLAUDE.md (the page's test
/// server).
enum SendPage {
    /// Up to this many files are shown large, one under the other.
    static let feedLimit = 4

    /// What the page may load: only itself and this server's files.
    static let policy = "default-src 'none'; img-src 'self'; media-src 'self'; connect-src 'self'; "
        + "style-src 'unsafe-inline'; script-src 'unsafe-inline'; base-uri 'none'; form-action 'none'"

    static func html(files: [SendFile], from sender: String, token: String) -> String {
        let total = files.reduce(Int64(0)) { $0 + $1.size }
        let count = files.count == 1 ? "1 file" : "\(files.count) files"
        let feed = files.count <= feedLimit
        var rows = ""
        var items: [[String: Any]] = []
        for file in files {
            rows += """
            <li>
              <a class="name" href="/\(token)/v/\(file.id)">\(escape(file.name))</a>
              <span class="sub">\(size(file.size))</span>
              <a class="get" href="/\(token)/f/\(file.id)" download="\(escape(file.fileName))">Download</a>
            </li>

            """
            var item: [String: Any] = [
                "id": file.id, "name": file.name, "file": file.fileName, "size": file.size, "sizeText": size(file.size),
                "kind": file.kind.rawValue, "type": file.type, "thumb": file.hasPicture,
                "ext": (file.fileName as NSString).pathExtension.lowercased(),
            ]
            // A large picture's shape is known before it loads, so the
            // page doesn't jump.
            if feed, let ratio = SendPreview.ratio(of: file) { item["ratio"] = ratio }
            items.append(item)
        }
        let object: [String: Any] = ["base": "/\(token)", "feed": feed, "files": items]
        let json = (try? JSONSerialization.data(withJSONObject: object)).map { String(decoding: $0, as: UTF8.self) }
            ?? "{\"base\":\"\",\"feed\":true,\"files\":[]}"
        let parts = [
            "TITLE": escape(sender),
            "SUMMARY": "\(count) · \(size(total))",
            "ROWS": rows,
            // Inside a script element: no "<" as it is, so a file's name
            // can't end the element.
            "DATA": json.replacingOccurrences(of: "<", with: "\\u003c"),
        ]
        // Every second piece is a name between %% marks. One pass, so
        // nothing in a file's name is taken for a mark.
        var page = ""
        for (index, piece) in template.components(separatedBy: "%%").enumerated() {
            page += index % 2 == 1 ? (parts[piece] ?? "") : piece
        }
        return page
    }

    /// The header that makes a browser save the file under its name; names
    /// outside ASCII go in the UTF-8 form browsers read first.
    static func disposition(_ name: String, attachment: Bool) -> String {
        let plain = String(name.unicodeScalars.map { scalar -> Character in
            scalar.isASCII && scalar.value >= 32 && scalar != "\"" && scalar != "\\" ? Character(scalar) : "_"
        })
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let encoded = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? plain
        return "\(attachment ? "attachment" : "inline"); filename=\"\(plain)\"; filename*=UTF-8''\(encoded)"
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// The page. A raw string: nothing in it is Swift, and the %%NAME%%
    /// marks are filled in by `html`.
    private static let template = #"""
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="color-scheme" content="light dark">
<meta name="format-detection" content="telephone=no">
<title>Files from %%TITLE%%</title>
<style>
:root { --ink: #1d1d1f; --soft: #6e6e73; --page: #f4f2ee; --card: #fff; --line: rgba(0,0,0,.09);
        --fill: rgba(0,0,0,.055); --blue: #0a84ff; }
@media (prefers-color-scheme: dark) {
  :root { --ink: #f5f5f7; --soft: #98989d; --page: #111112; --card: #1e1e20; --line: rgba(255,255,255,.1);
          --fill: rgba(255,255,255,.08); }
}
* { box-sizing: border-box; -webkit-tap-highlight-color: transparent; }
html.viewing { overflow: hidden; }
body { margin: 0; padding: 28px 16px calc(36px + env(safe-area-inset-bottom)); background: var(--page); color: var(--ink);
       font: 16px/1.4 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; -webkit-text-size-adjust: 100%; }
main { max-width: 720px; margin: 0 auto; }
h1 { font-size: 24px; line-height: 1.2; font-weight: 650; letter-spacing: -.01em; margin: 0 0 4px; overflow-wrap: anywhere; text-wrap: balance; }
h1 span { display: inline-block; }
.sum, .foot { margin: 0; color: var(--soft); font-size: 14px; }
.foot { margin-top: 22px; display: flex; align-items: center; gap: 8px; font-size: 13px; }
.foot svg { flex: none; }
a { color: inherit; text-decoration: none; }
.get { flex: none; background: var(--blue); color: #fff; font-size: 15px; font-weight: 600; padding: 8px 16px;
       border-radius: 999px; white-space: nowrap; }
.get:active { opacity: .7; }

/* What stands in for a file: its picture from the Mac over a plain mark. */
.pic { position: relative; display: block; overflow: hidden; background: var(--fill); }
.pic img { position: absolute; inset: 0; width: 100%; height: 100%; object-fit: cover; opacity: 0; transition: opacity .2s; }
.pic.on img { opacity: 1; }
.pic.on .mark, .pic.on .snip { visibility: hidden; }
.mark { position: absolute; inset: 0; display: flex; flex-direction: column; align-items: center; justify-content: center;
        gap: 6px; color: var(--soft); }
.mark b { font-size: 11px; font-weight: 650; letter-spacing: .06em; }
.snip { position: absolute; inset: 0; margin: 0; padding: 12px 14px; overflow: hidden; white-space: pre; color: var(--ink);
        opacity: .78; font: 11px/1.5 ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
        -webkit-mask-image: linear-gradient(#000 60%, transparent); mask-image: linear-gradient(#000 60%, transparent); }
.play { position: absolute; left: 50%; top: 50%; width: 52px; height: 52px; margin: -26px 0 0 -26px; border-radius: 50%;
        background: rgba(0,0,0,.5); display: flex; align-items: center; justify-content: center;
        -webkit-backdrop-filter: blur(6px); backdrop-filter: blur(6px); }
.tag { position: absolute; left: 8px; bottom: 8px; padding: 2px 7px; border-radius: 6px; background: rgba(0,0,0,.55);
       color: #fff; font-size: 10px; font-weight: 650; letter-spacing: .05em; display: none; }
.pic.on .tag { display: block; }

/* A few files: one under the other, each with a large picture. */
.feed { margin: 20px 0 0; display: grid; gap: 14px; }
@media (min-width: 600px) { .feed { max-width: 520px; } }
.card { background: var(--card); border: 1px solid var(--line); border-radius: 18px; overflow: hidden; }
.card .pic { aspect-ratio: 4 / 3; }
.card .snip { font-size: 12px; }
.row { display: flex; align-items: center; gap: 12px; padding: 12px 14px; }
.row .pic { flex: none; width: 44px; height: 44px; aspect-ratio: auto; border-radius: 10px; }
.row .mark svg { width: 24px; height: 24px; }
.row .mark b { display: none; }
.words { flex: 1; min-width: 0; }
.name { font-size: 15px; font-weight: 550; overflow-wrap: anywhere; display: -webkit-box; -webkit-line-clamp: 2;
        -webkit-box-orient: vertical; overflow: hidden; }
.name .end { white-space: nowrap; }
.sub { color: var(--soft); font-size: 13px; }
.card audio { display: block; width: calc(100% - 28px); margin: 0 14px 14px; height: 40px; }

/* Many files: small squares. */
.grid { margin: 20px 0 0; display: grid; gap: 16px 12px; grid-template-columns: repeat(auto-fill, minmax(104px, 1fr)); }
@media (min-width: 600px) { .grid { grid-template-columns: repeat(auto-fill, minmax(150px, 1fr)); } }
.tile { display: block; min-width: 0; }
.tile .pic { aspect-ratio: 1; border-radius: 14px; }
.tile .snip { font-size: 7px; padding: 9px 10px; }
.tile .play { width: 38px; height: 38px; margin: -19px 0 0 -19px; }
.tile .play svg { width: 14px; height: 14px; }
.tile .name { margin-top: 6px; font-size: 13px; font-weight: 500; line-height: 1.3; }
.tile .sub { font-size: 12px; }

/* One file, large, over the page. */
#viewer { position: fixed; inset: 0; z-index: 10; display: flex; flex-direction: column; background: #000; color: #fff;
          padding: env(safe-area-inset-top) env(safe-area-inset-right) env(safe-area-inset-bottom) env(safe-area-inset-left); }
#viewer[hidden] { display: none; }
.bar { flex: none; display: flex; align-items: center; gap: 10px; padding: 10px 12px; min-height: 56px; }
.bar .title { flex: 1; min-width: 0; text-align: center; font-size: 15px; font-weight: 600; white-space: nowrap;
              overflow: hidden; text-overflow: ellipsis; }
.round { flex: none; width: 36px; height: 36px; border: 0; border-radius: 50%; background: rgba(255,255,255,.14); color: #fff;
         display: flex; align-items: center; justify-content: center; padding: 0; cursor: pointer; }
.round:active { background: rgba(255,255,255,.28); }
.round[hidden] { display: flex; visibility: hidden; }
.stage { flex: 1; min-height: 0; display: flex; flex-direction: column; align-items: center; justify-content: center;
         gap: 14px; padding: 0 12px; }
.stage img, .stage video { max-width: 100%; max-height: 100%; min-height: 0; object-fit: contain; border-radius: 6px; }
.stage video { width: 100%; background: #000; }
.stage audio { width: min(100%, 420px); }
.stage img.art { max-height: 46%; border-radius: 14px; }
.stage .mark { position: static; color: rgba(255,255,255,.6); }
.stage .mark svg { width: 64px; height: 64px; }
.stage .mark b { font-size: 13px; }
.stage pre { align-self: stretch; flex: 1; min-height: 0; margin: 0; padding: 14px; overflow: auto; border-radius: 12px;
             background: #1c1c1e; color: #f5f5f7; white-space: pre-wrap; overflow-wrap: anywhere;
             font: 13px/1.5 ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; -webkit-overflow-scrolling: touch; }
.say { margin: 0; max-width: 300px; text-align: center; text-wrap: balance; color: rgba(255,255,255,.7); font-size: 14px; }
.base { flex: none; padding: 12px 16px 14px; display: flex; align-items: center; gap: 10px; }
.base .words { font-size: 13px; color: rgba(255,255,255,.7); }
.base .hint { color: rgba(255,255,255,.5); text-wrap: balance; }
.open { flex: none; font-size: 15px; font-weight: 600; padding: 8px 16px; border-radius: 999px; background: rgba(255,255,255,.16);
        color: #fff; white-space: nowrap; }
.open[hidden] { display: none; }

noscript ul { list-style: none; margin: 18px 0 14px; padding: 0; background: var(--card); border-radius: 14px;
              border: 1px solid var(--line); }
noscript li { display: flex; align-items: center; gap: 10px; padding: 12px 14px; }
noscript li + li { border-top: 1px solid var(--line); }
noscript .name { flex: 1; min-width: 0; }
</style>
</head>
<body>
<main>
<h1>Files from <span>%%TITLE%%</span></h1>
<p class="sum">%%SUMMARY%%</p>
<div id="list"></div>
<noscript>
<ul>
%%ROWS%%</ul>
</noscript>
<p class="foot">
<svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true"><rect x="1" y="1" width="6" height="6" rx="1.6" fill="currentColor"/><rect x="9" y="1" width="6" height="6" rx="1.6" fill="#33a6ff"/><rect x="1" y="9" width="6" height="6" rx="1.6" fill="currentColor"/><rect x="9" y="9" width="6" height="6" rx="1.6" fill="currentColor"/></svg>
<span>Sent with Eddeh over your own network.</span>
</p>
</main>

<div id="viewer" hidden role="dialog" aria-modal="true">
  <div class="bar">
    <button class="round" id="shut" aria-label="Close"><svg width="14" height="14" viewBox="0 0 14 14"><path d="M2 2l10 10M12 2L2 12" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></svg></button>
    <div class="title" id="title"></div>
    <button class="round" id="back" aria-label="Previous file"><svg width="14" height="14" viewBox="0 0 14 14"><path d="M9 2L4 7l5 5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg></button>
    <button class="round" id="forth" aria-label="Next file"><svg width="14" height="14" viewBox="0 0 14 14"><path d="M5 2l5 5-5 5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg></button>
  </div>
  <div class="stage" id="stage"></div>
  <div class="base">
    <div class="words"><div id="facts"></div><div class="hint" id="hint"></div></div>
    <a class="open" id="open" target="_blank" rel="noopener" hidden>Open</a>
    <a class="get" id="get">Download</a>
  </div>
</div>

<script id="data" type="application/json">%%DATA%%</script>
<script>
(function () {
  "use strict";
  var data = JSON.parse(document.getElementById("data").textContent);
  var files = data.files, base = data.base;
  var list = document.getElementById("list");
  var feed = data.feed;
  var apple = /iP(hone|ad|od)/.test(navigator.userAgent) ||
              (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);
  // Pictures a browser can show as they are; others are shown as the Mac drew them.
  var plain = /^image\/(jpeg|png|gif|webp|avif|bmp|svg\+xml|heic|heif)$/;
  var most = 40 * 1024 * 1024;

  function make(tag, name, text) {
    var item = document.createElement(tag);
    if (name) item.className = name;
    if (text != null) item.textContent = text;
    return item;
  }
  function path(kind, file, more) { return base + "/" + kind + "/" + file.id + (more || ""); }
  function facts(file) { return file.sizeText + (file.ext ? " · " + file.ext.toUpperCase() : ""); }
  function clamp(ratio) { return Math.min(2.2, Math.max(0.62, ratio)); }

  var page = '<svg width="34" height="34" viewBox="0 0 34 34" aria-hidden="true"><path d="M9 3.5h11l6 6V28a2.5 2.5 0 0 1-2.5 2.5h-14A2.5 2.5 0 0 1 7 28V6A2.5 2.5 0 0 1 9.5 3.5zM20 3.5V10h6" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linejoin="round"/></svg>';
  var note = '<svg width="34" height="34" viewBox="0 0 34 34" aria-hidden="true"><path d="M13 24V8l14-3v15" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/><circle cx="9.5" cy="24" r="3.5" fill="currentColor"/><circle cx="23.5" cy="20" r="3.5" fill="currentColor"/></svg>';
  var film = '<svg width="34" height="34" viewBox="0 0 34 34" aria-hidden="true"><rect x="4" y="7" width="26" height="20" rx="4" fill="none" stroke="currentColor" stroke-width="1.8"/><path d="M14.5 13v8l7-4z" fill="currentColor"/></svg>';
  var triangle = '<svg width="18" height="18" viewBox="0 0 18 18" aria-hidden="true"><path d="M5 2.5v13l11-6.5z" fill="#fff"/></svg>';

  function mark(file) {
    var item = make("span", "mark");
    item.innerHTML = file.kind === "audio" ? note : file.kind === "video" ? film : page;
    if (file.ext) item.appendChild(make("b", "", file.ext.toUpperCase().slice(0, 5)));
    return item;
  }

  // The first lines of text files, read only once they are near the screen.
  var watcher = "IntersectionObserver" in window ? new IntersectionObserver(function (found) {
    found.forEach(function (entry) {
      if (!entry.isIntersecting) return;
      watcher.unobserve(entry.target);
      entry.target.fill();
    });
  }, { rootMargin: "300px" }) : null;

  function start(file, count) {
    return fetch(path("v", file), { headers: { Range: "bytes=0-" + (count - 1) } })
      .then(function (answer) { if (!answer.ok) throw new Error("gone"); return answer.arrayBuffer(); })
      .then(function (bytes) {
        var cut = bytes.byteLength > count ? bytes.slice(0, count) : bytes;
        return new TextDecoder("utf-8").decode(cut);
      });
  }

  // A file's picture: the Mac's small picture of it, the start of a text
  // file, or a plain mark with its kind.
  function picture(file, large, small) {
    var box = make("span", "pic");
    box.appendChild(mark(file));
    if (file.kind === "text" && !small) {
      var lines = make("pre", "snip");
      box.appendChild(lines);
      box.fill = function () {
        start(file, 3000).then(function (text) {
          if (!text.trim()) return;
          lines.textContent = text;
          box.querySelector(".mark").style.visibility = "hidden";
        }).catch(function () {});
      };
      if (watcher) watcher.observe(box); else box.fill();
      return box;
    }
    if (file.kind === "text") return box;
    var image = new Image();
    image.alt = "";
    image.decoding = "async";
    if (!large) image.loading = "lazy";
    image.onload = function () {
      box.classList.add("on");
      if (large && !file.ratio && image.naturalHeight) box.style.aspectRatio = clamp(image.naturalWidth / image.naturalHeight);
    };
    image.onerror = function () { image.remove(); if (box.gone) box.gone(); };
    image.src = path("t", file, large ? "?s=l" : "");
    box.appendChild(image);
    if (file.kind === "video") { var badge = make("span", "play"); badge.innerHTML = triangle; box.appendChild(badge); }
    else if (file.kind !== "image" && file.kind !== "audio" && file.ext && !small) box.appendChild(make("span", "tag", file.ext.toUpperCase().slice(0, 5)));
    return box;
  }

  // A file's name whose last letters stay together, so a long name never
  // leaves a letter or two of its ending alone on the second line.
  function named(text) {
    var item = make("div", "name");
    if (text.length < 12) { item.textContent = text; return item; }
    item.appendChild(document.createTextNode(text.slice(0, -8)));
    item.appendChild(make("span", "end", text.slice(-8)));
    return item;
  }

  function link(file, index, name) {
    var item = make("a", name);
    item.href = path("v", file);
    item.addEventListener("click", function (event) {
      if (event.metaKey || event.ctrlKey || event.shiftKey) return;
      event.preventDefault();
      show(index);
    });
    return item;
  }

  function download(file) {
    var item = make("a", "get", "Download");
    item.href = path("f", file);
    item.setAttribute("download", file.file);
    return item;
  }

  function card(file, index) {
    var item = make("article", "card");
    var row = make("div", "row");
    // The small picture a card has when there is nothing large to show.
    function mini() {
      var small = link(file, index, "");
      small.appendChild(picture(file, false, true));
      row.insertBefore(small, row.firstChild);
    }
    if (file.thumb || file.kind === "text") {
      var top = link(file, index, "");
      var box = picture(file, true, false);
      if (file.kind === "text") box.style.aspectRatio = "16 / 9";
      else if (file.ratio) box.style.aspectRatio = clamp(file.ratio);
      else if (file.kind !== "image" && file.kind !== "video") box.style.aspectRatio = "1 / 1";
      box.gone = function () { top.remove(); mini(); };
      top.setAttribute("aria-label", "Look at " + file.file);
      top.appendChild(box);
      item.appendChild(top);
    }
    var text = link(file, index, "words");
    text.appendChild(named(file.file));
    text.appendChild(make("div", "sub", facts(file)));
    row.appendChild(text);
    row.appendChild(download(file));
    if (!item.firstChild) mini();
    item.appendChild(row);
    if (file.kind === "audio") {
      var sound = make("audio");
      sound.controls = true;
      sound.preload = "none";
      sound.src = path("v", file);
      item.appendChild(sound);
    }
    return item;
  }

  function tile(file, index) {
    var item = link(file, index, "tile");
    item.appendChild(picture(file, false, false));
    item.appendChild(named(file.file));
    item.appendChild(make("div", "sub", file.sizeText));
    return item;
  }

  list.className = feed ? "feed" : "grid";
  files.forEach(function (file, index) { list.appendChild(feed ? card(file, index) : tile(file, index)); });

  // The viewer.
  var viewer = document.getElementById("viewer"), stage = document.getElementById("stage");
  var title = document.getElementById("title"), about = document.getElementById("facts"), hint = document.getElementById("hint");
  var get = document.getElementById("get"), open = document.getElementById("open");
  var back = document.getElementById("back"), forth = document.getElementById("forth");
  var now = -1;

  function clear() {
    Array.prototype.forEach.call(stage.querySelectorAll("video, audio"), function (media) {
      media.onerror = null;
      media.pause();
      media.removeAttribute("src");
      media.load();
    });
    stage.textContent = "";
  }

  function say(text) { stage.appendChild(make("p", "say", text)); }

  var build = {
    image: function (file) {
      var image = new Image();
      image.alt = file.file;
      image.src = path("t", file, "?s=l");
      image.onerror = function () { image.remove(); stage.appendChild(mark(file)); };
      stage.appendChild(image);
      if (plain.test(file.type) && file.size <= most) {
        var whole = new Image();
        var index = now;
        whole.onload = function () { if (now === index && image.parentNode) image.src = whole.src; };
        whole.src = path("v", file);
      }
      if (apple) hint.textContent = "Hold the photo to save it to Photos.";
    },
    video: function (file) {
      var video = make("video");
      video.controls = true;
      video.playsInline = true;
      video.setAttribute("playsinline", "");
      video.preload = "metadata";
      video.poster = path("t", file, "?s=l");
      video.onerror = function () {
        if (!video.parentNode) return;
        var still = new Image();
        still.alt = "";
        still.src = video.poster;
        still.onerror = function () { still.replaceWith(mark(file)); };
        video.replaceWith(still);
        say("This video can't play in the browser. Download it to watch it.");
      };
      video.src = path("v", file);
      stage.appendChild(video);
      var going = video.play();
      if (going && going.catch) going.catch(function () {});
    },
    audio: function (file) {
      var art = new Image();
      art.alt = "";
      art.className = "art";
      art.onerror = function () { art.replaceWith(mark(file)); };
      art.src = path("t", file, "?s=l");
      stage.appendChild(art);
      var sound = make("audio");
      sound.controls = true;
      sound.onerror = function () { if (sound.parentNode) { sound.remove(); say("This sound can't play in the browser. Download it to hear it."); } };
      sound.src = path("v", file);
      stage.appendChild(sound);
      var going = sound.play();
      if (going && going.catch) going.catch(function () {});
    },
    pdf: function (file) {
      build.file(file);
      open.hidden = false;
      hint.textContent = "The first page. Open shows all of it.";
    },
    text: function (file) {
      var limit = 200000, index = now;
      var lines = make("pre");
      stage.appendChild(lines);
      open.hidden = false;
      start(file, limit).then(function (text) {
        if (now !== index) return;
        if (file.size > limit) {
          var end = text.lastIndexOf("\n");
          if (end > 0) text = text.slice(0, end);
          hint.textContent = "The start of the file. Download has all of it.";
        }
        lines.textContent = text;
      }).catch(function () { if (now === index) { lines.remove(); stage.appendChild(mark(file)); } });
    },
    file: function (file) {
      var image = new Image();
      image.alt = "";
      image.onerror = function () { image.replaceWith(mark(file)); };
      image.src = path("t", file, "?s=l");
      stage.appendChild(image);
    }
  };

  function fill(index) {
    var file = files[index];
    now = index;
    clear();
    title.textContent = file.file;
    about.textContent = facts(file) + (files.length > 1 ? " · " + (index + 1) + " of " + files.length : "");
    hint.textContent = "";
    open.hidden = true;
    open.href = path("v", file);
    get.href = path("f", file);
    get.setAttribute("download", file.file);
    back.hidden = forth.hidden = files.length < 2;
    back.disabled = index === 0;
    forth.disabled = index === files.length - 1;
    back.style.opacity = back.disabled ? .35 : 1;
    forth.style.opacity = forth.disabled ? .35 : 1;
    (build[file.kind] || build.file)(file);
  }

  function show(index) {
    if (viewer.hidden) {
      viewer.hidden = false;
      document.documentElement.classList.add("viewing");
      // The phone's own back then closes the viewer, not the page.
      history.pushState({ viewer: true }, "");
    }
    fill(index);
  }

  function hide() {
    if (viewer.hidden) return;
    clear();
    now = -1;
    viewer.hidden = true;
    document.documentElement.classList.remove("viewing");
  }

  function step(by) {
    var next = now + by;
    if (now >= 0 && next >= 0 && next < files.length) fill(next);
  }

  window.addEventListener("popstate", hide);
  document.getElementById("shut").addEventListener("click", function () { history.back(); });
  back.addEventListener("click", function () { step(-1); });
  forth.addEventListener("click", function () { step(1); });
  document.addEventListener("keydown", function (event) {
    if (viewer.hidden) return;
    if (event.key === "Escape") history.back();
    else if (event.key === "ArrowLeft") step(-1);
    else if (event.key === "ArrowRight") step(1);
  });

  // A swipe to the side goes to the next or the last file, unless the
  // finger is on a player or on text, or the picture is zoomed.
  var from = null;
  stage.addEventListener("touchstart", function (event) {
    var zoomed = window.visualViewport && window.visualViewport.scale > 1.05;
    var busy = event.target.closest && event.target.closest("video, audio, pre");
    from = event.touches.length === 1 && !zoomed && !busy ? event.touches[0] : null;
  }, { passive: true });
  stage.addEventListener("touchend", function (event) {
    if (!from || !event.changedTouches.length) return;
    var across = event.changedTouches[0].clientX - from.clientX, down = event.changedTouches[0].clientY - from.clientY;
    from = null;
    if (Math.abs(across) > 60 && Math.abs(across) > 2 * Math.abs(down)) step(across < 0 ? 1 : -1);
  }, { passive: true });
})();
</script>
</body>
</html>
"""#
}
