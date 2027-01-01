// Cases for LinkCleaner (Sources/Eddeh/Tools/Clipboard/LinkCleaner.swift).
// Run: scripts/test-link-cleaner.sh.
import Foundation

// (copied, expected). Expected == copied means it must not change.
let cases: [(String, String)] = [
    // Campaign tags and click IDs anywhere.
    ("https://example.com/post?utm_source=newsletter&utm_medium=email&utm_campaign=dec", "https://example.com/post"),
    ("https://example.com/post?id=42&utm_source=x", "https://example.com/post?id=42"),
    ("https://example.com/post?utm_source=x&id=42#top", "https://example.com/post?id=42#top"),
    ("https://shop.example/item?fbclid=IwAR3xYz", "https://shop.example/item"),
    ("https://shop.example/item?gclid=Cj0KCQ&gad_source=1&color=red", "https://shop.example/item?color=red"),
    ("https://news.example/a?mc_cid=abc&mc_eid=def", "https://news.example/a"),
    ("https://blog.example/p?_hsenc=p2AN&_hsmi=123&page=2", "https://blog.example/p?page=2"),
    ("https://site.example/?UTM_Source=x", "https://site.example/"),
    ("https://site.example/a#utm_source=feed", "https://site.example/a"),
    // Shares.
    ("https://youtu.be/dQw4w9WgXcQ?si=AbCdEf123", "https://youtu.be/dQw4w9WgXcQ"),
    ("https://youtu.be/dQw4w9WgXcQ?si=AbCdEf123&t=42", "https://youtu.be/dQw4w9WgXcQ?t=42"),
    ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&pp=ygUFaGVsbG8%3D&ab_channel=Rick", "https://www.youtube.com/watch?v=dQw4w9WgXcQ"),
    ("https://www.youtube.com/watch?v=abc&list=PL123&index=3&feature=shared", "https://www.youtube.com/watch?v=abc&list=PL123&index=3"),
    ("https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT?si=1a2b3c4d5e", "https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT"),
    ("https://x.com/someone/status/1870000000000000000?s=46&t=AbCdEfGh", "https://x.com/someone/status/1870000000000000000"),
    ("https://twitter.com/someone/status/1?ref_src=twsrc%5Etfw", "https://twitter.com/someone/status/1"),
    ("https://www.instagram.com/p/C1abcDEF/?igsh=MWQ1ZGUxMzBkMA==", "https://www.instagram.com/p/C1abcDEF/"),
    ("https://www.tiktok.com/@someone/video/7300000000000000000?is_from_webapp=1&sender_device=pc&web_id=7300", "https://www.tiktok.com/@someone/video/7300000000000000000"),
    ("https://www.linkedin.com/posts/someone_activity-7100-abcd?utm_source=share&utm_medium=member_desktop&rcm=ACoAA", "https://www.linkedin.com/posts/someone_activity-7100-abcd"),
    ("https://www.reddit.com/r/mac/comments/abc/title/?share_id=xyz&utm_content=1", "https://www.reddit.com/r/mac/comments/abc/title/"),
    ("https://www.facebook.com/share/p/abc/?mibextid=WC7FNe", "https://www.facebook.com/share/p/abc/"),
    ("https://www.facebook.com/someone/posts/123?__cft__[0]=AZW&__tn__=%2CO%2CP-R", "https://www.facebook.com/someone/posts/123"),
    ("https://medium.com/@someone/a-title-1234?source=rss----", "https://medium.com/@someone/a-title-1234"),
    ("https://apps.apple.com/us/app/things-3/id904237743?mt=12&uo=4", "https://apps.apple.com/us/app/things-3/id904237743"),
    // Shops.
    ("https://www.amazon.com/Some-Product/dp/B0ABCDEF12/ref=sr_1_3?crid=2X&keywords=mouse&qid=1700000000&sprefix=mou%2Caps%2C200&sr=8-3",
     "https://www.amazon.com/Some-Product/dp/B0ABCDEF12?keywords=mouse"),
    ("https://www.amazon.co.uk/dp/B0ABCDEF12/?tag=someone-21&linkCode=ogi&th=1&psc=1", "https://www.amazon.co.uk/dp/B0ABCDEF12/?th=1&psc=1"),
    ("https://www.amazon.de/dp/B0ABCDEF12?pd_rd_w=abc&pf_rd_p=def&pf_rd_r=ghi&pd_rd_wg=jkl&pd_rd_r=mno", "https://www.amazon.de/dp/B0ABCDEF12"),
    ("https://www.ebay.com/itm/123456789012?_trkparms=amclksrc%3DITM&_trksid=p4429486.m3561.l161211&hash=item1c", "https://www.ebay.com/itm/123456789012"),
    ("https://www.etsy.com/listing/123/a-mug?click_key=abc&click_sum=def&ref=hp_rv-1&ga_search_query=mug", "https://www.etsy.com/listing/123/a-mug"),
    ("https://www.aliexpress.com/item/1005001.html?spm=a2g0o.home.0.0&algo_pvid=abc&aff_fcid=x", "https://www.aliexpress.com/item/1005001.html"),
    // Search.
    ("https://www.google.com/search?q=swift+regex&sca_esv=abc&ei=XyZ&ved=0ahUK&oq=swift+re&gs_lp=Egxnd3", "https://www.google.com/search?q=swift+regex"),
    ("https://www.bing.com/search?q=mac+tools&form=QBLH&sp=-1&cvid=ABC", "https://www.bing.com/search?q=mac+tools"),
    // Redirects opened, and what's inside cleaned.
    ("https://www.google.com/url?sa=t&rct=j&q=&esrc=s&source=web&url=https%3A%2F%2Fexample.com%2Fpage%3Fid%3D7%26utm_source%3Dgoogle&usg=AOvVaw", "https://example.com/page?id=7"),
    ("https://l.facebook.com/l.php?u=https%3A%2F%2Fexample.com%2Fa%3Ffbclid%3DIwAR1&h=AT0", "https://example.com/a"),
    ("https://www.youtube.com/redirect?event=video_description&redir_token=QUFF&q=https%3A%2F%2Fexample.com%2Fshop&v=abc", "https://example.com/shop"),
    ("https://nam12.safelinks.protection.outlook.com/?url=https%3A%2F%2Fexample.com%2Fdoc&data=05%7C01&sdata=abc&reserved=0", "https://example.com/doc"),
    ("https://duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2F&rut=abc", "https://example.com/"),
    // In text: only the links change, punctuation and brackets stay outside.
    ("Look at this: https://example.com/a?utm_source=x. And https://youtu.be/abc?si=1!", "Look at this: https://example.com/a. And https://youtu.be/abc!"),
    ("(see https://example.com/a?utm_medium=x)", "(see https://example.com/a)"),
    ("[link](https://example.com/a?utm_medium=x)", "[link](https://example.com/a)"),
    ("https://en.wikipedia.org/wiki/Mercury_(planet)?utm_source=x", "https://en.wikipedia.org/wiki/Mercury_(planet)"),
    ("Two lines\nhttps://example.com/?fbclid=1\nhttps://example.org/?gclid=2", "Two lines\nhttps://example.com/\nhttps://example.org/"),
    ("«https://example.com/a?utm_source=x»", "«https://example.com/a»"),
    // Must not change.
    ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s", "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s"),
    ("https://github.com/xgaps/eddeh/compare/main...dev?expand=1", "https://github.com/xgaps/eddeh/compare/main...dev?expand=1"),
    ("https://github.com/apple/swift/blob/main/README.md?plain=1#L10", "https://github.com/apple/swift/blob/main/README.md?plain=1#L10"),
    ("https://www.google.com/maps/place/Beirut/@33.8,35.5,12z", "https://www.google.com/maps/place/Beirut/@33.8,35.5,12z"),
    ("https://docs.google.com/document/d/1AbC/edit?usp=sharing", "https://docs.google.com/document/d/1AbC/edit?usp=sharing"),
    ("https://example.com/search?ref=main&source=docs&s=2", "https://example.com/search?ref=main&source=docs&s=2"),
    ("https://example.com/a?t=10&si=x", "https://example.com/a?t=10&si=x"),
    ("https://zoom.us/j/123456789?pwd=abcDEF", "https://zoom.us/j/123456789?pwd=abcDEF"),
    ("https://example.com/#:~:text=hello", "https://example.com/#:~:text=hello"),
    ("The https protocol and httpbin are words, not links.", "The https protocol and httpbin are words, not links."),
    ("ftp://example.com/file?utm_source=x", "ftp://example.com/file?utm_source=x"),
    ("https://www.google.com/url?q=javascript:alert(1)", "https://www.google.com/url?q=javascript:alert(1)"),
    ("https://amazonaws.example.com/x?tag=v1", "https://amazonaws.example.com/x?tag=v1"),
    ("https://www.amazon.com/s?k=usb+c+hub&crid=ABC&sprefix=usb", "https://www.amazon.com/s?k=usb+c+hub"),
]

