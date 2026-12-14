import XCTest
@testable import SQLite

class SchemaChangerPersistenceTests: XCTestCase {

    private func makeTempDBPath(_ name: String) -> String {
        let dir = NSTemporaryDirectory()
        return (dir as NSString).appendingPathComponent("sqlite-swift-\(name)-\(UUID().uuidString).sqlite3")
    }

    func test_dropColumnLegacy_persistsTableAcrossReconnect() throws {
        let path = makeTempDBPath("drop-col")
        defer { try? FileManager.default.removeItem(atPath: path) }

        do {
            let db = try Connection(path)
            try db.execute("""
                CREATE TABLE users (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL,
                    age INTEGER
                );
                INSERT INTO users (name, age) VALUES ('alice', 30), ('bob', 25);
            """)

            let changer = SchemaChanger(connection: db, version: SQLiteVersion(major: 3, minor: 24))
            try changer.alter(table: "users") { table in
                table.drop(column: "age")
            }

            let inMain = try db.scalar("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'users'") as? Int64
            XCTAssertEqual(inMain, 1, "Rebuilt table must remain in main schema, not temp")
        }

        // Reconnect on a fresh Connection to verify persistence on disk
        let reopened = try Connection(path)
        let rowCount = try reopened.scalar("SELECT COUNT(*) FROM users") as? Int64
        XCTAssertEqual(rowCount, 2, "Rows must survive reconnect after legacy drop column")

        let columns = try SchemaReader(connection: reopened).columnDefinitions(table: "users").map(\.name)
        XCTAssertEqual(columns, ["id", "name"])
    }

    func test_renameColumnLegacy_persistsTableAcrossReconnect() throws {
        let path = makeTempDBPath("rename-col")
        defer { try? FileManager.default.removeItem(atPath: path) }

        do {
            let db = try Connection(path)
            try db.execute("""
                CREATE TABLE users (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL,
                    age INTEGER
                );
                INSERT INTO users (name, age) VALUES ('alice', 30);
            """)

            let changer = SchemaChanger(connection: db, version: SQLiteVersion(major: 3, minor: 24))
            try changer.alter(table: "users") { table in
                table.rename(column: "age", to: "years")
            }
        }

        let reopened = try Connection(path)
        let years = try reopened.scalar("SELECT years FROM users WHERE name = 'alice'") as? Int64
        XCTAssertEqual(years, 30, "Renamed column and row data must survive reconnect")
    }

    func test_dropColumnLegacy_succeedsWithActiveForeignKeyReferences() throws {
        let path = makeTempDBPath("fk-ref")
        defer { try? FileManager.default.removeItem(atPath: path) }

        do {
            let db = try Connection(path)
            db.foreignKeys = true
            try db.execute("""
                CREATE TABLE users (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL,
                    note TEXT
                );
                CREATE TABLE orders (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    user_id INTEGER NOT NULL REFERENCES users(id)
                );
                INSERT INTO users (name, note) VALUES ('alice', 'vip');
                INSERT INTO orders (user_id) VALUES (1);
            """)

            let changer = SchemaChanger(connection: db, version: SQLiteVersion(major: 3, minor: 24))
            try changer.alter(table: "users") { table in
                table.drop(column: "note")
            }

            XCTAssertTrue(db.foreignKeys, "PRAGMA foreign_keys must be restored after migration")
        }

        let reopened = try Connection(path)
        reopened.foreignKeys = true
        XCTAssertEqual(try reopened.scalar("SELECT COUNT(*) FROM users") as? Int64, 1)
        XCTAssertEqual(try reopened.scalar("SELECT COUNT(*) FROM orders") as? Int64, 1)
        XCTAssertTrue(try reopened.foreignKeyCheck().isEmpty)
    }
}

