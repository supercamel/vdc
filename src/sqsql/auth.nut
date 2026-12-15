local GLib = import("GLib")
local Gio = import("Gio")
local system = import("system")
local windows = system.os.name == "windows"
local dir = system.paths.get("script_dir", GLib.path_get_dirname(__FILE__))
local windowsRng = null
local sha256 = GLib.ChecksumType.sha256
local md5 = GLib.ChecksumType.md5

// GLib's one-shot digest functions return lowercase hex.
local nibble = array(128)
foreach (n, c in "0123456789abcdef") nibble[c] = n

local function binary(hex) {
    local bytes = array(hex.len() / 2)
    foreach (i, _ in bytes) bytes[i] = (nibble[hex[2*i]] << 4) | nibble[hex[2*i+1]]
    return sqgi.bytes_from_array(bytes)
}

local function digest(kind, data) {
    return binary(GLib.compute_checksum_for_data(kind, data))
}

local function xorBytes(a, b) {
    local bytes = array(a.len())
    foreach (i, c in a) bytes[i] = c ^ b[i]
    return sqgi.bytes_from_array(bytes)
}

local function mysql(plugin, password, salt) {
    local native = plugin == "mysql_native_password"
    if (!native && plugin != "caching_sha2_password")
        throw "SQL: unsupported MySQL authentication plugin " + plugin
    if (!password.len()) return ""
    if (salt.len() != 20) throw "SQL: invalid MySQL challenge"
    local kind = native ? GLib.ChecksumType.sha1 : sha256
    local first = digest(kind, password), second = digest(kind, first)
    return xorBytes(first, digest(kind, native ? salt + second : second + salt))
}

local function postgresMD5(user, password, salt) {
    local inner = GLib.compute_checksum_for_data(md5, password + user)
    return "md5" + GLib.compute_checksum_for_data(md5, inner + salt)
}

local function nonce() {
    if (windows) {
        if (windowsRng == null) windowsRng = import(dir + "/typelib.nut")("SqsqlRandom")
        local buffer = windowsRng.allocate(18)
        local status = windowsRng.generate(null, buffer, 18, 2) // BCRYPT_USE_SYSTEM_PREFERRED_RNG
        local bytes = windowsRng.take(buffer, 18)
        if (status != 0) throw "SQL: BCryptGenRandom failed"
        return GLib.base64_encode(bytes.get_data())
    }
    local source = Gio.File.new_for_path("/dev/urandom").read(null)
    local bytes = source.read_bytes(18, null).get_data()
    source.close(null)
    if (bytes.len() != 18) throw "SQL: failed to read SCRAM nonce"
    return GLib.base64_encode(bytes)
}

local function hmac(key, data) {
    return binary(GLib.compute_hmac_for_data(sha256, key, data))
}

// PBKDF2-HMAC-SHA256 with a single 32-byte output block (RFC 5802 Hi).
local function saltedPassword(password, salt, rounds, pause) {
    local u = hmac(password, salt + "\0\0\0\x01")
    local bytes = sqgi.bytes_to_array(u)
    for (local round = 1; round < rounds; round++) {
        if (pause != null && round % 512 == 0) pause()
        u = hmac(password, u)
        foreach (i, c in u) bytes[i] = bytes[i] ^ c
    }
    return sqgi.bytes_from_array(bytes)
}

local Scram = class {
    random = null
    first = null
    expected = null

    constructor(user, clientNonce) {
        random = clientNonce
        first = "n=" + user.replace("=", "=3D").replace(",", "=2C") + ",r=" + random
    }

    function respond(password, challenge, pause = null) {
        if (challenge.len() > 4096 || challenge.contains("\0")) throw "SQL: invalid SCRAM challenge"
        local parts = challenge.split(",")
        if (parts.len() != 3 || !parts[0].starts_with("r=" + random) ||
            parts[0].len() <= random.len() + 2 || !parts[1].starts_with("s=") ||
            !regexp(@"i=[1-9][0-9]{0,5}").match(parts[2]))
            throw "SQL: invalid SCRAM challenge"
        local rounds = parts[2].slice(2).tointeger()
        if (rounds < 4096 || rounds > 100000) throw "SQL: unsupported SCRAM iteration count"
        local encoded = parts[1].slice(2)
        if (!encoded.len() || encoded.len() > 1024) throw "SQL: invalid SCRAM salt"
        local salt = GLib.base64_decode(encoded)
        if (!salt.len() || GLib.base64_encode(salt) != encoded) throw "SQL: invalid SCRAM salt"

        local finalMessage = "c=biws," + parts[0]
        local transcript = first + "," + challenge + "," + finalMessage
        local salted = saltedPassword(password, salt, rounds, pause)
        local key = hmac(salted, "Client Key")
        local proof = xorBytes(key, hmac(digest(sha256, key), transcript))
        expected = "v=" + GLib.base64_encode(hmac(hmac(salted, "Server Key"), transcript))
        return finalMessage + ",p=" + GLib.base64_encode(proof)
    }

    function verify(message) {
        if (expected == null || message.len() != expected.len()) throw "SQL: missing SCRAM verifier"
        local mismatch = 0
        foreach (i, c in expected) mismatch = mismatch | (c ^ message[i])
        if (mismatch) throw "SQL: SCRAM server signature mismatch"
    }
}

return {mysql = mysql, postgresMD5 = postgresMD5, nonce = nonce, Scram = Scram}
