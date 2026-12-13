import Foundation

/// 常用地点仓储（协议在 CompanionKit，目录/装配由 App 注入；方法全 async）。
public protocol SavedPlaceRepository: Sendable {
    /// 全部条目，按 id 升序（对齐上游 Daos.kt:10-15 的 ORDER BY id ASC）。
    func all() async throws -> [SavedPlace]
    /// id <= 0 时插入并回填新 id；id > 0 时按 id upsert（不产生重复行）。
    func upsert(_ place: SavedPlace) async throws -> SavedPlace
    func delete(id: Int64) async throws
    func count() async throws -> Int
}

/// SQLite 实现。构造时接收已打开并迁移好的 SQLiteDatabase。
/// DB 调用放到后台任务，避免在主线程做同步 IO（M14c）。
public final class SQLiteSavedPlaceRepository: SavedPlaceRepository, @unchecked Sendable {
    private let database: SQLiteDatabase

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func all() async throws -> [SavedPlace] {
        try await offload { try self.loadAll() }
    }

    public func upsert(_ place: SavedPlace) async throws -> SavedPlace {
        try await offload { try self.write(place) }
    }

    public func delete(id: Int64) async throws {
        try await offload {
            try self.database.execute("DELETE FROM saved_places WHERE id = ?", [.integer(id)])
        }
    }

    public func count() async throws -> Int {
        try await offload {
            try self.database.query("SELECT COUNT(*) AS c FROM saved_places").first?.int64("c").map(Int.init) ?? 0
        }
    }

    // MARK: - 同步实现（在后台任务里跑）

    private func offload<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try work() }.value
    }

    private func loadAll() throws -> [SavedPlace] {
        let rows = try database.query("SELECT * FROM saved_places ORDER BY id ASC")
        return try rows.map(Self.place(from:))
    }

    private func write(_ place: SavedPlace) throws -> SavedPlace {
        let bindings: [SQLiteValue] = [
            .text(place.name),
            .text(place.kind.isEmpty ? "custom" : place.kind),
            .real(place.latitude),
            .real(place.longitude),
            .real(place.radiusMeters),
            .text(place.aliasesCSV),
            .text(place.parentName.trimmingCharacters(in: .whitespacesAndNewlines)),
            .text(place.coordSystem.rawValue),
            .integer(place.createdAt.millisecondsSince1970),
            .integer(place.updatedAt.millisecondsSince1970),
        ]
        let columns = "name, kind, latitude, longitude, radius_meters, aliases_csv, parent_name, coord_system, created_at_ms, updated_at_ms"
        let placeholders = "?, ?, ?, ?, ?, ?, ?, ?, ?, ?"
        if place.id > 0 {
            try database.execute(
                """
                INSERT INTO saved_places (id, \(columns))
                VALUES (?, \(placeholders))
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    kind = excluded.kind,
                    latitude = excluded.latitude,
                    longitude = excluded.longitude,
                    radius_meters = excluded.radius_meters,
                    aliases_csv = excluded.aliases_csv,
                    parent_name = excluded.parent_name,
                    coord_system = excluded.coord_system,
                    created_at_ms = excluded.created_at_ms,
                    updated_at_ms = excluded.updated_at_ms
                """,
                [.integer(place.id)] + bindings
            )
            return place
        }
        let result = try database.execute(
            "INSERT INTO saved_places (\(columns)) VALUES (\(placeholders))",
            bindings
        )
        var saved = place
        saved.id = result.lastInsertRowID
        return saved
    }

    private static func place(from row: Row) throws -> SavedPlace {
        guard let name = row.string("name"),
              let latitude = row.double("latitude"),
              let longitude = row.double("longitude") else {
            throw StoreError.invalidData(reason: "saved_places 行缺少 name/latitude/longitude")
        }
        return SavedPlace(
            id: row.int64("id") ?? 0,
            name: name,
            kind: row.string("kind") ?? "custom",
            latitude: latitude,
            longitude: longitude,
            radiusMeters: row.double("radius_meters") ?? 150,
            aliases: SavedPlace.decodeAliases(row.string("aliases_csv") ?? ""),
            parentName: row.string("parent_name") ?? "",
            coordSystem: CoordSystem(storedRaw: row.string("coord_system") ?? "wgs84"),
            createdAt: Date(millisecondsSince1970: row.int64("created_at_ms") ?? 0),
            updatedAt: Date(millisecondsSince1970: row.int64("updated_at_ms") ?? 0)
        )
    }
}

/// 内存实现（测试与库打不开时的降级态）。actor 保证并发安全。
public actor InMemorySavedPlaceRepository: SavedPlaceRepository {
    private var places: [Int64: SavedPlace] = [:]
    private var nextID: Int64 = 1

    public init(seed: [SavedPlace] = []) {
        for place in seed {
            var stored = place
            if stored.id <= 0 {
                stored.id = nextID
                nextID += 1
            } else {
                nextID = max(nextID, stored.id + 1)
            }
            places[stored.id] = stored
        }
    }

    public func all() async throws -> [SavedPlace] {
        places.values.sorted { $0.id < $1.id }
    }

    public func upsert(_ place: SavedPlace) async throws -> SavedPlace {
        var saved = place
        if saved.id <= 0 {
            saved.id = nextID
            nextID += 1
        }
        places[saved.id] = saved
        return saved
    }

    public func delete(id: Int64) async throws {
        places[id] = nil
    }

    public func count() async throws -> Int {
        places.count
    }
}
