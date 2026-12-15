// SQLite runs in this process. All statements are prepared, stepped and finalized here.
local GLib = import("GLib")
local system = import("system")
local dir = system.paths.get("script_dir", GLib.path_get_dirname(__FILE__)) + "/"
local wire = import(dir + "wire.nut")
local load = import(dir + "typelib.nut")
local windows = system.os.name == "windows"
local sqlite = load("SqsqlSQLite", windows ?
    ["libsqlite3-0.dll", "libglib-2.0-0.dll"] : ["libsqlite3.so.0", "libglib-2.0.so.0"])

local function column(stmt, i) {
    local kind = sqlite.column_type(stmt, i)
    switch (kind) {
        case 1: return sqlite.column_int64(stmt, i)
        case 2: return sqlite.column_double(stmt, i)
        case 5: return null
    }
    // Copy the exact byte count before stepping again, including embedded NUL.
    local data = kind == 3 ? sqlite.column_text(stmt, i) : sqlite.column_blob(stmt, i)
    local size = sqlite.column_bytes(stmt, i)
    return size ? sqlite.copy_bytes(data, size).get_data() : ""
}

local function bind(stmt, i, value) {
    switch (typeof value) {
        case "null": return sqlite.bind_null(stmt, i)
        case "bool": return sqlite.bind_int64(stmt, i, value ? 1 : 0)
        case "integer": return sqlite.bind_int64(stmt, i, value)
        case "float": return sqlite.bind_double(stmt, i, value)
        // The params array keeps the immutable strings alive until finalize (SQLITE_STATIC).
        case "string": return sqlite.bind_text(stmt, i, value, value.len(), null)
    }
}

return class {
    db = null

    constructor(opt) {
        local opened = sqlite.open(opt.database)
        db = opened[1]
        if (db == null) throw "SQL: cannot open SQLite database"
        try {
            check(opened[0])
            check(sqlite.busy_timeout(db, opt.timeout * 1000))
        } catch (e) {
            close()
            throw e
        }
    }

    function close() {
        check(sqlite.close_v2(db))
        db = null
    }

    function isClosed() {
        return db == null
    }

    function check(code) {
        if (code != 0) throw wire.ServerError(null, code, sqlite.errmsg(db))
    }

    function inTransaction() {
        return sqlite.get_autocommit(db) == 0
    }

    function run(stmt, params) {
        local expected = sqlite.bind_parameter_count(stmt)
        if (params.len() != expected)
            throw "SQL: expected " + expected + " parameters, received " + params.len()
        foreach (i, value in params) check(bind(stmt, i+1, value))

        local result = wire.result(), used = {}
        local before = sqlite.total_changes64(db)
        local status = sqlite.step(stmt)
        // The first step can recompile a statement after a schema change.
        local width = sqlite.column_count(stmt)
        for (local i = 0; i < width; i++)
            wire.addColumn(result.columns, used, sqlite.column_name(stmt, i))
        while (status == 100) { // SQLITE_ROW
            local row = {}
            foreach (i, name in result.columns) row[name] <- column(stmt, i)
            result.rows.append(row)
            status = sqlite.step(stmt)
        }
        if (status != 101) check(status) // SQLITE_DONE
        // changes64 alone retains the previous DML count across SELECT and DDL.
        if (sqlite.total_changes64(db) != before) result.affectedRows = sqlite.changes64(db)
        return result
    }

    function execute(sql, params) {
        local prepared = sqlite.prepare_v2(db, sql, -1)
        check(prepared[0])
        local stmt = prepared[1], result
        if (stmt == null) throw "SQL: empty SQLite statement"
        try {
            if (strip(prepared[2]).len()) throw "SQL: expected one SQLite statement"
            result = run(stmt, params)
        } catch (e) {
            sqlite.finalize(stmt)
            throw e
        }
        check(sqlite.finalize(stmt))
        return result
    }
}