let htmlCases: [(String, String)] = [
    ("<a href=\"https://example.com/a?id=1&amp;utm_source=x&amp;b=2\">Read</a>", "<a href=\"https://example.com/a?id=1&amp;b=2\">Read</a>"),
    ("<p>Go to <a href='https://youtu.be/abc?si=zz'>https://youtu.be/abc?si=zz</a></p>", "<p>Go to <a href='https://youtu.be/abc'>https://youtu.be/abc</a></p>"),
]

var wrong = 0
for (copied, expected) in cases {
    let got = LinkCleaner.clean(text: copied)?.text ?? copied
    if got != expected {
        wrong += 1
        print("WRONG\n  copied   \(copied)\n  expected \(expected)\n  got      \(got)")
    }
    if LinkCleaner.hasTracking(copied) != (copied != expected) {
        wrong += 1
        print("WRONG hasTracking for \(copied)")
    }
    // Cleaning twice changes nothing more.
    if LinkCleaner.clean(text: got) != nil {
        wrong += 1
        print("WRONG second clean of \(got)")
    }
}
for (copied, expected) in htmlCases {
    let got = LinkCleaner.clean(html: copied)?.text ?? copied
    if got != expected {
        wrong += 1
        print("WRONG html\n  copied   \(copied)\n  expected \(expected)\n  got      \(got)")
    }
}

// Counts.
let counted = LinkCleaner.clean(text: "https://a.example/?utm_source=1&utm_medium=2&id=3 https://youtu.be/x?si=4")
if counted?.removed != 3 || counted?.links != 2 {
    wrong += 1
    print("WRONG counts \(String(describing: counted))")
}

// Speed: a long copy with many links.
let long = String(repeating: "Some words and https://example.com/page?id=1&utm_source=x then more words. ", count: 400)
let start = Date()
_ = LinkCleaner.clean(text: long)
let ms = Date().timeIntervalSince(start) * 1000
print(String(format: "%d cases, %d HTML; %.1f ms for %d KB with 400 links", cases.count, htmlCases.count, ms, long.utf8.count / 1024))

if wrong > 0 {
    print("\(wrong) wrong")
    exit(1)
}
print("all right")
