// Private stdin/stdout protocol. One JSON line opens the database, then
// each pair of SQL and parameters runs on that same connection until EOF.
local GLib = import("GLib")
local system = import("system")
local dir = system.paths.get("script_dir", GLib.path_get_dirname(__FILE__))
local fromFD = system.os.name == "windows" ? "win32_new_fd" : "unix_new"
local input = GLib.IOChannel[fromFD](0)
input.set_encoding(null)
input.set_line_term("\n", 1)
local db = null
local function failure(e) {
    if (typeof e == "instance" && "code" in e && "message" in e)
        return {code = e.code, error = e.message}
    return {error = e.tostring()}
}

while (true) {
    local line = input.read_line()[1]
    if (line == null) break
    local reply = {value = null}
    try {
        local args = sqgi.json.parse(line)
        if (db == null) {
            local SQLite = import(dir + "/sqlite.nut")
            db = SQLite({database = args[0], timeout = args[1]})
        } else {
            args[1].apply(@(v) typeof v == "array" ? casti2f(v[0]) : v)
            reply.value = db.execute(args[0], args[1])
            // SQLite can return infinity, including from a literal such as
            // 1e999. Keep its bits separate so JSON can carry the result.
            foreach (i, row in reply.value.rows) {
                foreach (name, v in row) {
                    if (typeof v != "float" || isfinite(v)) continue
                    if (!("special" in reply)) reply.special <- []
                    reply.special.append([i, name, castf2i(v)])
                    row[name] = null
                }
            }
        }
    } catch (e) {
        reply = failure(e)
    }
    // ON CONFLICT ROLLBACK can change autocommit even on a failed statement.
    reply.transaction <- db != null && db.inTransaction()
    print(sqgi.json.stringify(reply) + "\n")
    stdout.flush()
}
if (db != null) db.close()
