import Foundation
import SQLite3

// OfflineStore owns and serializes access to this connection.
final class OfflineDatabase {
    enum Value {
        case int(Int64?), text(String), data(Data)

        static func bool(_ value: Bool) -> Self { .int(value ? 1 : 0) }

        func bind(to statement: OpaquePointer, at index: Int32) -> Int32 {
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            switch self {
            case .int(let value):
                return value.map { sqlite3_bind_int64(statement, index, $0) } ?? sqlite3_bind_null(statement, index)
            case .text(let value):
                return sqlite3_bind_text(statement, index, value, -1, transient)
            case .data(let value):
                return value.withUnsafeBytes { bytes in
                    if let base = bytes.baseAddress {
                        return sqlite3_bind_blob64(statement, index, base, UInt64(bytes.count), transient)
                    }
                    var empty: UInt8 = 0
                    return sqlite3_bind_blob64(statement, index, &empty, 0, transient)
                }
            }
        }
    }

    struct Row {
        fileprivate let statement: OpaquePointer

        func int(_ index: Int32) -> Int64 { sqlite3_column_int64(statement, index) }
        func optionalInt(_ index: Int32) -> Int64? {
            sqlite3_column_type(statement, index) == SQLITE_NULL ? nil : int(index)
        }
        func text(_ index: Int32) -> String {
            sqlite3_column_text(statement, index).map { String(cString: $0) } ?? ""
        }
        func data(_ index: Int32) -> Data {
            guard let bytes = sqlite3_column_blob(statement, index) else { return Data() }
            return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, index)))
        }
        func optionalData(_ index: Int32) -> Data? {
            sqlite3_column_type(statement, index) == SQLITE_NULL ? nil : data(index)
        }
    }

    struct StorageError: LocalizedError {
        var errorDescription: String? { "Paper couldn't read or save its offline library." }
    }

    final class Statement {
        private let handle: OpaquePointer

        fileprivate init(_ handle: OpaquePointer) { self.handle = handle }

        deinit { sqlite3_finalize(handle) }

        func run(_ values: [Value] = []) throws {
            sqlite3_reset(handle)
            sqlite3_clear_bindings(handle)
            for (index, value) in values.enumerated() {
                guard value.bind(to: handle, at: Int32(index + 1)) == SQLITE_OK else { throw StorageError() }
            }
            guard sqlite3_step(handle) == SQLITE_DONE else { throw StorageError() }
        }
    }

    private let connection: OpaquePointer

    init(url: URL) throws {
        var handle: OpaquePointer?
        let status = sqlite3_open_v2(url.path(percentEncoded: false), &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard let handle, status == SQLITE_OK else {
            sqlite3_close(handle)
            throw StorageError()
        }
        connection = handle
    }

    deinit { sqlite3_close_v2(connection) }

    func prepare(_ sql: String) throws -> Statement {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &prepared, nil) == SQLITE_OK, let handle = prepared else {
            throw StorageError()
        }
        return Statement(handle)
    }

    func script(_ sql: String) throws {
        guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else { throw StorageError() }
    }

    @discardableResult
    func transaction<T>(_ work: () throws -> T) throws -> T {
        try script("BEGIN IMMEDIATE")
        do {
            let result = try work()
            try script("COMMIT")
            return result
        } catch {
            try? script("ROLLBACK")
            throw error
        }
    }

    func run(_ sql: String, _ values: [Value] = []) throws {
        try withStatement(sql, values) { statement in
            guard sqlite3_step(statement) == SQLITE_DONE else { throw StorageError() }
        }
    }

    func query<T>(_ sql: String, _ values: [Value] = [], map: (Row) throws -> T) throws -> [T] {
        try withStatement(sql, values) { statement in
            var rows: [T] = []
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                rows.append(try map(Row(statement: statement)))
                status = sqlite3_step(statement)
            }
            guard status == SQLITE_DONE else { throw StorageError() }
            return rows
        }
    }

    private func withStatement<T>(
        _ sql: String, _ values: [Value], work: (OpaquePointer) throws -> T
    ) throws -> T {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &prepared, nil) == SQLITE_OK, let statement = prepared else {
            throw StorageError()
        }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            guard value.bind(to: statement, at: Int32(index + 1)) == SQLITE_OK else { throw StorageError() }
        }
        return try work(statement)
    }
}
