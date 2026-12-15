// sqsql | SQL client for SQGI Squirrel
// SQLite drivers are loaded lazily, after this module has returned.
local GLib = import("GLib")
local root = import("system").paths.get("script_dir", GLib.path_get_dirname(__FILE__))
local dir = root + "/sqsql/"
local wire = import(dir + "wire.nut")
local MySQL = import(dir + "mysql.nut")
local Postgres = import(dir + "postgres.nut")
local tasks = import(dir + "async.nut")

local defaults = {
    driver = null, host = "localhost", port = null, socket = null,
    user = null, password = "", database = null,
    tls = null, tlsCAFile = null, timeout = 15, cancellable = null
}

local function options(input) {
    if (typeof input != "table") throw "SQL: expected a connection options table"
    local opt = clone defaults
    foreach (key, value in input) {
        if (!(key in opt)) throw "SQL: unknown option " + key
        opt[key] = value
    }
    if (typeof opt.timeout != "integer" || opt.timeout < 0 || opt.timeout > 0xffffffff)
        throw "SQL: invalid timeout"
    if (opt.driver == "sqlite") {
        foreach (key, _ in input)
            if (key != "database" && key != "driver" && key != "timeout")
                throw "SQL: invalid SQLite option " + key
        if (opt.database == null) opt.database = ":memory:"
        if (typeof opt.database != "string" || !opt.database.len() || opt.database.contains("\0"))
            throw "SQL: invalid SQLite database path"
        if (opt.timeout > 2147483) throw "SQL: invalid SQLite timeout"
        return opt
    }
    if (opt.driver == "postgresql") opt.driver = "postgres"
    if (opt.driver != "postgres" && opt.driver != "mysql" && opt.driver != "mariadb")
        throw "SQL: expected driver mysql, mariadb, postgres or sqlite"
    if (opt.port == null) opt.port = opt.driver == "postgres" ? 5432 : 3306
    if (opt.database == null) opt.database = opt.driver == "postgres" ? opt.user : ""
    if (opt.tls == null) opt.tls = opt.socket == null
    foreach (key in ["host", "user", "password", "database"]) {
        if (typeof opt[key] != "string" || opt[key].contains("\0")) throw "SQL: invalid " + key
    }
    if (!opt.user.len() || !opt.host.len()) throw "SQL: user and host must be nonempty"
    if (typeof opt.port != "integer" || opt.port < 1 || opt.port > 65535) throw "SQL: invalid port"
    if (typeof opt.tls != "bool") throw "SQL: tls must be a boolean"
    if (opt.tlsCAFile != null && (!opt.tls || typeof opt.tlsCAFile != "string" ||
        !opt.tlsCAFile.len() || opt.tlsCAFile.contains("\0")))
        throw "SQL: tlsCAFile requires TLS and a valid CA file path"
    if (opt.socket != null && (typeof opt.socket != "string" || !opt.socket.len() || opt.socket.contains("\0")))
        throw "SQL: invalid socket path"
    return opt
}

local Connection = class {
    _driver = null
    _stream = null
    _inTransaction = false

    constructor(driver, stream = null) {
        _driver = driver
        _stream = stream
    }

    function isClosed() {
        return _driver == null || (_stream == null && _driver.isClosed())
    }

    function close() {
        if (isClosed()) return
        local stream = _stream, driver = _driver
        _driver = _stream = null
        if (stream == null) return driver.close()
        if (!stream.pending) {
            try { driver.quit() } catch (_) {}
        }
        stream.close()
    }

    function execute(sql, params = []) {
        if (isClosed()) throw "SQL: connection is closed"
        // SQLite's ON CONFLICT ROLLBACK can end a transaction inside a callback.
        // Prevent later writes from silently running in autocommit mode.
        if (_inTransaction && _stream == null && !_driver.inTransaction())
            throw "SQL: transaction aborted by server"
        if (typeof sql != "string" || !sql.len() || sql.contains("\0")) throw "SQL: invalid statement"
        if (typeof params != "array" || params.len() > 65535) throw "SQL: expected up to 65535 parameters"
        foreach (i, value in params) {
            local kind = typeof value
            if (value != null && kind != "integer" && kind != "float" && kind != "bool" && kind != "string")
                throw "SQL: invalid parameter type at index " + i
        }
        try {
            local result = _driver.execute(sql, params)
            if (_stream != null) _stream.pending = false
            return result
        } catch (e) {
            // A partial read, cancellation or framing error loses synchronization.
            if (_stream != null && _stream.pending) {
                try { _stream.close() } catch (_) {}
                _driver = _stream = null
            }
            throw e
        }
    }

    function query(sql, params = []) {
        return execute(sql, params).rows
    }

    function one(sql, params = []) {
        local rows = query(sql, params)
        return rows.len() ? rows[0] : null
    }

    function scalar(sql, params = []) {
        local result = execute(sql, params)
        return result.rows.len() ? result.rows[0][result.columns[0]] : null
    }

    function transaction(callback) {
        if (_inTransaction) throw "SQL: nested transactions are unsupported"
        execute("BEGIN")
        _inTransaction = true
        local value
        try {
            value = callback(this)
            if (isClosed()) throw "SQL: connection closed during transaction"
            if (_stream != null && _driver.failedTransaction) throw "SQL: transaction aborted by server"
            execute("COMMIT")
        } catch (e) {
            _inTransaction = false
            if (!isClosed() && (_stream != null || _driver.inTransaction())) {
                try { execute("ROLLBACK") }
                catch (_) {
                    try { close() } catch (_) {}
                }
            }
            throw e
        }
        _inTransaction = false
        return value
    }
}

local function login(io, opt, transport, flushWrites) {
    local stream = transport.Stream(io, opt)
    stream.flushWrites = flushWrites
    try {
        local driver = opt.driver == "postgres" ? Postgres(stream) : MySQL(stream)
        driver.login(opt)
        stream.pending = false
        return Connection(driver, stream)
    } catch (e) {
        try { stream.close() } catch (_) {}
        throw e
    }
}

local function open(input, transport) {
    local opt = options(input)
    if (opt.driver == "sqlite") {
        if (transport == tasks) {
            local Worker = import(dir + "sqlite-async.nut")
            local driver = Worker()
            driver.open(opt)
            return Connection(driver)
        }
        local SQLite = import(dir + "sqlite.nut")
        return Connection(SQLite(opt))
    }
    // A direct socket has no output buffer. TLS and caller-supplied
    // streams may buffer writes and need a flush before reading a reply.
    return login(transport.openSocket(opt), opt, transport, opt.tls)
}

local function connectStream(io, input, transport) {
    local opt = options(input)
    if (opt.driver == "sqlite") throw "SQL: SQLite does not accept a network stream"
    if (opt.socket != null) throw "SQL: socket is only valid with connect()"
    return login(io, opt, transport, true)
}

local function withConnection(input, callback) {
    local db = open(input, wire), value
    try {
        value = callback(db)
    } catch (e) {
        try { db.close() } catch (_) {}
        throw e
    }
    db.close()
    return value
}

return {
    connect = @(input) open(input, wire),
    connectStream = @(io, input) connectStream(io, input, wire),
    withConnection = withConnection,
    connectAsync = @(input) tasks.connect(@() open(input, tasks)),
    connectStreamAsync = @(io, input) tasks.connect(@() connectStream(io, input, tasks)),
    withConnectionAsync = @(input, callback) tasks.connect(@() open(input, tasks), @(db) callback(db))
}
