import Foundation
import CryptoKit

struct Profile: Codable, Equatable {
    var id: String
    var name: String
    var color: String
}

struct Space: Codable, Equatable {
    var id: String
    var name: String
    var url: String
    var profileId: String
    var icon: String?
    var zoom: Double?
    var hibernated: Bool? // no live pages until woken
}

/// Same shape as the Electron config.json, so an existing config can be imported as-is.
/// A block of user CSS and where it applies. Cascade order is global, then profile, then space.
struct Snippet: Codable, Equatable {
    var id: String
    var name: String
    var css: String
    var enabled = true
    var scope = "global" // global | profile | space
    var target: String? // profile or space id
    var urlFilter: String? // comma-separated host globs ("*.google.com") or URL globs
    var lang: String? // "js" for JavaScript; nil or "css" for a stylesheet
    var isJS: Bool { lang == "js" }
}

struct HotKey: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32 // Carbon modifier mask
    var label: String
}

struct Config: Codable {
    var corner = "bottom-right" // top|bottom + left|right
    var width: Double?
    var height: Double?
    var sidebarWidth = 40.0
    var profiles: [Profile] = []
    var services: [Space] = []
    var active: String?
    var appearance = "system" // system | light | dark
    var showTray = true
    var showAddressBar = false
    var snippets: [Snippet] = []
    var stylesDisabled = false
    var scriptsDisabled = false
    var hotkey: HotKey?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        corner = try c.decodeIfPresent(String.self, forKey: .corner) ?? corner
        width = try c.decodeIfPresent(Double.self, forKey: .width)
        height = try c.decodeIfPresent(Double.self, forKey: .height)
        sidebarWidth = max(36, try c.decodeIfPresent(Double.self, forKey: .sidebarWidth) ?? sidebarWidth)
        profiles = try c.decodeIfPresent([Profile].self, forKey: .profiles) ?? []
        services = try c.decodeIfPresent([Space].self, forKey: .services) ?? []
        active = try c.decodeIfPresent(String.self, forKey: .active)
        appearance = try c.decodeIfPresent(String.self, forKey: .appearance) ?? appearance
        showTray = try c.decodeIfPresent(Bool.self, forKey: .showTray) ?? showTray
        showAddressBar = try c.decodeIfPresent(Bool.self, forKey: .showAddressBar) ?? false
        hotkey = try c.decodeIfPresent(HotKey.self, forKey: .hotkey)
        snippets = try c.decodeIfPresent([Snippet].self, forKey: .snippets) ?? []
        stylesDisabled = try c.decodeIfPresent(Bool.self, forKey: .stylesDisabled) ?? false
        scriptsDisabled = try c.decodeIfPresent(Bool.self, forKey: .scriptsDisabled) ?? false
        services.removeAll { s in !profiles.contains { $0.id == s.profileId } }
        if !services.contains(where: { $0.id == active }) { active = services.first?.id }
        snippets.removeAll { s in
            (s.scope == "profile" && !profiles.contains { $0.id == s.target })
                || (s.scope == "space" && !services.contains { $0.id == s.target })
        }
    }

    var isRight: Bool { corner.hasSuffix("right") }
    var isBottom: Bool { corner.hasPrefix("bottom") }
}

enum ConfigStore {
    static let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    static let url = dir.appendingPathComponent("corbro-native/config.json")
    static let legacy = dir.appendingPathComponent("corbro/config.json")

    static func load() -> Config {
        for u in [url, legacy] {
            if let d = try? Data(contentsOf: u), let c = try? JSONDecoder().decode(Config.self, from: d) { return c }
        }
        return Config()
    }

    static func save(_ c: Config) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(c).write(to: url)
    }
}

/// WKWebsiteDataStore needs a UUID; derive a stable one from the profile id.
func dataStoreID(_ profileId: String) -> UUID {
    let h = Insecure.MD5.hash(data: Data("corbro-\(profileId)".utf8))
    return UUID(uuid: h.withUnsafeBytes { $0.load(as: uuid_t.self) })
}
