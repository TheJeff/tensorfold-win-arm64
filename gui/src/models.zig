//! Model inventory: scans the repo's models folder, reads checkpoint metadata,
//! and merges per-model launch profiles from gui/models.json.
const std = @import("std");
const win = @import("win32.zig");
const util = @import("util.zig");

pub const EnvVar = struct { key: []const u8, value: []const u8 };

/// The serve command line as data instead of as Zig. Placeholders are filled per model
/// -- {dir} {name} {port} {parallel} {context} {cache_gib} {root} -- and {extra_args}
/// expands to that model's own extra_args list, possibly to nothing. Every other token
/// is passed through verbatim, so adding an engine flag is an edit to a JSON file and
/// not a rebuild of the GUI.
pub const default_argv = [_][]const u8{
    "serve",              "{dir}",              "--name",             "{name}",
    "--host",             "{host}",             "--port",             "{port}",
    "--parallel",         "{parallel}",         "--context",          "{context}",
    "--prompt-cache-gib", "{cache_gib}",        "--dashboard",        "--metrics-open",
    "{extra_args}",
};

pub const serve_rel = "gui/serve.json";

pub const Profile = struct {
    port: u16 = 8082,
    parallel: u32 = 4,
    context: u32 = 131072,
    cache_gib: u32 = 4,
    /// Launch with --host 0.0.0.0 instead of 127.0.0.1 (LAN/tailnet exposure).
    bind_all: bool = false,
    /// Empty means "the model's display name". Set it to give the served --name
    /// (the id /health, /stats and /v1/models report, what clients must quote)
    /// a shell-friendly form -- e.g. dashes instead of the display name's spaces
    /// -- without renaming the checkpoint folder.
    name: []const u8 = "",
    env: []const EnvVar = &.{},
    extra_args: []const []const u8 = &.{},
    /// Empty means "use the catalog template". Set it to give one model its own command.
    argv: []const []const u8 = &.{},
};

pub const Model = struct {
    dir: []const u8,
    name: []const u8,
    family: []const u8,
    quant: []const u8,
    bytes: u64 = 0,
    shards: u32 = 0,
    drafter: []const u8 = "",
    /// Empty means "the catalog's exe". Set per model when a checkpoint needs its own
    /// engine install (e.g. a port branch like zig-out-v138-fitq beside zig-out-v127).
    exe: []const u8 = "",
    profile: Profile = .{},
};

pub const Catalog = struct {
    exe: []const u8,
    root: []const u8,
    models: []Model,
    warnings: []const []const u8,
    serve_argv: []const []const u8 = &default_argv,
    /// Which file the template was read from, so the UI can name it rather than guess.
    serve_src: []const u8 = "(built-in default)",
};

pub const config_rel = "gui/models.json";

/// The engine binary from gui/models.json's "exe" field, when it names a file that
/// exists; otherwise the caller's default. The field used to be write-only (save()
/// recorded it while main.zig hard-coded the path), so an engine swap silently kept
/// launching the old install. Reading it makes the swap a JSON edit -- the same
/// serve-command-as-data design the argv template already follows.
pub fn configuredExe(io: std.Io, a: std.mem.Allocator, root: []const u8, default: []const u8) []const u8 {
    var dir = std.Io.Dir.openDirAbsolute(io, root, .{}) catch return default;
    defer dir.close(io);
    const cfg = readJson(a, io, dir, config_rel) orelse return default;
    const exe = strOf(objGet(cfg, "exe"));
    if (exe.len == 0) return default;
    const parent = std.fs.path.dirname(exe) orelse return default;
    const base = std.fs.path.basename(exe);
    var ed = std.Io.Dir.openDirAbsolute(io, parent, .{}) catch return default;
    defer ed.close(io);
    _ = ed.statFile(io, base, .{}) catch return default;
    return a.dupe(u8, exe) catch default;
}

