// Values used in MySQL text rows, binary rows and COM_STMT_EXECUTE.
local GLib = import("GLib")
local dir = import("system").paths.get("script_dir", GLib.path_get_dirname(__FILE__)) + "/"
local wire = import(dir + "wire.nut")
local le = wire.le

local function length(r) {
    local n = r.byte()
    if (n < 251) return n
    if (n == 251) return null
    if (n == 252) return r.little(2)
    if (n == 253) return r.little(3)
    if (n == 254) return r.little(8)
    throw "SQL: invalid MySQL length"
}

local function field(r) {
    local n = length(r)
    return n == null ? null : r.take(n)
}

local function skipField(r) {
    local n = length(r)
    if (n != null) r.skip(n)
}

local function sized(s) {
    local n = s.len()
    if (n < 251) return n.tochar() + s
    if (n <= 65535) return "\xfc" + le(n, 2) + s
    if (n <= 0xffffff) return "\xfd" + le(n, 3) + s
    throw "SQL: MySQL parameter too large"
}

local probe = blob(4)
probe.writen(1, 'i')
local littleEndian = probe[0] == 1

local function encodeDouble(value) {
    local b = blob(8), bytes = array(8)
    b.writen(value, 'd')
    foreach (i, _ in bytes) bytes[i] = b[littleEndian ? i : 7-i]
    return sqgi.bytes_from_array(bytes)
}

local function decodeFloat(r, width) {
    local b = blob(width)
    for (local i = 0; i < width; i++) b[littleEndian ? i : width-1-i] = r.byte()
    return b.readn(width == 4 ? 'f' : 'd')
}

local function bind(params) {
    local nulls = array((params.len()+7) / 8, 0), types = [], data = []
    foreach (i, value in params) {
        switch (typeof value) {
            case "null":
                nulls[i/8] = nulls[i/8] | (1 << (i%8))
                types.append("\x06\0")
                break
            case "bool":
                types.append("\x01\0")
                data.append(value ? "\x01" : "\0")
                break
            case "integer":
                types.append("\x08\0")
                data.append(le(value, 8))
                break
            case "float":
                types.append("\x05\0")
                data.append(encodeDouble(value))
                break
            case "string":
                types.append("\xfd\0")
                data.append(sized(value))
                break
            default: throw "SQL: invalid MySQL parameter"
        }
    }
    return sqgi.bytes_from_array(nulls) + "\x01" + types.join("") + data.join("")
}

local function column(r) {
    for (local i = 0; i < 4; i++) skipField(r) // catalog, schema and two table names
    local name = field(r)
    skipField(r) // original column name
    if (length(r) != 12) throw "SQL: invalid MySQL column definition"
    r.skip(6) // charset and display width
    return {name = name, kind = r.byte(), unsigned = (r.little(2) & 32) != 0, scale = r.byte()}
}

local function textValue(r, col) {
    local value = field(r)
    if (value == null) return null
    switch (col.kind) {
        case 1: case 2: case 3: case 8: case 9: case 13:
            return wire.integerValue(value, col.unsigned)
        case 4: case 5: return wire.floatValue(value)
        default: return value
    }
}

local function temporal(r, col) {
    local t = wire.Reader(r.take(r.byte())), value
    if (col.kind == 11) {
        local negative = t.left() && t.byte() != 0
        local hours = t.left() ? t.little(4) * 24 + t.byte() : 0
        value = (negative ? "-" : "") + format("%02d:", hours)
        value += t.left() ? format("%02d:%02d", t.byte(), t.byte()) : "00:00"
    } else {
        value = t.left() ? format("%04d-%02d-%02d", t.little(2), t.byte(), t.byte()) : "0000-00-00"
        if (col.kind != 10)
            value += t.left() ? format(" %02d:%02d:%02d", t.byte(), t.byte(), t.byte()) : " 00:00:00"
    }
    local micros = t.left() ? t.little(4) : 0
    t.finish()
    if (col.scale > 0 && col.scale <= 6) value += "." + format("%06d", micros).slice(0, col.scale)
    return value
}

local function binaryValue(r, col) {
    local width
    switch (col.kind) {
        case 1: width = 1; break
        case 2: case 13: width = 2; break
        case 3: case 9: width = 4; break
        case 8: width = 8; break
        case 4: case 5: return decodeFloat(r, col.kind == 4 ? 4 : 8)
        case 6: return null
        case 7: case 10: case 11: case 12: return temporal(r, col)
        default: return field(r)
    }
    local value = r.little(width)
    if (width == 8) return col.unsigned && value < 0 ? format("%u", value) : value
    local limit = 1 << (8 * width)
    return !col.unsigned && value >= limit/2 ? value - limit : value
}

local function row(r, names, columns, binary) {
    local values = {}, bitmap
    if (binary) {
        if (r.byte() != 0) throw "SQL: invalid MySQL binary row"
        bitmap = r.take((columns.len()+9) / 8)
    }
    foreach (i, col in columns) {
        local bit = i + 2
        if (!binary) values[names[i]] <- textValue(r, col)
        else if (bitmap[bit/8] & (1 << (bit%8))) values[names[i]] <- null
        else values[names[i]] <- binaryValue(r, col)
    }
    r.finish()
    return values
}

return {length = length, field = field, bind = bind, column = column, row = row}
