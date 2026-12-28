import Foundation

/// Человек, которого путник может встретить на стоянке своего маршрута.
struct RoadPerson {
    /// Где живёт или работает: город, село, стоянка в степи, древнее место.
    enum Spot { case city, village, camp, heritage }

    let id: String
    let spots: Set<Spot>
    /// nil — в любой местности.
    let terrains: Set<Terrain>?
    let icon: Pictogram
    let name: String
    let role: String
    let story: String

    var character: Character { Character(id: id, name: name, role: role, icon: icon, story: story) }
}

enum RoadPeople {
    struct Seat {
        /// Не меняется между запусками: id населённого пункта, ключ знакового места или километр стоянки.
        let key: String
        let spot: RoadPerson.Spot
        let terrain: Terrain
    }

    /// Рассаживает людей по стоянкам: у одной и той же стоянки всегда один и тот же человек,
    /// и на одном пути никто не повторяется, пока есть незнакомые.
    static func assign(to seats: [Seat]) -> [Character?] {
        var used: [String: Int] = [:]
        return seats.map { seat in
            let pool = all.filter { $0.spots.contains(seat.spot) && ($0.terrains?.contains(seat.terrain) ?? true) }
            let fewest = pool.map { used[$0.id] ?? 0 }.min() ?? 0
            let pick = pool.filter { (used[$0.id] ?? 0) == fewest }
                .max { StableHash.value("\(seat.key)|\($0.id)") < StableHash.value("\(seat.key)|\($1.id)") }
            if let pick { used[pick.id, default: 0] += 1 }
            return pick?.character
        }
    }
}