/// Directory holding this GUI's own exe. serve.json beside the exe wins over the one in
/// gui/, which keeps the launch command editable even from a build tree that is not a
/// checkout -- the exe is the thing you actually run, so its neighbourhood is where you
/// look for it.
pub fn selfExeDir(a: std.mem.Allocator) ?[]const u8 {
    var buf: [1024]u16 = undefined;
    const n = win.GetModuleFileNameW(null, &buf, buf.len);
    if (n == 0 or n >= buf.len) return null;
    const path = std.unicode.utf16LeToUtf8Alloc(a, buf[0..n]) catch return null;
    return std.fs.path.dirname(path) orelse ".";
}

/// The argv template, from the first place it is found. Order matters and is deliberate:
/// an explicit override, then beside the exe you are running, then the checked-in one.
fn loadServeArgv(
    a: std.mem.Allocator,
    io: std.Io,
    root: []const u8,
    env: ?*const std.process.Environ.Map,
) struct { argv: []const []const u8, src: []const u8 } {
    var cand: [4][]const u8 = .{ "", "", "", "" };
    var n: usize = 0;
    if (env) |e| {
        if (e.get("TENSORFOLD_GUI_SERVE_JSON")) |p| {
            if (p.len > 0) {
                cand[n] = p;
                n += 1;
            }
        }
    }
    if (selfExeDir(a)) |d| {
        cand[n] = std.fmt.allocPrint(a, "{s}/serve.json", .{d}) catch "";
        n += 1;
    }
    cand[n] = std.fmt.allocPrint(a, "{s}/{s}", .{ root, serve_rel }) catch "";
    n += 1;
    cand[n] = std.fmt.allocPrint(a, "{s}/serve.json", .{root}) catch "";
    n += 1;

    for (cand[0..n]) |path| {
        if (path.len == 0) continue;
        const d = std.fs.path.dirname(path) orelse continue;
        const base = std.fs.path.basename(path);
        var dir = std.Io.Dir.openDirAbsolute(io, d, .{}) catch continue;
        defer dir.close(io);
        const text = dir.readFileAlloc(io, base, a, .limited(1 << 20)) catch continue;
        const parsed = std.json.parseFromSliceLeaky(std.json.Value, a, text, .{}) catch continue;
        const list = objGet(parsed, "argv") orelse continue;
        switch (list) {
            .array => |arr| {
                if (arr.items.len == 0) continue;
                const out = a.alloc([]const u8, arr.items.len) catch continue;
                var bad = false;
                for (arr.items, 0..) |v, k| {
                    const s = strOf(v);
                    if (s.len == 0) bad = true else out[k] = s;
                }
                if (bad) continue; // a null or "" token would pass an empty argument
                return .{ .argv = out, .src = path };
            },
            else => continue,
        }
    }
    return .{ .argv = &default_argv, .src = "(built-in default)" };
}

/// First run writes the template next to models.json so there is something to edit.
/// It never overwrites: a malformed serve.json must stay on disk to be read and fixed.
fn writeServeDefaults(io: std.Io, root: []const u8) void {
    var dir = std.Io.Dir.openDirAbsolute(io, root, .{}) catch return;
    defer dir.close(io);
    if (dir.statFile(io, serve_rel, .{})) |_| {
        return;
    } else |err| {
        if (err != error.FileNotFound) return;
    }
    writeJsonAtomic(io, dir, serve_rel, .{ .argv = default_argv }, false) catch {};
}

fn writeJsonAtomic(io: std.Io, dir: std.Io.Dir, path: []const u8, value: anytype, replace: bool) !void {
    // The temporary file lives beside the destination. Flush it before publishing
    // so an interrupted write leaves the old config intact. A crash may leave an
    // orphaned temporary file beside it; cleanup runs on ordinary failures.
    var tmp = try dir.createFileAtomic(io, path, .{ .replace = replace });
    defer tmp.deinit(io);
    var buf: [4096]u8 = undefined;
    var writer = tmp.file.writerStreaming(io, &buf);
    try std.json.Stringify.value(value, .{ .whitespace = .indent_2 }, &writer.interface);
    try writer.interface.writeByte('\n');
    try writer.interface.flush();
    try tmp.file.sync(io);
    if (replace) {
        // Check again after writing the temporary file, since an editor may have
        // changed the destination's attributes while we were serializing.
        const current = try openConfigForSave(io, dir, path);
        current.close(io);
        try tmp.replace(io);
    } else {
        try tmp.link(io);
    }
}

