import Foundation

/// Звери и растения на стоянках своего маршрута: из каталога встреч, по месяцу, местности и ареалу.
enum StopNature {
    static let perStop = 3
    /// Столько стоянок подряд вид не повторяется, если есть из кого выбрать.
    private static let gap = 2

    struct Seat {
        /// Не меняется между запусками, как у `RoadPeople.Seat`.
        let key: String
        let terrain: Terrain
        let point: GeoPoint
        /// Когда путник пришёл на стоянку; для стоянок впереди — сегодня.
        let date: Date
        /// Уже встреченные здесь виды: они остаются такими, какими были в тот день.
        let saved: [String]?
    }

    private struct Candidate {
        let encounter: Encounter
        /// Был на одной из последних стоянок.
        let recent: Bool
        let used: Int
        let weight: UInt64
    }

    /// Сначала то, что на этом пути встречалось реже, чтобы соседние стоянки не повторяли друг друга.
    static func assign(to seats: [Seat]) -> [[Encounter]] {
        var used: [String: Int] = [:]
        var result: [[Encounter]] = []
        for seat in seats {
            let recent = Set(result.suffix(gap).joined().map(\.id))
            let here = seat.saved.map { $0.compactMap { Encounters.byId[$0] } } ?? pick(for: seat, used: used, recent: recent)
            for e in here { used[e.id, default: 0] += 1 }
            result.append(here)
        }
        return result
    }

    private static func pick(for seat: Seat, used: [String: Int], recent: Set<String>) -> [Encounter] {
        let month = Calendar.current.component(.month, from: seat.date)
        let fitting: [Encounter] = Encounters.nature.filter {
            $0.about != nil && $0.fits(month: month, terrain: seat.terrain, at: seat.point)
        }
        var pool: [Candidate] = fitting.map { e in
            Candidate(encounter: e, recent: recent.contains(e.id), used: used[e.id] ?? 0, weight: StableHash.value(seat.key + "|" + e.id))
        }
        pool.sort { a, b in
            if a.recent != b.recent { return b.recent }
            return a.used == b.used ? a.weight > b.weight : a.used < b.used
        }

        var result: [Encounter] = []
        for candidate in pool where result.count < perStop {
            let e = candidate.encounter
            // Растений не больше одного: список называется «Кого здесь встретишь».
            if isPlant(e), result.contains(where: isPlant) { continue }
            result.append(e)
        }
        return result
    }

    private static func isPlant(_ e: Encounter) -> Bool { [.tree, .spruce, .reeds, .tulip].contains(e.icon) }
}
