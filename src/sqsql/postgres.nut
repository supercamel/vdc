// PostgreSQL protocol 3.0. Use the unnamed statement and portal for each query.
local GLib = import("GLib")
local dir = import("system").paths.get("script_dir", GLib.path_get_dirname(__FILE__)) + "/"
local wire = import(dir + "wire.nut")
local auth = import(dir + "auth.nut")
local be = wire.be

local function message(tag, body = "") {
    if (body.len() > 67108860) throw "SQL: PostgreSQL message too large"
    return tag + be(body.len() + 4, 4) + body
}

local function serverError(r) {
    local state = null, text = "PostgreSQL error"
    for (local field = r.byte(); field; field = r.byte()) {
        local value = r.cstring()
        if (field == 'C') state = value
        if (field == 'M') text = value
    }
    return {state = state, text = text}
}

local function parameter(value) {
    if (value == null) return "\xff\xff\xff\xff"
    local text
    switch (typeof value) {
        case "bool": text = value ? "t" : "f"; break
        case "float": text = format("%.17g", value); break
        case "integer": text = value.tostring(); break
        default:
            if (value.contains("\0")) throw "SQL: NUL in PostgreSQL text parameter"
            text = value
    }
    return be(text.len(), 4) + text
}

// Every query describes and executes the unnamed portal, then syncs.
local describeExecuteSync = message("D", "P\0") + message("E", "\0\0\0\0\0") + message("S")

local function extendedQuery(sql, params) {
    local bind = ["\0\0\0\0", be(params.len(), 2)]
    foreach (value in params) bind.append(parameter(value))
    bind.append("\0\0")
    // Let the server infer parameter types. Request text format in both directions.
    return message("P", "\0" + sql + "\0\0\0") + message("B", bind.join("")) + describeExecuteSync
}

local function valueOf(oid, text) {
    switch (oid) {
        case 16:
            if (text != "t" && text != "f") throw "SQL: invalid PostgreSQL boolean"
            return text == "t"
        case 20: case 21: case 23: case 26: return wire.integerValue(text)
        case 700: case 701:
            if (text == "NaN" || text == "Infinity" || text == "-Infinity") return text
            return wire.floatValue(text)
        default: return text
    }
}

local function affected(tag) {
    local parts = tag.split(" ")
    switch (parts[0]) {
        case "INSERT": case "UPDATE": case "DELETE": case "MERGE":
            return wire.integerValue(parts.top(), true)
        default: return 0
    }
}

return class {
    stream = null
    failedTransaction = false

    constructor(channel) {
        stream = channel
    }

    function login(opt) {
        if (opt.tls) {
            stream.write(be(8, 4) + be(80877103, 4))
            if (stream.read(1) != "S") throw "SQL: PostgreSQL server refused TLS"
            stream.startTLS(opt)
        }
        stream.buffer()
        local startup = be(196608, 4) + "user\0" + opt.user + "\0database\0" +
            opt.database + "\0client_encoding\0UTF8\0\0"
        stream.write(message("", startup))

        local scram = null, stage = "initial"
        local r = wire.Reader()
        while (true) {
            local tag = stream.readPostgresMessage(r)
            switch (tag) {
                case 'E':
                    local err = serverError(r)
                    stream.reject(err.state, null, err.text)
                case 'N': case 'S': case 'K': break
                case 'Z':
                    if (stage != "authenticated" || r.byte() != 'I') throw "SQL: invalid PostgreSQL startup"
                    r.finish()
                    return
                case 'R':
                    local method = r.big(4)
                    if (method == 0 && (stage == "initial" || stage == "password" || stage == "verified")) {
                        stage = "authenticated"
                    } else if (method == 10 && stage == "initial") {
                        if (r.take(r.left()).split("\0").find("SCRAM-SHA-256") == null)
                            throw "SQL: server does not offer SCRAM-SHA-256"
                        scram = auth.Scram(opt.user, auth.nonce())
                        local first = "n,," + scram.first
                        stream.write(message("p", "SCRAM-SHA-256\0" + be(first.len(), 4) + first))
                        stage = "challenge"
                    } else if (method == 11 && stage == "challenge") {
                        stream.write(message("p", scram.respond(opt.password, r.take(r.left()), stream.pause)))
                        stage = "proof"
                    } else if (method == 12 && stage == "proof") {
                        scram.verify(r.take(r.left()))
                        stage = "verified"
                    } else if (method == 5 && stage == "initial") {
                        stream.write(message("p", auth.postgresMD5(opt.user, opt.password, r.take(4)) + "\0"))
                        stage = "password"
                    } else if (method == 3 && stage == "initial" && stream.secure) {
                        stream.write(message("p", opt.password + "\0"))
                        stage = "password"
                    } else throw "SQL: unsupported or unsafe PostgreSQL authentication request " + method
                    break
                default: throw "SQL: unexpected PostgreSQL startup message"
            }
        }
    }

    function execute(sql, params) {
        stream.write(extendedQuery(sql, params))
        local result = wire.result(), types = [], err = null, complete = false
        local r = wire.Reader()
        while (true) {
            local tag = stream.readPostgresMessage(r)
            switch (tag) {
                case '1': case '2': case 'n':           // Parse, bind, no data
                case 'N': case 'S': case 'A': break     // Notice, parameter status, notification
                case 'T':
                    local count = r.big(2), used = {}
                    for (local i = 0; i < count; i++) {
                        wire.addColumn(result.columns, used, r.cstring())
                        r.skip(6) // table OID and attribute
                        types.append(r.big(4))
                        r.skip(8) // size, modifier and format
                    }
                    r.finish()
                    break
                case 'D':
                    if (r.big(2) != types.len()) throw "SQL: unexpected PostgreSQL row width"
                    local row = {}
                    foreach (i, oid in types) {
                        local n = r.big(4)
                        row[result.columns[i]] <- n == 0xffffffff ? null : valueOf(oid, r.take(n))
                    }
                    r.finish()
                    result.rows.append(row)
                    break
                case 'C': case 'I': // CommandComplete or EmptyQueryResponse
                    if (tag == 'C') result.affectedRows = affected(r.cstring())
                    r.finish()
                    complete = true
                    break
                case 'E':
                    // A new command is safe only after Sync has reached ReadyForQuery.
                    err = serverError(r)
                    break
                case 'Z':
                    local status = r.byte()
                    r.finish()
                    if (status != 'I' && status != 'T' && status != 'E') throw "SQL: invalid transaction status"
                    failedTransaction = status == 'E'
                    if (err != null) stream.reject(err.state, null, err.text)
                    if (!complete) throw "SQL: incomplete PostgreSQL response"
                    return result
                case 'G': case 'H': case 'W':
                    throw "SQL: PostgreSQL COPY streams are unsupported"
                default: throw "SQL: unexpected PostgreSQL response " + tag.tochar()
            }
        }
    }

    function quit() {
        stream.write(message("X"))
    }
}
