import Foundation

/// Встреча дня: зверь, растение или явление природы, либо человек, находка и случай на дороге.
struct Encounter: Identifiable, Hashable {
    enum Kind: String, CaseIterable {
        case nature, road

        /// Сколько километров нужно пройти пешком за день, чтобы встреча случилась.
        var km: Double {
            switch self {
            case .nature: return 1
            case .road: return 3
            }
        }
    }

    let id: String
    let kind: Kind
    let icon: Pictogram
    /// Месяцы, когда такое можно встретить.
    let months: Set<Int>
    /// nil — в любой местности.
    let terrains: Set<Terrain>?
    /// Праздничные дни в виде месяц × 100 + день. Такая встреча бывает только в эти дни, зато первой в очереди.
    var dates: Set<Int> = []
    let title: String
    let text: String

    /// Природная встреча как запись коллекции «Природа».
    var fauna: Fauna? {
        kind == .nature ? Fauna(id: id, name: title, icon: icon, note: text) : nil
    }
}

enum Encounters {
    static let all: [Encounter] = nature + road
    static let byId: [String: Encounter] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    /// Встреча для этого дня и местности. Сначала то, чего путник ещё не видел, потом то, что было давнее всего.
    /// - Parameter lastSeen: id встречи → ключ последнего дня, когда она была.
    static func pick(_ kind: Encounter.Kind, on date: Date, terrain: Terrain, lastSeen: [String: String]) -> Encounter? {
        let c = Calendar.current.dateComponents([.month, .day], from: date)
        let month = c.month ?? 1, monthDay = month * 100 + (c.day ?? 1)
        let pool = (kind == .nature ? nature : road).filter {
            $0.months.contains(month) && ($0.terrains?.contains(terrain) ?? true) && ($0.dates.isEmpty || $0.dates.contains(monthDay))
        }
        let key = DayKey.key(date)
        func weight(_ e: Encounter) -> UInt64 { StableHash.value("\(key)|\(e.id)") }

        // Праздник бывает раз в году: он важнее прочего, если на этот раз его ещё не было.
        let holiday = pool.filter { e in
            guard !e.dates.isEmpty else { return false }
            guard let seen = lastSeen[e.id].flatMap(DayKey.date) else { return true }
            return abs(date.timeIntervalSince(seen)) > 30 * 86_400
        }
        if let pick = holiday.max(by: { weight($0) < weight($1) }) { return pick }

        let ordinary = pool.filter(\.dates.isEmpty)
        if let pick = ordinary.filter({ lastSeen[$0.id] == nil }).max(by: { weight($0) < weight($1) }) { return pick }
        return ordinary.min { a, b in
            let x = lastSeen[a.id] ?? "", y = lastSeen[b.id] ?? ""
            return x == y ? weight(a) < weight(b) : x < y
        }
    }
}

/// Хеш, одинаковый при каждом запуске, в отличие от `Hasher`: по нему один и тот же день всегда даёт одну и ту же встречу.
enum StableHash {
    static func value(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in s.utf8 { h = (h ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        h = (h ^ (h >> 30)) &* 0xbf58_476d_1ce4_e5b9
        h = (h ^ (h >> 27)) &* 0x94d0_49bb_1331_11eb
        return h ^ (h >> 31)
    }
}
