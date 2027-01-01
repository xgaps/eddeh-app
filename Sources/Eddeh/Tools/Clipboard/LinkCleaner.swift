import Foundation

/// Takes the tracking parts out of links: `utm_source`, `fbclid`, `si` on a
/// YouTube or Spotify share, Amazon's `/ref=` and `pd_rd_*`, and so on, and
/// opens redirect wrappers (Google's `/url?q=`, Facebook's `l.php?u=`,
/// Outlook's safe links) to the link inside. Everything else in the link is
/// left exactly as it was written: parameters are dropped from the raw text,
/// never decoded and encoded again.
///
/// Ahmed, 2026-12-28, "all 6" of the tools taken from Toolbox for Mac, one
/// of them "Clean links: remove the tracking parts from a link you copied".
/// It only runs when asked (⌃⌥L, the Tools button, the Clipboard panel's
/// menu), so a copied link never changes without the person knowing.
///
/// Foundation only, so `scripts/test-link-cleaner.sh` runs it off the Mac.
enum LinkCleaner {
    struct Result: Equatable {
        /// The text with every link in it cleaned.
        var text: String
        /// Tracking parameters and path parts taken out, and redirects opened.
        var removed: Int
        /// Links that changed.
        var links: Int
    }

    // MARK: Text

    /// Cleans every http(s) link in the text. nil when nothing changed.
    static func clean(text: String) -> Result? {
        var removed = 0
        var links = 0
        var output = ""
        var last = text.startIndex
        for range in linkRanges(in: text) {
            let link = String(text[range])
            guard let (cleaned, count) = clean(link: link) else { continue }
            output += text[last..<range.lowerBound]
            output += cleaned
            last = range.upperBound
            removed += count
            links += 1
        }
        guard links > 0 else { return nil }
        output += text[last...]
        return Result(text: output, removed: removed, links: links)
    }

    /// The same for HTML, whose links may have `&amp;` between parameters.
    static func clean(html: String) -> Result? {
        var removed = 0
        var links = 0
        var output = ""
        var last = html.startIndex
        for range in linkRanges(in: html) {
            let raw = String(html[range])
            let escaped = raw.contains("&amp;")
            let link = escaped ? raw.replacingOccurrences(of: "&amp;", with: "&") : raw
            guard let (cleaned, count) = clean(link: link) else { continue }
            output += html[last..<range.lowerBound]
            output += escaped ? cleaned.replacingOccurrences(of: "&", with: "&amp;") : cleaned
            last = range.upperBound
            removed += count
            links += 1
        }
        guard links > 0 else { return nil }
        output += html[last...]
        return Result(text: output, removed: removed, links: links)
    }

    /// True when the text has at least one link that would change. Cheap
    /// enough for a context menu: texts over 20 KB are not looked at.
    static func hasTracking(_ text: String) -> Bool {
        guard text.utf8.count <= 20_000, text.range(of: "http", options: .caseInsensitive) != nil else { return false }
        return clean(text: text) != nil
    }

    // MARK: Finding links

    /// Characters that end a link in text. Square brackets and parentheses
    /// are allowed inside and trimmed at the end when they don't pair up.
    private static let stops: Set<Character> = ["<", ">", "\"", "'", "`", "\\", "{", "}", "|", "^"]
    /// Trimmed off the end: punctuation after a link in a sentence.
    private static let trailing: Set<Character> = [".", ",", ";", ":", "!", "?", "*", "_", "~", "…", "”", "’", "»", "。", "，", "、", "）", "】"]