fn readJson(a: std.mem.Allocator, io: std.Io, dir: std.Io.Dir, name: []const u8) ?std.json.Value {
    const text = dir.readFileAlloc(io, name, a, .limited(64 << 20)) catch return null;
    return std.json.parseFromSliceLeaky(std.json.Value, a, text, .{}) catch null;
}

fn strOf(v: ?std.json.Value) []const u8 {
    const val = v orelse return "";
    return switch (val) {
        .string => |s| s,
        else => "",
    };
}

fn objGet(v: std.json.Value, key: []const u8) ?std.json.Value {
    return switch (v) {
        .object => |o| o.get(key),
        else => null,
    };
}

/// Directory name -> display name: "Nemotron-3.5-Bolt-74B-A9B-24GB" -> "Nemotron 3.5 Bolt 74B A9B 24GB"
fn prettyName(a: std.mem.Allocator, dir_name: []const u8) []const u8 {
    var out = a.alloc(u8, dir_name.len) catch return dir_name;
    for (dir_name, 0..) |ch, i| out[i] = if (ch == '-' or ch == '_') ' ' else ch;
    return out;
}

fn lowerContains(haystack: []const u8, needle: []const u8) bool {
    if (needle.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        var match = true;
        for (needle, 0..) |c, j| {
            const h = std.ascii.toLower(haystack[i + j]);
            if (h != c) {
                match = false;
                break;
            }
        }
        if (match) return true;
    }
    return false;
}

fn scanDir(a: std.mem.Allocator, io: std.Io, root: []const u8, dir_name: []const u8) ?struct {
    bytes: u64,
    shards: u32,
    family: []const u8,
    quant: []const u8,
    is_drafter: bool,
} {
    var path_buf: [1024]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "{s}/models/{s}", .{ root, dir_name }) catch return null;
    var dir = std.Io.Dir.openDirAbsolute(io, path, .{ .iterate = true }) catch return null;
    defer dir.close(io);

    var bytes: u64 = 0;
    var shards: u32 = 0;
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind == .directory) {
            // some exports keep the shards in a tensors/ subfolder
            var sub = dir.openDir(io, entry.name, .{ .iterate = true }) catch continue;
            defer sub.close(io);
            var sit = sub.iterate();
            while (sit.next(io) catch null) |se| {
                if (se.kind == .directory) continue;
                if (std.mem.endsWith(u8, se.name, ".safetensors")) shards += 1;
                const st = sub.statFile(io, se.name, .{}) catch continue;
                bytes += st.size;
            }
            continue;
        }
        if (std.mem.endsWith(u8, entry.name, ".safetensors")) shards += 1;
        const st = dir.statFile(io, entry.name, .{}) catch continue;
        bytes += st.size;
    }

    const cfg = readJson(a, io, dir, "config.json") orelse return null;
    var family: []const u8 = "";
    if (objGet(cfg, "llm_config")) |llm| family = strOf(objGet(llm, "model_type"));
    if (family.len == 0) family = strOf(objGet(cfg, "model_type"));
    if (family.len == 0) {
        if (objGet(cfg, "architectures")) |arch| switch (arch) {
            .array => |arr| if (arr.items.len > 0) {
                family = strOf(arr.items[0]);
            },
            else => {},
        };
    }
    var quant: []const u8 = strOf(objGet(cfg, "dtype"));
    if (readJson(a, io, dir, "hf_quant_config.json")) |qc| {
        if (objGet(qc, "quantization")) |q| {
            const algo = strOf(objGet(q, "quant_algo"));
            if (algo.len > 0) quant = algo;
        }
    }
    // drafters are named for it; a checkpoint still downloading must not be
    // mistaken for one just because it has few shards yet. "dflash" covers the
    // FITQ DFlash2 drafter packs (Qwen4-35B-A3B-DFlash2-FITQ-*.00bpw).
    const is_drafter = lowerContains(dir_name, "lil") or lowerContains(dir_name, "draft") or lowerContains(dir_name, "corr") or lowerContains(dir_name, "dflash");
    return .{ .bytes = bytes, .shards = shards, .family = family, .quant = quant, .is_drafter = is_drafter };
}

