import Foundation
import MainDomain
import SQLite3

final class Database {
    private let handle: OpaquePointer

    init(_ url: URL) throws {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        // macOS temporary roots include /var → /private/var. Keep NOFOLLOW for the database itself.
        guard let parent = realpath(url.deletingLastPathComponent().path, nil) else { throw DomainError.storage }
        defer { free(parent) }
        let path = String(cString: parent) + "/" + url.lastPathComponent
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            throw DomainError.storage
        }
        handle = db
        sqlite3_busy_timeout(db, 2000)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try run("PRAGMA secure_delete=ON; PRAGMA synchronous=FULL; PRAGMA journal_mode=DELETE; PRAGMA trusted_schema=OFF;")
        try transaction {
            let version = try rows("PRAGMA user_version").first?.first ?? ""
            switch version {
            case "0":
                try run("""
                CREATE TABLE state(owner TEXT PRIMARY KEY, payload TEXT NOT NULL);
                CREATE TABLE records(owner TEXT NOT NULL, id TEXT NOT NULL, cursor INTEGER NOT NULL,
                    payload TEXT NOT NULL, PRIMARY KEY(owner,id));
                CREATE INDEX changes ON records(owner,cursor);
                CREATE TABLE receipts(owner TEXT NOT NULL, operation TEXT NOT NULL, tag TEXT NOT NULL,
                    PRIMARY KEY(owner,operation));
                PRAGMA user_version=1;
                """)
            case "1", "2": break
            default: throw DomainError.damaged
            }
            if version == "0" || version == "1" {
                // Additive migration. Preserve records, tombstones, receipts and the original sealed headers.
                try run("""
                CREATE TABLE epochs(owner TEXT PRIMARY KEY, value TEXT NOT NULL);
                CREATE TABLE devices(owner TEXT NOT NULL, id TEXT NOT NULL, payload TEXT NOT NULL,
                    PRIMARY KEY(owner,id));
                CREATE TABLE seen(owner TEXT NOT NULL, device TEXT NOT NULL, nonce TEXT NOT NULL,
                    received INTEGER NOT NULL, PRIMARY KEY(owner,device,nonce));
                CREATE INDEX seen_time ON seen(owner,device,received);
                PRAGMA user_version=2;
                """)
            }
            for table in ["state", "records", "receipts", "epochs", "devices", "seen"] {
                try rows("SELECT owner FROM " + table + " LIMIT 0")
            }
        }
    }

    deinit { sqlite3_close(handle) }

    private func run(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw DomainError.storage }
    }

    func transaction<T>(_ block: () throws -> T) throws -> T {
        try run("BEGIN IMMEDIATE")
        do {
            let value = try block()
            try run("COMMIT")
            return value
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    @discardableResult
    func rows(_ sql: String, _ args: [String] = []) throws -> [[String]] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else { throw DomainError.storage }
        defer { sqlite3_finalize(stmt) }
        for (i, arg) in args.enumerated() {
            guard sqlite3_bind_text(stmt, Int32(i+1), arg, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
            else { throw DomainError.storage }
        }
        var result = [[String]]()
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                result.append(try (0..<sqlite3_column_count(stmt)).map {
                    guard let text = sqlite3_column_text(stmt, $0) else { throw DomainError.damaged }
                    return String(cString: text)
                })
            case SQLITE_DONE: return result
            default: throw DomainError.storage
            }
        }
    }
}
