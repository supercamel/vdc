// Load private introspection metadata without changing the application's GI search path.
local Gio = import("Gio")
local GLib = import("GLib")
local system = import("system")
local dir = system.paths.get("script_dir", GLib.path_get_dirname(__FILE__))

local function compile(name, libraries, source, target) {
    local compiler = GLib.find_program_in_path("g-ir-compiler")
    if (compiler == null) throw "SQL: install g-ir-compiler or provide " + name + "-1.0.typelib"
    local temp = target + "." + GLib.uuid_string_random()
    try {
        local cmd = [compiler, source, "--output", temp]
        foreach (lib in libraries) cmd.append("--shared-library=" + lib)
        Gio.Subprocess.new(cmd, Gio.SubprocessFlags.none).wait_check(null)
        if (GLib.rename(temp, target) != 0 && !GLib.file_test(target, GLib.FileTest.is_regular))
            throw "SQL: cannot cache metadata for " + name
    } catch (e) {
        GLib.unlink(temp)
        throw e
    }
    GLib.unlink(temp)
}

return function(name, libraries = []) {
    local stem = name + "-1.0"
    local folder = dir
    if (!GLib.file_test(dir + "/" + stem + ".typelib", GLib.FileTest.is_regular)) {
        local source = dir + "/" + stem + ".gir"
        // Ooblerg installs compiled bindings on the interpreter's GI path.
        // Loading those directly also works without GIRepository-2.0.typelib.
        if (!GLib.file_test(source, GLib.FileTest.is_regular)) return import(name, "1.0")
        local key = [system.os.name, system.cpu.arch, libraries.join(","), GLib.file_get_contents(source)]
        folder = GLib.get_user_cache_dir() + "/sqsql/" +
            GLib.compute_checksum_for_data(GLib.ChecksumType.sha256, key.join("\n"))
        local target = folder + "/" + stem + ".typelib"
        if (!GLib.file_test(target, GLib.FileTest.is_regular)) {
            if (GLib.mkdir_with_parents(folder, 448) != 0) throw "SQL: cannot create metadata cache"
            compile(name, libraries, source, target)
        }
    }
    local GI = import("GIRepository", "2.0")
    GI.Repository.get_default().require_private(folder, name, "1.0", 0)
    return import(name, "1.0")
}
