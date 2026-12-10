import Foundation
import SQLite3

final class History {
    private var db: OpaquePointer?
    enum Failure: Error { case database }
    init(url: URL, legacy: [String]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw Failure.database }
        try run("CREATE TABLE IF NOT EXISTS copies (id INTEGER PRIMARY KEY, body TEXT NOT NULL)")
        try run("PRAGMA secure_delete = ON")
        if !legacy.isEmpty {
            try run("BEGIN")
            do {
                if try ids().isEmpty {
                    for text in legacy.reversed() { try add(text) }
                }
                try run("COMMIT")
            } catch {
                try? run("ROLLBACK")
                throw error
            }
        }
    }
    deinit { sqlite3_close(db) }
    private func run(_ sql: String) throws {
        guard sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK else { throw Failure.database }
    }
    private func statement(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil) == SQLITE_OK, let stmt else { throw Failure.database }
        return stmt
    }
    func ids() throws -> [Int64] {
        let stmt = try statement("SELECT id FROM copies ORDER BY id DESC")
        defer { sqlite3_finalize(stmt) }
        var result: [Int64] = []
        var code = sqlite3_step(stmt)
        while code == SQLITE_ROW {
            result.append(sqlite3_column_int64(stmt,0))
            code = sqlite3_step(stmt)
        }
        guard code == SQLITE_DONE else { throw Failure.database }
        return result
    }
    func text(_ id: Int64, limit: Int? = nil) -> String? {
        let sql = limit == nil ? "SELECT body FROM copies WHERE id=?" : "SELECT substr(body,1,?) FROM copies WHERE id=?"
        guard let stmt = try? statement(sql) else { return nil }
        defer { sqlite3_finalize(stmt) }
        if let limit { sqlite3_bind_int64(stmt,1,Int64(limit)) }
        sqlite3_bind_int64(stmt,limit == nil ? 1 : 2,id)
        guard sqlite3_step(stmt) == SQLITE_ROW, let data = sqlite3_column_text(stmt,0) else { return nil }
        return String(decoding: UnsafeBufferPointer(start:data,count:Int(sqlite3_column_bytes(stmt,0))), as:UTF8.self)
    }
    func add(_ text: String) throws {
        let stmt = try statement("INSERT INTO copies(body) VALUES (?)")
        defer { sqlite3_finalize(stmt) }
        try text.withCString { ptr in
            guard sqlite3_bind_text64(stmt,1,ptr,UInt64(text.utf8.count),nil,UInt8(SQLITE_UTF8)) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_DONE else { throw Failure.database }
            sqlite3_clear_bindings(stmt)
        }
    }
    func clear() throws { try run("DELETE FROM copies") }
}

func firstVisible(_ index: Int, count: Int) -> Int {
    max(0, min(index - 1, count - 3))
}

func wrappedIndex(_ index: Int, delta: Int, count: Int) -> Int {
    guard count > 0 else { return 0 }
    return (index + delta + count) % count
}

func previewSummary(_ text: String) -> (lines: Int, preview: String) {
    var lines = text.isEmpty ? 0 : 1
    for character in text {
        if character.isNewline { lines += 1 }
    }
    return (lines, String(text.prefix(500)))
}
