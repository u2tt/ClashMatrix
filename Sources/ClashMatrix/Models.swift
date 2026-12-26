import Foundation
import CryptoKit

struct TargetSite: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var url: String
    var group: String = "常用"

    private enum CodingKeys: String, CodingKey {
        case id, name, url, group
    }

    init(id: UUID = UUID(), name: String, url: String, group: String = "常用") {
        self.id = id
        self.name = name
        self.url = url
        self.group = group
    }

    // Tolerate payloads saved before `group` existed.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        url = try c.decode(String.self, forKey: .url)
        group = try c.decodeIfPresent(String.self, forKey: .group) ?? "常用"
    }

    /// Deterministic UUID from a seed, so preset sites keep stable identity
    /// (and their matrix results) across launches and preset switches.
    static func stableID(_ seed: String) -> UUID {
        let digest = SHA256.hash(data: Data(seed.utf8))
        var bytes = [UInt8](digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        func slice(_ r: Range<Int>) -> String {
            let a = hex.index(hex.startIndex, offsetBy: r.lowerBound)
            let b = hex.index(hex.startIndex, offsetBy: r.upperBound)
            return String(hex[a..<b])
        }
        let s = "\(slice(0..<8))-\(slice(8..<12))-\(slice(12..<16))-\(slice(16..<20))-\(slice(20..<32))"
        return UUID(uuidString: s) ?? UUID()
    }
}

extension TargetSite {
    // Mirrors https://ipure.dev/link (36 sites, grouped by region),
    // plus this app's own lightweight endpoints (generate_204 / cdn-cgi/trace
    // / favicon) where the site itself would return heavy pages.
    static var ipureLinkSites: [TargetSite] {
        let raw: [(name: String, url: String, group: String)] = [
            // 中国 (10)
            ("百度", "https://www.baidu.com/favicon.ico", "中国"),
            ("淘宝", "https://www.taobao.com/favicon.ico", "中国"),
            ("京东", "https://www.jd.com/favicon.ico", "中国"),
            ("哔哩哔哩", "https://www.bilibili.com/favicon.ico", "中国"),
            ("微博", "https://weibo.com/favicon.ico", "中国"),
            ("知乎", "https://www.zhihu.com/favicon.ico", "中国"),
            ("小红书", "https://www.xiaohongshu.com/favicon.ico", "中国"),
            ("抖音", "https://www.douyin.com/favicon.ico", "中国"),
            ("腾讯", "https://www.qq.com/favicon.ico", "中国"),
            ("DeepSeek", "https://www.deepseek.com/favicon.ico", "中国"),
            // 日本 (6)
            ("Sony", "https://www.sony.com/favicon.ico", "日本"),
            ("任天堂", "https://www.nintendo.com/favicon.ico", "日本"),
            ("Yahoo! JAPAN", "https://www.yahoo.co.jp/favicon.ico", "日本"),
            ("软银", "https://www.softbank.jp/favicon.ico", "日本"),
            ("Pixiv", "https://www.pixiv.net/favicon.ico", "日本"),
            ("Crunchyroll", "https://www.crunchyroll.com/favicon.ico", "日本"),
            // 美国 (14)
            ("Apple", "https://www.apple.com/favicon.ico", "美国"),
            ("Google", "https://www.google.com/generate_204", "美国"),
            ("YouTube", "https://www.youtube.com/favicon.ico", "美国"),
            ("GitHub", "https://github.com/favicon.ico", "美国"),
            ("ChatGPT", "https://chatgpt.com/favicon.ico", "美国"),
            ("Claude", "https://claude.ai/favicon.ico", "美国"),
            ("Grok", "https://grok.com/favicon.ico", "美国"),
            ("Discord", "https://discord.com/favicon.ico", "美国"),
            ("X", "https://x.com/favicon.ico", "美国"),
            ("Amazon", "https://www.amazon.com/favicon.ico", "美国"),
            ("PayPal", "https://www.paypal.com/favicon.ico", "美国"),
            ("Cloudflare", "https://www.cloudflare.com/cdn-cgi/trace", "美国"),
            ("Bing", "https://cn.bing.com/favicon.ico", "美国"),
            ("Netflix", "https://www.netflix.com/favicon.ico", "美国"),
            // 全球 (6)
            ("Spotify", "https://open.spotify.com/favicon.ico", "全球"),
            ("Steam", "https://store.steampowered.com/favicon.ico", "全球"),
            ("Twitch", "https://www.twitch.tv/favicon.ico", "全球"),
            ("Wikipedia", "https://en.wikipedia.org/favicon.ico", "全球"),
            ("Instagram", "https://www.instagram.com/favicon.ico", "全球"),
            ("Facebook", "https://www.facebook.com/favicon.ico", "全球"),
        ]
        return raw.map {
            TargetSite(id: stableID("ipure-link-\($0.group)-\($0.name)"),
                       name: $0.name, url: $0.url, group: $0.group)
        }
    }

    static var defaults: [TargetSite] {
        // First-launch set: the most useful columns for judging nodes,
        // mixing regions from ipure.link instead of dumping all 36 columns.
        var byName: [String: TargetSite] = [:]
        for s in ipureLinkSites { byName[s.name] = s }
        let wanted = ["Google", "ChatGPT", "GitHub", "YouTube", "Claude", "Cloudflare", "百度", "哔哩哔哩"]
        var out = wanted.compactMap { byName[$0] }
        out.append(TargetSite(id: stableID("default-telegram"),
                              name: "Telegram", url: "https://web.telegram.org/favicon.ico", group: "全球"))
        out.append(TargetSite(id: stableID("default-ipure"),
                              name: "IPure", url: "https://ipure.dev/favicon.ico", group: "常用"))
        return out
    }
}

enum CellState: Equatable {
    case idle
    case testing
    case done(ms: Int)
    case failed(String)
}

/// Stable dictionary key for one matrix cell. (String keys built from
/// "node|uuid" forced allocations + hashing on every cell update.)
struct CellKey: Hashable {
    let node: String
    let targetID: UUID
}

struct ProxyNode: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let type: String
}

struct SubscriptionSource: Identifiable, Hashable {
    var id: String
    var name: String
    var file: String = ""
    var detail: String
    var nodes: [ProxyNode]

    /// Live detail line: recomputed from `file` + current node count so it
    /// stays correct after nodes are synced from the running core.
    var detailText: String {
        file.isEmpty ? detail : "\(file) · \(nodes.count) 节点"
    }
}

struct MihomoProxy: Codable {
    var type: String?
}

struct MihomoProxiesResponse: Codable {
    var proxies: [String: MihomoProxy]
}

struct MihomoDelayResponse: Codable {
    var delay: Int?
}