fn commonPrefixLen(a: []const u8, b: []const u8) usize {
    var i: usize = 0;
    while (i < a.len and i < b.len and a[i] == b[i]) : (i += 1) {}
    return i;
}

/// Absolute config paths must agree all the way back to the drive or share.
/// Relative paths must match whole components at the end of the scanned path.
fn matchesDir(model_dir: []const u8, config_dir: []const u8) bool {
    const eql = std.os.windows.eqlIgnoreCaseWtf8;
    if (std.fs.path.isAbsoluteWindows(config_dir)) {
        const path = std.fs.path;
        if (path.getWin32PathType(u8, model_dir) != path.getWin32PathType(u8, config_dir)) return false;
        // Treat both slash styles alike, including repeated separators from a root
        // that already ends in a slash when the scanner appends "/models".
        var model_parts = std.mem.tokenizeAny(u8, model_dir, "/\\");
        var config_parts = std.mem.tokenizeAny(u8, config_dir, "/\\");
        while (model_parts.next()) |part| {
            if (!eql(part, config_parts.next() orelse return false)) return false;
        }
        return config_parts.next() == null;
    }

    const Components = std.fs.path.ComponentIterator(.windows, u8);
    var config_parts = Components.init(config_dir);
    var model_parts = Components.init(model_dir);
    if (config_parts.root()) |drive| {
        const model_root = model_parts.root() orelse return false;
        if (model_root.len < drive.len or !eql(model_root[0..drive.len], drive)) return false;
    }

    var part = config_parts.last() orelse return false;
    var model_part = model_parts.last() orelse return false;
    while (true) {
        if (!eql(model_part.name, part.name)) return false;
        part = config_parts.previous() orelse return true;
        model_part = model_parts.previous() orelse return false;
    }
}

/// Reads gui/models.json profiles into the scanned catalog. Missing entries keep defaults.
fn applyConfig(a: std.mem.Allocator, io: std.Io, root: []const u8, models: []Model) void {
    var dir = std.Io.Dir.openDirAbsolute(io, root, .{}) catch return;
    defer dir.close(io);
    const cfg = readJson(a, io, dir, config_rel) orelse return;
    const list = objGet(cfg, "models") orelse return;
    switch (list) {
        .array => |arr| {
            for (arr.items) |item| {
                const dir_name = strOf(objGet(item, "dir"));
                for (models) |*m| {
                    if (!matchesDir(m.dir, dir_name)) continue;
                    if (objGet(item, "port")) |v| if (v == .integer) {
                        m.profile.port = @intCast(@max(1, @min(65535, v.integer)));
                    };
                    if (objGet(item, "parallel")) |v| if (v == .integer) {
                        m.profile.parallel = @intCast(@max(1, @min(512, v.integer)));
                    };
                    if (objGet(item, "context")) |v| if (v == .integer) {
                        m.profile.context = @intCast(@max(512, @min(1 << 21, v.integer)));
                    };
                    if (objGet(item, "cache_gib")) |v| if (v == .integer) {
                        m.profile.cache_gib = @intCast(@max(0, @min(256, v.integer)));
                    };
                    if (objGet(item, "bind_all")) |v| if (v == .bool) {
                        m.profile.bind_all = v.bool;
                    };
                    if (objGet(item, "name")) |v| if (v == .string) {
                        // The id this model serves as: overrides the display name in
                        // the spawned --name so clients see dashes, not spaces.
                        m.profile.name = v.string;
                    };
                    if (objGet(item, "drafter")) |v| if (v == .string) {
                        m.drafter = v.string;
                    };
                    if (objGet(item, "exe")) |v| if (v == .string) {
                        // A model's own engine install: overrides the catalog exe for
                        // this model only, so engine branches (v127, v138, v138-fitq)
                        // can serve beside each other from one list.
                        m.exe = v.string;
                    };
                    if (objGet(item, "env")) |env| switch (env) {
                        .object => |o| {
                            var list2 = a.alloc(EnvVar, o.count()) catch continue;
                            var idx: usize = 0;
                            var eit = o.iterator();
                            while (eit.next()) |e| {
                                list2[idx] = .{ .key = e.key_ptr.*, .value = strOf(e.value_ptr.*) };
                                idx += 1;
                            }
                            m.profile.env = list2[0..idx];
                        },
                        else => {},
                    };
                    if (objGet(item, "extra_args")) |extra| switch (extra) {
                        .array => |arr2| {
                            var list3 = a.alloc([]const u8, arr2.items.len) catch continue;
                            for (arr2.items, 0..) |v, i| list3[i] = strOf(v);
                            m.profile.extra_args = list3;
                        },
                        else => {},
                    };
                    // A model may carry its whole command, which is how one checkpoint
                    // gets --vision while its sibling stays text-only.
                    if (objGet(item, "argv")) |av| switch (av) {
                        .array => |arr3| {
                            if (arr3.items.len == 0) continue;
                            var list4 = a.alloc([]const u8, arr3.items.len) catch continue;
                            var ok = true;
                            for (arr3.items, 0..) |v, i| {
                                const s = strOf(v);
                                if (s.len == 0) ok = false else list4[i] = s;
                            }
                            if (ok) m.profile.argv = list4;
                        },
                        else => {},
                    };
                }
            }
        },
        else => {},
    }
}

