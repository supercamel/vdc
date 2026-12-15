// MySQL 4.1+ packet format, also used by MariaDB.
local GLib = import("GLib")
local dir = import("system").paths.get("script_dir", GLib.path_get_dirname(__FILE__)) + "/"
local wire = import(dir + "wire.nut")
local auth = import(dir + "auth.nut")
local values = import(dir + "mysql_values.nut")
local le = wire.le

local protocol41 = 0x0200, ssl = 0x0800, secureConnection = 0x8000
local pluginAuth = 0x80000, connectWithDB = 8
local maxPacket = 0xfffffe

local function checkStatus(status) {
    if (status & 8) throw "SQL: multiple MySQL results are unsupported"
}

local function isEOF(r) {
    return r.data[0] == 254 && r.data.len() < 9
}

local function endOfFields(r) {
    if (!isEOF(r)) throw "SQL: expected MySQL EOF"
    r.skip(3)
    checkStatus(r.little(2))
}

local function count(n) {
    return n < 0 ? format("%u", n) : n
}

// The marker has already been consumed. Protocol 4.1 requires both counts,
// status and warnings, even when the OK packet completes authentication.
local function readOK(r, result = null) {
    local affected = values.length(r), id = values.length(r)
    if (affected == null || id == null) throw "SQL: invalid MySQL OK packet"
    checkStatus(r.little(2))
    r.skip(2) // warning count, optionally followed by server info
    if (result != null) {
        result.affectedRows = count(affected)
        if (id) result.insertId = count(id)
    }
}

return class {
    stream = null
    sequence = 0
    failedTransaction = false

    constructor(channel) {
        stream = channel
    }

    function send(data) {
        if (data.len() > maxPacket) throw "SQL: MySQL packet exceeds 16 MiB limit"
        stream.write(le(data.len(), 3) + sequence.tochar() + data)
        sequence = (sequence + 1) & 255
    }

    function command(data) {
        sequence = 0
        send(data)
    }

    function receive() {
        local header = wire.Reader(stream.read(4)), size = header.little(3)
        if (header.byte() != sequence) throw "SQL: MySQL packet sequence mismatch"
        sequence = (sequence + 1) & 255
        if (!size || size > maxPacket) throw "SQL: invalid or oversized MySQL packet"
        local r = wire.Reader(stream.read(size))
        if (r.data[0] == 255) {
            r.byte()
            local code = r.little(2), state = null
            if (r.left() >= 6 && r.data[r.pos] == '#') {
                r.byte()
                state = r.take(5)
            }
            stream.reject(state, code, r.take(r.left()))
        }
        return r
    }

    function login(opt) {
        local r = receive()
        if (r.byte() != 10) throw "SQL: expected MySQL v10 handshake"
        r.cstring() // server version
        r.skip(4)   // connection id
        local salt = r.take(8)
        r.byte()
        local caps = r.little(2)
        r.skip(3) // collation, status
        caps = caps | (r.little(2) << 16)
        local authLength = r.byte()
        r.skip(10)
        if (!(caps & protocol41) || !(caps & secureConnection)) throw "SQL: MySQL 4.1 protocol required"
        salt += r.take(authLength > 21 ? authLength-9 : 12)
        if (r.left()) r.byte()
        local plugin = (caps & pluginAuth) && r.left() ? r.cstring() : "mysql_native_password"

        // Request neither multi-statements nor local file transfers. Keep EOF packets.
        local flags = caps & (1 | 4 | protocol41 | 0x2000 | secureConnection | pluginAuth)
        if (opt.database.len()) {
            if (!(caps & connectWithDB)) throw "SQL: MySQL server cannot select a database at login"
            flags = flags | connectWithDB
        }
        if (opt.tls) {
            if (!(caps & ssl)) throw "SQL: MySQL server does not offer TLS"
            flags = flags | ssl
        }
        // Collation 45 is utf8mb4_general_ci on both servers.
        local prefix = le(flags, 4) + le(maxPacket, 4) + (45).tochar() + le(0, 23)
        if (opt.tls) {
            send(prefix)
            stream.startTLS(opt)
        }
        stream.buffer()
        local token = auth.mysql(plugin, opt.password, salt)
        local loginData = prefix + opt.user + "\0" + token.len().tochar() + token
        if (flags & connectWithDB) loginData += opt.database + "\0"
        if (flags & pluginAuth) loginData += plugin + "\0"
        send(loginData)

        for (local step = 0; step < 4; step++) {
            r = receive()
            local marker = r.byte()
            if (marker == 0) return readOK(r)
            if (marker == 254 && step == 0) {
                plugin = r.cstring()
                salt = r.take(r.left())
                if (salt.len() == 21 && salt[20] == 0) salt = salt.slice(0, 20)
                send(auth.mysql(plugin, opt.password, salt))
            } else if (marker == 1 && plugin == "caching_sha2_password") {
                local request = r.byte()
                if (request == 3) continue // fast authentication succeeded, OK follows
                if (request != 4) throw "SQL: unknown MySQL authentication continuation"
                if (!stream.secure) throw "SQL: full MySQL authentication requires TLS or a Unix socket"
                send(opt.password + "\0")
            } else throw "SQL: unexpected MySQL authentication response"
        }
        throw "SQL: too many MySQL authentication exchanges"
    }

    function response(binary) {
        local r = receive(), result = wire.result()
        if (r.data[0] == 0) {
            r.byte()
            readOK(r, result)
            return result
        }
        if (r.data[0] == 251) throw "SQL: LOCAL INFILE is disabled"
        local n = values.length(r), columns = [], used = {}
        if (n == null || n <= 0 || n > 65535) throw "SQL: invalid MySQL column count"
        for (local i = 0; i < n; i++) {
            local col = values.column(receive())
            columns.append(col)
            wire.addColumn(result.columns, used, col.name)
        }
        endOfFields(receive())
        for (r = receive(); !isEOF(r); r = receive())
            result.rows.append(values.row(r, result.columns, columns, binary))
        endOfFields(r)
        return result
    }

    function skipMetadata(n) {
        if (!n) return
        for (local i = 0; i < n; i++) receive()
        endOfFields(receive())
    }

    function closeStatement(id) {
        command("\x19" + id)
        stream.pending = false // COM_STMT_CLOSE has no reply
    }

    function execute(sql, params) {
        if (!params.len()) {
            command("\x03" + sql)
            return response(false)
        }

        // The caller may reuse the array while an async prepare is pending.
        local supplied = params.len(), data = values.bind(params)
        if (data.len() + 10 > maxPacket) throw "SQL: MySQL parameters too large"
        command("\x16" + sql)
        local r = receive()
        if (r.byte() != 0) throw "SQL: expected MySQL prepared statement"
        local id = r.take(4), fields = r.little(2), expected = r.little(2)
        skipMetadata(expected)
        skipMetadata(fields)
        if (supplied != expected) {
            closeStatement(id)
            throw "SQL: expected " + expected + " parameters, received " + supplied
        }
        command("\x17" + id + "\0\x01\0\0\0" + data)
        local result
        try {
            result = response(true)
        } catch (e) {
            // A server error leaves the connection usable. A broken stream does not.
            if (!stream.pending) closeStatement(id)
            throw e
        }
        closeStatement(id)
        return result
    }

    function quit() {
        command("\x01")
    }
}