    static func linkRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var search = text.startIndex
        while let found = text.range(of: "http", options: .caseInsensitive, range: search..<text.endIndex) {
            search = found.upperBound
            // A word that only starts with "http" ("https" in a sentence) or
            // a link inside another word ("xhttp://") is not a link.
            if found.lowerBound > text.startIndex {
                let before = text[text.index(before: found.lowerBound)]
                if before.isLetter || before.isNumber { continue }
            }
            var index = found.upperBound
            if index < text.endIndex, text[index] == "s" || text[index] == "S" { index = text.index(after: index) }
            guard text[index...].hasPrefix("://") else { continue }
            index = text.index(index, offsetBy: 3)
            var end = index
            while end < text.endIndex {
                let character = text[end]
                if character.isWhitespace || stops.contains(character) { break }
                end = text.index(after: end)
            }
            // Trim what follows a link in prose, and a closing bracket that
            // belongs to the text ("(see https://a.b/c)").
            while end > index {
                let lastCharacter = text[text.index(before: end)]
                if trailing.contains(lastCharacter) {
                    end = text.index(before: end)
                } else if lastCharacter == ")" || lastCharacter == "]" {
                    let opening: Character = lastCharacter == ")" ? "(" : "["
                    let body = text[found.lowerBound..<end]
                    if body.filter({ $0 == opening }).count < body.filter({ $0 == lastCharacter }).count {
                        end = text.index(before: end)
                    } else {
                        break
                    }
                } else {
                    break
                }
            }
            guard end > index else { continue }
            ranges.append(found.lowerBound..<end)
            search = end
        }
        return ranges
    }

    // MARK: One link

    /// The link without its tracking, and how many parts went. nil when
    /// nothing in it is tracking.
    static func clean(link: String) -> (String, Int)? {
        var link = link
        var removed = 0
        // Redirects first: the link inside is cleaned as well.
        for _ in 0..<3 {
            guard let inner = unwrap(link) else { break }
            link = inner
            removed += 1
        }
        guard let parts = Parts(link) else { return removed > 0 ? (link, removed) : nil }
        let site = Site(host: parts.host, path: parts.path)

        var path = parts.path
        if site.isAmazon, let ref = path.range(of: "/ref=") {
            // "/dp/B0…/ref=sr_1_3": the rest of that path segment.
            let rest = path[ref.upperBound...]
            let segmentEnd = rest.firstIndex(of: "/") ?? path.endIndex
            path.removeSubrange(ref.lowerBound..<segmentEnd)
            removed += 1
        }

        var query = parts.query
        if let raw = parts.query {
            let pieces = raw.split(separator: "&", omittingEmptySubsequences: false)
            let kept = pieces.filter { piece in
                guard !piece.isEmpty else { return false }
                let name = String(piece.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)[0])
                return !isTracking(name, site: site)
            }
            let dropped = pieces.filter { !$0.isEmpty }.count - kept.count
            if dropped > 0 {
                removed += dropped
                query = kept.isEmpty ? nil : kept.joined(separator: "&")
            }
        }

        var fragment = parts.fragment
        if let raw = fragment, raw.lowercased().hasPrefix("utm_") || raw.lowercased().hasPrefix("xtor=") {
            // Some newsletters put the campaign in the fragment.
            fragment = nil
            removed += 1
        }

        guard removed > 0 else { return nil }
        var result = parts.start + path
        if let query { result += "?" + query }
        if let fragment { result += "#" + fragment }
        return (result, removed)
    }

    /// A link split into its raw parts: "https://host:port", the path, the
    /// query without "?", the fragment without "#".
    struct Parts {
        var start: String
        var host: String
        var path: String
        var query: String?
        var fragment: String?

        init?(_ link: String) {
            guard let scheme = link.range(of: "://") else { return nil }
            var rest = link[scheme.upperBound...]
            var fragment: String?
            if let hash = rest.firstIndex(of: "#") {
                fragment = String(rest[rest.index(after: hash)...])
                rest = rest[..<hash]
            }
            var query: String?
            if let mark = rest.firstIndex(of: "?") {
                query = String(rest[rest.index(after: mark)...])
                rest = rest[..<mark]
            }
            let hostEnd = rest.firstIndex(of: "/") ?? rest.endIndex
            let authority = rest[..<hostEnd]
            // "user:pass@host:443" → "host"
            let hostAndPort = authority.split(separator: "@").last.map(String.init) ?? ""
            host = (hostAndPort.split(separator: ":").first.map(String.init) ?? "").lowercased()
            guard !host.isEmpty else { return nil }
            start = String(link[..<scheme.upperBound]) + authority
            path = String(rest[hostEnd...])
            self.query = query
            self.fragment = fragment
        }

        /// The decoded value of a query parameter.
        func value(_ name: String) -> String? {
            guard let query else { return nil }
            for piece in query.split(separator: "&") {
                let pair = piece.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2, LinkCleaner.decode(String(pair[0])).lowercased() == name else { continue }
                return LinkCleaner.decode(String(pair[1]))
            }
            return nil
        }
    }

    static func decode(_ text: String) -> String {
        text.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? text
    }

    // MARK: Redirects

    /// The link a redirect wrapper points to, or nil.
    static func unwrap(_ link: String) -> String? {
        guard let parts = Parts(link) else { return nil }
        let host = parts.host
        let path = parts.path.lowercased()
        var name: String?
        if Site.isGoogle(host), path == "/url" {
            // "q" is often empty when "url" holds the link.
            name = (parts.value("q") ?? "").lowercased().hasPrefix("http") ? "q" : "url"
        } else if ["l.facebook.com", "lm.facebook.com", "l.messenger.com", "l.instagram.com", "l.threads.net", "l.threads.com"].contains(host) {
            name = "u"
        } else if Site.matches(host, "youtube.com"), path == "/redirect" {
            name = "q"
        } else if host.hasSuffix(".safelinks.protection.outlook.com") {
            name = "url"
        } else if Site.matches(host, "linkedin.com"), path.hasPrefix("/redir/redirect") || path.hasPrefix("/safety/go") {
            name = "url"
        } else if host == "slack-redir.net" || host == "steamcommunity.com" && path.hasPrefix("/linkfilter") {
            name = "url"
        } else if host == "duckduckgo.com", path == "/l/" || path == "/l" {
            name = "uddg"
        } else if Site.matches(host, "vk.com"), path == "/away.php" {
            name = "to"
        } else if host == "t.umblr.com", path == "/redirect" {
            name = "z"
        }
        guard let name, let inner = parts.value(name) else { return nil }
        let lower = inner.lowercased()
        guard lower.hasPrefix("https://") || lower.hasPrefix("http://"),
              !inner.contains(where: { $0.isWhitespace }) else { return nil }
        return inner
    }

    // MARK: Which parameters are tracking

    struct Site {
        var host: String
        var path: String
        var isAmazon: Bool { Site.isBrand(host, "amazon") || host == "amzn.to" || host == "a.co" }

        init(host: String, path: String) {
            self.host = host
            self.path = path
        }

        /// "www.youtube.com" and "m.youtube.com" match "youtube.com".
        static func matches(_ host: String, _ domain: String) -> Bool {
            host == domain || host.hasSuffix("." + domain)
        }

        /// "amazon.co.uk", "www.amazon.de", "smile.amazon.com".
        static func isBrand(_ host: String, _ brand: String) -> Bool {
            let labels = host.split(separator: ".")
            guard let index = labels.firstIndex(where: { $0 == brand }) else { return false }
            // What follows is a country or .com: at most two short labels.
            let suffix = labels[(index + 1)...]
            return !suffix.isEmpty && suffix.count <= 2 && suffix.allSatisfy { $0.count <= 3 }
        }

        static func isGoogle(_ host: String) -> Bool { isBrand(host, "google") }
    }

    /// Anywhere: ad click IDs, campaign tags and mail tracking.
    private static let everywhere: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "gad_source", "gad_campaignid", "msclkid",
        "yclid", "ymclid", "twclid", "ttclid", "rdt_cid", "sccid", "li_fat_id", "epik", "srsltid",
        "igshid", "igsh", "mibextid", "fb_action_ids", "fb_action_types", "fb_ref", "fb_source",
        "mc_cid", "mc_eid", "_ga", "_gl", "_hsenc", "_hsmi", "__hssc", "__hstc", "__hsfp", "hsctatracking",
        "mkt_tok", "vero_id", "vero_conv", "wickedid", "rb_clickid", "s_cid", "s_kwcid", "ef_id", "_kx",
        "oly_anon_id", "oly_enc_id", "_openstat", "xtor", "guccounter", "guce_referrer", "guce_referrer_sig",
        "ml_subscriber", "ml_subscriber_hash", "_bta_tid", "_bta_c", "trk_contact", "trk_msg", "trk_module",
        "trk_sid", "dm_i", "__s", "irclickid", "irgwc", "cjevent", "trkid", "nr_email_referer",
        "sc_campaign", "sc_channel", "sc_content", "sc_medium", "sc_outcome", "sc_geo", "sc_country",
        "_branch_match_id", "_branch_referrer", "spm_id_from", "vd_source",
    ]
    /// Anywhere, by how the name starts.
    private static let everywherePrefixes = ["utm_", "pk_", "mtm_", "matomo_", "piwik_", "hsa_", "itm_", "elq", "__cft__", "__tn__"]

    /// By site: (does the host match, names, prefixes).
    private static let bySite: [(match: (Site) -> Bool, names: Set<String>, prefixes: [String])] = [
        ({ Site.matches($0.host, "youtube.com") || $0.host == "youtu.be" },
         ["si", "pp", "feature", "ab_channel", "source_ve_path", "embeds_referring_euri", "embeds_referring_origin", "embeds_euri"], []),
        ({ $0.host == "open.spotify.com" || $0.host == "spotify.link" }, ["si", "nd", "dl_branch", "_branch_match_id"], []),
        ({ Site.matches($0.host, "twitter.com") || Site.matches($0.host, "x.com") }, ["s", "t", "ref_src", "ref_url", "src"], []),
        ({ Site.matches($0.host, "instagram.com") }, ["igsh", "igshid", "ig_rid", "ig_mid"], []),
        ({ Site.matches($0.host, "threads.net") || Site.matches($0.host, "threads.com") }, ["xmt", "slof"], []),
        ({ Site.matches($0.host, "tiktok.com") },
         ["_r", "_t", "_d", "is_from_webapp", "sender_device", "sender_web_id", "share_app_id", "share_link_id",
          "share_item_id", "social_sharing", "u_code", "tt_from", "timestamp", "user_id", "sec_uid", "sec_user_id",
          "checksum", "web_id", "is_copy_url", "preview_pb", "refer", "enter_from", "enter_method", "share_author_id",
          "share_region", "source"], []),
        ({ Site.matches($0.host, "facebook.com") || $0.host == "fb.watch" },
         ["rdid", "sfnsn", "eav", "paipv", "comment_tracking", "ref", "notif_id", "notif_t", "extid", "hc_ref",
          "fref", "refsrc", "hc_location", "sfns", "_rdr", "_rdc", "app"], []),
        ({ Site.matches($0.host, "linkedin.com") },
         ["trk", "trackingid", "lipi", "refid", "midtoken", "midsig", "trkemail", "eid", "otptoken", "original_referer",
          "rcm", "lici", "licu", "lgcta", "lgtemp", "src", "veh"], []),
        ({ Site.matches($0.host, "reddit.com") || $0.host == "redd.it" },
         ["share_id", "rdt", "ref", "ref_source", "ref_campaign", "correlation_id", "$deep_link", "$3p", "_branch_referrer"], []),
        ({ Site.isGoogle($0.host) && ($0.path.hasPrefix("/search") || $0.path.hasPrefix("/webhp") || $0.path == "/") },
         ["ved", "ei", "sa", "usg", "oq", "gs_lcp", "gs_lp", "gs_lcrp", "gs_l", "sclient", "uact", "sxsrf", "bih",
          "biw", "rlz", "sourceid", "ie", "aqs", "dpr", "iflsig", "source", "sca_esv", "sca_upv", "fbs", "prmd",
          "cshid", "client", "gs_ssp", "stick", "uds", "sei"], []),
        ({ Site.isGoogle($0.host) && $0.path.hasPrefix("/maps") }, ["entry", "g_ep", "g_st", "shorturl", "coh", "ucbcb"], []),
        ({ $0.host == "www.bing.com" || $0.host == "bing.com" },
         ["form", "cvid", "qs", "sp", "pq", "sc", "sk", "ghc", "lq", "ghsh", "ghacc", "ghpl", "ghpls", "pc"], []),
        ({ Site.matches($0.host, "msn.com") }, ["ocid", "cvid", "pc", "ei"], []),
        ({ $0.isAmazon },
         ["ref", "ref_", "content-id", "crid", "dib", "dib_tag", "qid", "sprefix", "sr", "_encoding", "linkcode",
          "linkid", "tag", "ascsubtag", "creative", "creativeasin", "camp", "spla", "sp_csd", "social_share",
          "starsleft", "skiptwisterog", "pd_rd_w", "pd_rd_wg", "pd_rd_r", "pd_rd_i", "ie", "psf", "smid_ref"],
         ["pf_rd_", "pd_rd_"]),
        ({ Site.isBrand($0.host, "ebay") },
         ["_trkparms", "_trksid", "hash", "amdata", "mkcid", "mkrid", "campid", "toolid", "mkevt", "customid", "_from",
          "itmmeta", "itmprp", "mkpid", "emsid", "ul_noapp"], []),
        ({ Site.isBrand($0.host, "aliexpress") || Site.matches($0.host, "aliexpress.us") },
         ["spm", "scm", "sk", "terminal_id", "afsmartredirect", "utparam", "curpagelogid", "gatewayadapt", "srcsns",
          "businesstype", "platform", "channel", "_randl_shipto"],
         ["aff_", "algo_", "pdp_", "pvid"]),
        ({ Site.matches($0.host, "etsy.com") },
         ["click_key", "click_sum", "ref", "pro", "frs", "sts", "organic_search_click", "plkey", "ls", "sr_prefetch",
          "pf_from", "pop", "cns"], ["ga_"]),
        ({ Site.matches($0.host, "medium.com") }, ["source"], []),
        ({ Site.matches($0.host, "imdb.com") }, ["ref_", "pf_rd_m", "pf_rd_p", "pf_rd_r", "pf_rd_s", "pf_rd_t", "pf_rd_i"], []),
        ({ ["apps.apple.com", "music.apple.com", "podcasts.apple.com", "books.apple.com", "itunes.apple.com"].contains($0.host) },
         ["uo", "ct", "at", "itscg", "itsct", "mt", "ls"], []),
        ({ Site.matches($0.host, "pinterest.com") || Site.isBrand($0.host, "pinterest") }, ["mt", "invite_code", "sfo", "sender"], []),
        ({ Site.matches($0.host, "quora.com") }, ["ch", "oid", "share", "srid", "target_type", "dsid"], []),
        ({ Site.matches($0.host, "netflix.com") }, ["trkid", "tctx"], []),
        ({ Site.matches($0.host, "bilibili.com") || $0.host == "b23.tv" },
         ["spm_id_from", "vd_source", "share_source", "share_medium", "share_plat", "share_session_id", "share_tag",
          "share_from", "bbid", "ts", "from_spmid", "unique_k", "timestamp", "from_source", "buvid", "is_story_h5"], []),
        ({ Site.matches($0.host, "walmart.com") }, ["wl13"], ["ath"]),
        ({ Site.matches($0.host, "nytimes.com") }, ["smid", "smtyp", "unlocked_article_code", "sgrp", "partner", "referringsource"], []),
        ({ Site.matches($0.host, "substack.com") }, ["r", "triedredirect", "showwelcomeonshare", "publication_id", "post_id", "isfreemail"], []),
    ]

    static func isTracking(_ rawName: String, site: Site) -> Bool {
        var name = decode(rawName).lowercased()
        // "__cft__[0]" and "__tn__=-R" carry their names with brackets.
        if let bracket = name.firstIndex(of: "[") { name = String(name[..<bracket]) }
        if everywhere.contains(name) || everywherePrefixes.contains(where: { name.hasPrefix($0) }) { return true }
        for rule in bySite where rule.match(site) {
            if rule.names.contains(name) || rule.prefixes.contains(where: { name.hasPrefix($0) }) { return true }
        }
        return false
    }
}