pub fn save(a: std.mem.Allocator, io: std.Io, cat: Catalog) void {
    saveChecked(a, io, cat) catch {};
}

pub fn saveChecked(_: std.mem.Allocator, io: std.Io, cat: Catalog) !void {
    // The GUI passes its catalog arena. Use separate scratch storage so each edit
    // releases the copy of the JSON immediately instead of retaining it until rescan.
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    const a = scratch.allocator();

    const dir = try std.Io.Dir.openDirAbsolute(io, cat.root, .{});
    defer dir.close(io);
    const text = blk: {
        const file = openConfigForSave(io, dir, config_rel) catch |err| switch (err) {
            error.FileNotFound => return writeDefaults(a, io, dir, cat.exe, cat.models),
            else => return err,
        };
        defer file.close(io);
        var reader = file.reader(io, &.{});
        break :blk reader.interface.allocRemaining(a, .limited(64 << 20)) catch |err| switch (err) {
            error.ReadFailed => return reader.err.?,
            else => return err,
        };
    };
    // Keep unknown numbers verbatim, including values that a float would round.
    var cfg = try std.json.parseFromSliceLeaky(std.json.Value, a, text, .{ .parse_numbers = false });
    if (cfg != .object) return error.InvalidModelConfig;
    const list = cfg.object.getPtr("models") orelse return error.InvalidModelConfig;
    if (list.* != .array) return error.InvalidModelConfig;

    const matched = try a.alloc(bool, cat.models.len);
    @memset(matched, false);
    var changed = false;
    for (list.array.items) |*item| {
        const dir_name = strOf(objGet(item.*, "dir"));
        for (cat.models, matched) |m, *seen| {
            if (!matchesDir(m.dir, dir_name)) continue;
            changed = (try putEditableFields(a, &item.object, m.profile)) or changed;
            seen.* = true;
            break;
        }
    }
    for (cat.models, matched) |m, seen| {
        if (seen) continue;
        var row: std.json.ObjectMap = .{};
        try row.put(a, "dir", .{ .string = m.dir });
        _ = try putEditableFields(a, &row, m.profile);
        // Save the GUI edits without pinning defaults inferred from the model family.
        try list.array.append(.{ .object = row });
        changed = true;
    }
    // Preserve the user's original bytes when the profile already matches.
    if (changed) try writeJsonAtomic(io, dir, config_rel, ConfigJson{ .value = cfg }, true);
}

