// A private SQGI worker owns the SQLite handle for this connection. Both
// sqlite3_step and the busy handler can block for an arbitrary time.
local Gio = import("Gio")
local GLib = import("GLib")
// Capture the directory while this file is the active import. Connections
// may open later in another coroutine with no active script.
local paths = import("system").paths
local dir = paths.get("script_dir", GLib.path_get_dirname(__FILE__))
local worker = GLib.build_filenamev([dir, "sqlite-worker.nut"])
local wire = import(dir + "/wire.nut")
local tasks = import(dir + "/async.nut")
local wait = tasks.wait

return class {
    _child = null
    _input = null
    _output = null
    _transaction = false

    function open(opt) {
        local exe = GLib.getenv("SQSQL_SQGI")
        if (exe == null)
            exe = "executable" in paths ? paths.executable : GLib.find_program_in_path("sqgi")
        if (exe == null) throw "SQL: set SQSQL_SQGI to the SQGI executable for async SQLite"
        local flags = Gio.SubprocessFlags.stdin_pipe | Gio.SubprocessFlags.stdout_pipe
        _child = Gio.Subprocess.new([exe, worker], flags)
        _input = Gio.DataInputStream.new(_child.get_stdout_pipe())
        _output = _child.get_stdin_pipe()
        try { request([opt.database, opt.timeout]) }
        catch (e) {
            try { close() } catch (_) {}
            throw e
        }
    }

    function close() {
        if (_child == null) return
        local child = _child
        _child = null
        try {
            // EOF asks the worker to finalize the connection and exit.
            wait(_output.close_async(0))
            wait(child.wait_check_async())
        } catch (e) {
            child.force_exit()
            throw e
        }
        wait(_input.close_async(0))
    }

    function inTransaction() {
        return _transaction
    }

    function isClosed() {
        return _child == null
    }

    function request(args) {
        local line = sqgi.json.stringify(args) + "\n", reply
        try {
            tasks.writeAll(_output, line)
            local data = wait(_input.read_line_async(0))
            if (data == null) throw "SQL: SQLite worker exited unexpectedly"
            reply = sqgi.json.parse(data)
        } catch (e) {
            try { close() } catch (_) {}
            throw e
        }
        _transaction = reply.transaction
        if ("code" in reply) throw wire.ServerError(null, reply.code, reply.error)
        if ("error" in reply) throw reply.error
        if ("special" in reply) {
            foreach (entry in reply.special)
                reply.value.rows[entry[0]][entry[1]] = casti2f(entry[2])
        }
        return reply.value
    }

    function execute(sql, params) {
        // SQL parameters are scalars. An array tags the bit pattern of
        // a non-finite float, which JSON cannot represent as a number.
        local values = params.map(@(v) typeof v == "float" && !isfinite(v) ? [castf2i(v)] : v)
        return request([sql, values])
    }
}
