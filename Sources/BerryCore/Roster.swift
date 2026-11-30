import Foundation

/// How a berry is drawn.
public enum BerryShape: String, Codable, Sendable {
    case drupelet    // raspberry / blackberry: a cluster of little spheres
    case round       // blueberry / cranberry: a smooth sphere with a crown
    case strawberry  // a cone with seeds and a leafy top
    case bunch       // currants / elderberries: small berries on a stem
}

public struct BerrySpecies: Sendable, Equatable {
    public let key: String
    public let name: String
    public let hex: String     // body colour
    public let shape: BerryShape
}

public enum Roster {
    /// Real berries only.
    public static let all: [BerrySpecies] = [
        .init(key: "strawberry", name: "Strawberry", hex: "#E5383B", shape: .strawberry),
        .init(key: "blueberry", name: "Blueberry", hex: "#3F5FBF", shape: .round),
        .init(key: "raspberry", name: "Raspberry", hex: "#D7266B", shape: .drupelet),
        .init(key: "blackberry", name: "Blackberry", hex: "#3B2A4A", shape: .drupelet),
        .init(key: "cranberry", name: "Cranberry", hex: "#B3122E", shape: .round),
        .init(key: "gooseberry", name: "Gooseberry", hex: "#8DB23A", shape: .round),
        .init(key: "cloudberry", name: "Cloudberry", hex: "#F2A23A", shape: .drupelet),
        .init(key: "lingonberry", name: "Lingonberry", hex: "#C8102E", shape: .round),
        .init(key: "elderberry", name: "Elderberry", hex: "#4A2545", shape: .bunch),
        .init(key: "huckleberry", name: "Huckleberry", hex: "#5B3F8C", shape: .round),
        .init(key: "mulberry", name: "Mulberry", hex: "#6B1E4F", shape: .drupelet),
        .init(key: "boysenberry", name: "Boysenberry", hex: "#7A1F5C", shape: .drupelet),
        .init(key: "loganberry", name: "Loganberry", hex: "#9E1B4A", shape: .drupelet),
        .init(key: "bilberry", name: "Bilberry", hex: "#2E3A7A", shape: .round),
        .init(key: "salmonberry", name: "Salmonberry", hex: "#F27A54", shape: .drupelet),
        .init(key: "thimbleberry", name: "Thimbleberry", hex: "#E0434F", shape: .drupelet),
        .init(key: "dewberry", name: "Dewberry", hex: "#4B3B6E", shape: .drupelet),
        .init(key: "wineberry", name: "Wineberry", hex: "#B0213A", shape: .drupelet),
        .init(key: "barberry", name: "Barberry", hex: "#D6402B", shape: .bunch),
        .init(key: "chokeberry", name: "Chokeberry", hex: "#2B2233", shape: .bunch),
        .init(key: "redcurrant", name: "Redcurrant", hex: "#E0242F", shape: .bunch),
        .init(key: "blackcurrant", name: "Blackcurrant", hex: "#2A1F3D", shape: .bunch),
        .init(key: "whitecurrant", name: "Whitecurrant", hex: "#E8D9A8", shape: .bunch),
        .init(key: "serviceberry", name: "Serviceberry", hex: "#6E3A7E", shape: .round),
        .init(key: "bearberry", name: "Bearberry", hex: "#CF3A32", shape: .round),
        .init(key: "crowberry", name: "Crowberry", hex: "#262338", shape: .round),
        .init(key: "tayberry", name: "Tayberry", hex: "#C2185B", shape: .drupelet),
        .init(key: "marionberry", name: "Marionberry", hex: "#3D1E3F", shape: .drupelet),
    ]

    public static func species(_ key: String) -> BerrySpecies {
        all.first { $0.key == key } ?? all[0]
    }

    /// Picks a berry nobody is using. Once every berry is taken, reuses the berry with the
    /// fewest copies and returns the next ordinal (Raspberry II, III, ...).
    public static func assign<G: RandomNumberGenerator>(existing: [(berry: String, ordinal: Int)], using rng: inout G) -> (berry: String, ordinal: Int) {
        let used = Set(existing.map(\.berry))
        let free = all.filter { !used.contains($0.key) }
        if let pick = free.randomElement(using: &rng) {
            return (pick.key, 1)
        }
        var counts: [String: Int] = [:]
        var maxOrdinal: [String: Int] = [:]
        for e in existing {
            counts[e.berry, default: 0] += 1
            maxOrdinal[e.berry] = max(maxOrdinal[e.berry] ?? 0, e.ordinal)
        }
        let fewest = counts.values.min() ?? 0
        let candidates = all.filter { (counts[$0.key] ?? 0) == fewest }
        let pick = candidates.randomElement(using: &rng) ?? all[0]
        return (pick.key, (maxOrdinal[pick.key] ?? 0) + 1)
    }

    public static func assign(existing: [(berry: String, ordinal: Int)]) -> (berry: String, ordinal: Int) {
        var rng = SystemRandomNumberGenerator()
        return assign(existing: existing, using: &rng)
    }

    public static func displayName(berry: String, ordinal: Int) -> String {
        let name = species(berry).name
        return ordinal <= 1 ? name : "\(name) \(roman(ordinal))"
    }

    public static func botId(berry: String, ordinal: Int) -> String {
        ordinal <= 1 ? berry : "\(berry)-\(ordinal)"
    }

    static func roman(_ n: Int) -> String {
        let table: [(Int, String)] = [(1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"),
                                      (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")]
        var n = n, out = ""
        for (v, s) in table { while n >= v { out += s; n -= v } }
        return out
    }
}