fn openConfigForSave(io: std.Io, dir: std.Io.Dir, path: []const u8) !std.Io.File {
    const file = try dir.openFile(io, path, .{ .follow_symlinks = false });
    errdefer file.close(io);
    var info: win.FILE_ATTRIBUTE_TAG_INFO = .{};
    if (win.GetFileInformationByHandleEx(file.handle, win.FileAttributeTagInfo, &info, @sizeOf(win.FILE_ATTRIBUTE_TAG_INFO)) == 0) {
        return error.ConfigAttributesUnavailable;
    }
    if (info.FileAttributes & win.FILE_ATTRIBUTE_REPARSE_POINT != 0) return error.ConfigReparsePoint;
    if (info.FileAttributes & win.FILE_ATTRIBUTE_READONLY != 0) return error.ConfigReadOnly;
    if (info.FileAttributes & win.FILE_ATTRIBUTE_DIRECTORY != 0) return error.IsDir;
    return file;
}

fn putEditableFields(a: std.mem.Allocator, row: *std.json.ObjectMap, profile: Profile) !bool {
    var changed = false;
    const integers = .{
        .{ "port", profile.port },
        .{ "parallel", profile.parallel },
        .{ "context", profile.context },
        .{ "cache_gib", profile.cache_gib },
    };
    inline for (integers) |field| {
        const present = row.get(field[0]) orelse std.json.Value.null;
        const number = if (present == .number_string)
            std.fmt.parseInt(i64, present.number_string, 10) catch null
        else
            null;
        if (number != @as(i64, field[1])) {
            try row.put(a, field[0], .{ .integer = field[1] });
            changed = true;
        }
    }
    const bind = row.get("bind_all");
    if (profile.bind_all or bind != null) {
        if (bind == null or bind.? != .bool or bind.?.bool != profile.bind_all) {
            try row.put(a, "bind_all", .{ .bool = profile.bind_all });
            changed = true;
        }
    }
    return changed;
}

const ConfigJson = struct {
    value: std.json.Value,

    pub fn jsonStringify(self: ConfigJson, json: *std.json.Stringify) std.Io.Writer.Error!void {
        try json.beginObject();
        var fields = self.value.object.iterator();
        while (fields.next()) |field| {
            try json.objectField(field.key_ptr.*);
            if (std.mem.eql(u8, field.key_ptr.*, "models")) {
                try json.beginArray();
                for (field.value_ptr.array.items) |row| {
                    if (row != .object) {
                        try writeConfigField(json, row, false);
                        continue;
                    }
                    try json.beginObject();
                    var row_fields = row.object.iterator();
                    while (row_fields.next()) |entry| {
                        const key = entry.key_ptr.*;
                        try json.objectField(key);
                        const launch_options = std.mem.eql(u8, key, "env") or
                            std.mem.eql(u8, key, "extra_args") or std.mem.eql(u8, key, "argv");
                        try writeConfigField(json, entry.value_ptr.*, launch_options);
                    }
                    try json.endObject();
                }
                try json.endArray();
            } else {
                try writeConfigField(json, field.value_ptr.*, false);
            }
        }
        try json.endObject();
    }
};

fn writeConfigField(json: *std.json.Stringify, value: std.json.Value, launch_options: bool) std.Io.Writer.Error!void {
    if (value == .object or value == .array) {
        // Launch options are conventionally one line even with a few long paths.
        var buf: [512]u8 = undefined;
        var compact: std.Io.Writer = .fixed(buf[0..if (launch_options) buf.len else 120]);
        if (writeInlineJson(&compact, value)) |_| {
            try json.beginWriteRaw();
            try json.writer.writeAll(compact.buffered());
            json.endWriteRaw();
            return;
        } else |_| {}
    }
    try json.write(value);
}

