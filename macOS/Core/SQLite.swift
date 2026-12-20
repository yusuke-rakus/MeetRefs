import Foundation
import SQLite3

final class SQLite {
    enum Failure: Error {
        case database(Int32)
        case invalidRecord
    }

    enum Value {
        case text(String?)
        case integer(Int?)
        case real(Double)
    }

    private let handle: OpaquePointer

    init(url: URL) throws {
        var connection: OpaquePointer?
        let status = sqlite3_open(url.path, &connection)
        guard status == SQLITE_OK, let connection else {
            sqlite3_close(connection)
            throw Failure.database(status)
        }
        handle = connection
        sqlite3_busy_timeout(handle, 500)
        try execute("PRAGMA foreign_keys = ON")
    }

    deinit { sqlite3_close(handle) }

    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func execute(_ sql: String, _ values: [Value] = []) throws {
        try query(sql, values) { _ in }
    }

    func query(_ sql: String, _ values: [Value] = [], while shouldContinue: () -> Bool = { true },
               row: (OpaquePointer) throws -> Void) throws {
        var statement: OpaquePointer?
        let status = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard status == SQLITE_OK, let statement else { throw Failure.database(status) }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch value {
            case .text(let string?):
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                result = sqlite3_bind_text(statement, index, string, Int32(string.utf8.count), transient)
            case .integer(let number?):
                result = sqlite3_bind_int64(statement, index, Int64(number))
            case .real(let number):
                result = sqlite3_bind_double(statement, index, number)
            case .text(nil), .integer(nil):
                result = sqlite3_bind_null(statement, index)
            }
            guard result == SQLITE_OK else { throw Failure.database(result) }
        }
        while shouldContinue() {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try row(statement)
            case SQLITE_DONE: return
            default: throw Failure.database(sqlite3_errcode(handle))
            }
        }
    }

    static func text(_ row: OpaquePointer, _ column: Int32) -> String? {
        guard let bytes = sqlite3_column_text(row, column) else { return nil }
        let count = Int(sqlite3_column_bytes(row, column))
        return String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
    }

    static func integer(_ row: OpaquePointer, _ column: Int32) -> Int? {
        sqlite3_column_type(row, column) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(row, column))
    }
}
