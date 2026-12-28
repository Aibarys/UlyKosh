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
    /// Ареал: достаточно попасть в одну из областей. Пусто — по всему Казахстану.
    var areas: [GeoArea] = []
    /// Праздничные дни в виде месяц × 100 + день. Такая встреча бывает только в эти дни, зато первой в очереди.
    var dates: Set<Int> = []
    let title: String
    /// Что случилось при встрече.
    let text: String
    /// Чем интересен вид. Есть только у зверей, птиц, рыб и растений, у явлений природы нет.
    var about: String? = nil

    func fits(month: Int, terrain: Terrain, at point: GeoPoint) -> Bool {
        months.contains(month) && (terrains?.contains(terrain) ?? true) && (areas.isEmpty || areas.contains { $0.contains(point) })
    }

    /// Природная встреча как запись коллекции «Природа».
    var fauna: Fauna? {
        kind == .nature ? Fauna(id: id, name: title, icon: icon, note: [text, about].compactMap { $0 }.joined(separator: "\n\n")) : nil
    }

    /// Вид как обитатель стоянки: вместо случая в пути короткая справка.
    var stopFauna: Fauna? {
        about.map { Fauna(id: id, name: title, icon: icon, note: $0) }
    }
}

/// Прямоугольная область на карте в градусах.
struct GeoArea: Hashable {
    let lat: ClosedRange<Double>
    let lon: ClosedRange<Double>

    func contains(_ p: GeoPoint) -> Bool { lat.contains(p.lat) && lon.contains(p.lon) }
}

enum Encounters {
    static let all: [Encounter] = nature + road
    static let byId: [String: Encounter] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    /// Встреча для этого дня, местности и места на карте. Сначала то, чего путник ещё не видел, потом то, что было давнее всего.
    /// - Parameter lastSeen: id встречи → ключ последнего дня, когда она была.
    static func pick(_ kind: Encounter.Kind, on date: Date, terrain: Terrain, at point: GeoPoint, lastSeen: [String: String]) -> Encounter? {
        let c = Calendar.current.dateComponents([.month, .day], from: date)
        let month = c.month ?? 1, monthDay = month * 100 + (c.day ?? 1)
        let pool = (kind == .nature ? nature : road).filter {
            $0.fits(month: month, terrain: terrain, at: point) && ($0.dates.isEmpty || $0.dates.contains(monthDay))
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