fn writeInlineJson(writer: *std.Io.Writer, value: std.json.Value) std.Io.Writer.Error!void {
    switch (value) {
        .object => |obj| {
            try writer.writeByte('{');
            var it = obj.iterator();
            var first = true;
            while (it.next()) |entry| {
                if (!first) try writer.writeAll(", ");
                first = false;
                try std.json.Stringify.encodeJsonString(entry.key_ptr.*, .{}, writer);
                try writer.writeAll(": ");
                try writeInlineJson(writer, entry.value_ptr.*);
            }
            try writer.writeByte('}');
        },
        .array => |arr| {
            try writer.writeByte('[');
            for (arr.items, 0..) |item, i| {
                if (i != 0) try writer.writeAll(", ");
                try writeInlineJson(writer, item);
            }
            try writer.writeByte(']');
        },
        else => try std.json.Stringify.value(value, .{}, writer),
    }
}

fn jsonStrings(a: std.mem.Allocator, strings: []const []const u8) !std.json.Value {
    var values = try std.json.Array.initCapacity(a, strings.len);
    for (strings) |s| values.appendAssumeCapacity(.{ .string = s });
    return .{ .array = values };
}

fn defaultRows(a: std.mem.Allocator, models: []const Model) !std.json.Value {
    var rows = try std.json.Array.initCapacity(a, models.len);
    for (models) |m| {
        var row: std.json.ObjectMap = .{};
        try row.put(a, "dir", .{ .string = m.dir });
        _ = try putEditableFields(a, &row, m.profile);
        if (m.profile.name.len != 0) try row.put(a, "name", .{ .string = m.profile.name });
        if (m.exe.len != 0) try row.put(a, "exe", .{ .string = m.exe });
        if (m.drafter.len != 0) try row.put(a, "drafter", .{ .string = m.drafter });
        var env: std.json.ObjectMap = .{};
        for (m.profile.env) |e| try env.put(a, e.key, .{ .string = e.value });
        try row.put(a, "env", .{ .object = env });
        try row.put(a, "extra_args", try jsonStrings(a, m.profile.extra_args));
        if (m.profile.argv.len != 0) try row.put(a, "argv", try jsonStrings(a, m.profile.argv));
        rows.appendAssumeCapacity(.{ .object = row });
    }
    return .{ .array = rows };
}

fn writeDefaults(a: std.mem.Allocator, io: std.Io, dir: std.Io.Dir, exe: []const u8, models: []const Model) !void {
    var cfg: std.json.ObjectMap = .{};
    try cfg.put(a, "exe", .{ .string = exe });
    try cfg.put(a, "models", try defaultRows(a, models));
    try writeJsonAtomic(io, dir, config_rel, ConfigJson{ .value = .{ .object = cfg } }, false);
}

pub fn load(io: std.Io, a: std.mem.Allocator, root: []const u8, exe: []const u8, opt_env: ?*const std.process.Environ.Map) Catalog {
    var warnings: std.ArrayList([]const u8) = .empty;
    var models: std.ArrayList(Model) = .empty;
    var drafters: std.ArrayList(struct { name: []const u8, dir: []const u8 }) = .empty;

    var path_buf: [1024]u8 = undefined;
    const models_path = std.fmt.bufPrint(&path_buf, "{s}/models", .{root}) catch "";
    if (std.Io.Dir.openDirAbsolute(io, models_path, .{ .iterate = true })) |dir_const| {
        var dir = dir_const;
        var it = dir.iterate();
        while (it.next(io) catch null) |entry| {
            if (entry.kind != .directory) continue;
            const name = a.dupe(u8, entry.name) catch continue;
            const meta = scanDir(a, io, root, name) orelse {
                warnings.append(a, name) catch {};
                continue;
            };
            var dpath_buf: [1024]u8 = undefined;
            const dpath = std.fmt.bufPrint(&dpath_buf, "{s}/models/{s}", .{ root, name }) catch continue;
            if (meta.is_drafter) {
                drafters.append(a, .{ .name = name, .dir = a.dupe(u8, dpath) catch continue }) catch {};
                continue;
            }
            models.append(a, .{
                .dir = a.dupe(u8, dpath) catch continue,
                .name = prettyName(a, name),
                .family = meta.family,
                .quant = meta.quant,
                .bytes = meta.bytes,
                .shards = meta.shards,
                .drafter = "",
                .profile = .{},
            }) catch {};
        }
        dir.close(io);
    } else |_| {
        warnings.append(a, "models/ folder not found") catch {};
    }

    // pair drafters with the model they extend (longest shared name prefix)
    for (models.items) |*m| {
        var best: ?usize = null;
        var best_len: usize = 0;
        const base = util.basename(m.dir);
        for (drafters.items, 0..) |d, i| {
            const n = commonPrefixLen(base, d.name);
            if (n > best_len and n >= 10) {
                best_len = n;
                best = i;
            }
        }
        if (best) |i| m.drafter = drafters.items[i].dir;
    }

    // defaults before the config overlay: family recipes (ports are assigned AFTER the
    // overlay -- an index-based 8082+i default can land exactly on a configured model's
    // port, and attach matches by port, so a collision binds the wrong model).
    for (models.items, 0..) |*m, i| {
        _ = i;
        m.profile.port = 0;
        if (lowerContains(util.basename(m.dir), "bolt")) {
            m.profile.parallel = 4;
            m.profile.context = 131072;
            m.profile.cache_gib = 4;
            if (a.alloc(EnvVar, 7)) |env| {
                env[0] = .{ .key = "BOLT_KV", .value = "bf16" };
                env[1] = .{ .key = "BOLT_KV_PIN", .value = "0" };
                env[2] = .{ .key = "BOLT_SSM_LAZY", .value = "1" };
                env[3] = .{ .key = "BOLT_DRAFT_Q8", .value = "1" };
                env[4] = .{ .key = "BOLT_NV4_FP4", .value = "1" };
                env[5] = .{ .key = "TENSORFOLD_NO_UPDATE_CHECK", .value = "1" };
                env[6] = .{ .key = "BOLT_DRAFT", .value = m.drafter };
                m.profile.env = env;
            } else |_| {}
        } else if (std.mem.eql(u8, m.family, "qwen4_exp")) {
            // Qwen3.8 Flash Next on one 96 GiB framebuffer: the CUDA family keeps
            // bf16 caches (fp8 is refused), so two full windows fit, not five
            m.profile.parallel = 2;
            m.profile.context = 262144;
            m.profile.cache_gib = 4;
            if (a.alloc(EnvVar, 4)) |env| {
                env[0] = .{ .key = "TF_FLASHNEXT_DRAFTS", .value = "6" };
                env[1] = .{ .key = "TF_FLASHNEXT_GATHER_READ", .value = "pread" };
                env[2] = .{ .key = "TENSORFOLD_MEMORY_RESERVE_GIB", .value = "4" };
                env[3] = .{ .key = "TENSORFOLD_NO_UPDATE_CHECK", .value = "1" };
                m.profile.env = env;
            } else |_| {}
        }
    }

    applyConfig(a, io, root, models.items);

    // Ports for models the config does not cover (still 0): unique among themselves and
    // clear of every configured port, so an unconfigured folder never steals a live port.
    {
        var next: u16 = 8082;
        for (models.items) |*m| {
            if (m.profile.port != 0) continue;
            while (next < 65535) {
                var taken = false;
                for (models.items) |*o| {
                    if (o != m and o.profile.port == next) {
                        taken = true;
                        break;
                    }
                }
                if (!taken) break;
                next += 1;
            }
            m.profile.port = next;
            next += 1;
        }
    }

    if (std.Io.Dir.openDirAbsolute(io, root, .{})) |dir| {
        defer dir.close(io);
        _ = dir.statFile(io, config_rel, .{ .follow_symlinks = false }) catch |err| {
            if (err == error.FileNotFound) writeDefaults(a, io, dir, exe, models.items) catch {};
        };
    } else |_| {}

    const tmpl = loadServeArgv(a, io, root, opt_env);
    if (std.mem.eql(u8, tmpl.src, "(built-in default)")) writeServeDefaults(io, root);

    return .{
        .exe = exe,
        .root = root,
        .models = models.items,
        .warnings = warnings.items,
        .serve_argv = tmpl.argv,
        .serve_src = tmpl.src,
    };
}
