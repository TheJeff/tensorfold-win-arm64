const std = @import("std");
const models = @import("models.zig");
const serve = @import("serve.zig");
const util = @import("util.zig");
const win = @import("win32.zig");

const testing = std.testing;
const io = testing.io;

fn tempRoot(a: std.mem.Allocator, dir: std.Io.Dir) ![]const u8 {
    try dir.createDirPath(io, "gui");
    return dir.realPathFileAlloc(io, ".", a);
}

test "load matches whole model paths and relative suffixes" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try tempRoot(a, tmp.dir);

    for ([_][]const u8{ "Bolt", "Foo-Bolt", "Other", "SameName", "Unconfigured" }) |name| {
        const folder = try std.fmt.allocPrint(a, "models/{s}", .{name});
        try tmp.dir.createDirPath(io, folder);
        try tmp.dir.writeFile(io, .{
            .sub_path = try std.fmt.allocPrint(a, "{s}/config.json", .{folder}),
            .data = "{}",
        });
    }

    const full_path = try std.fmt.allocPrint(a, "{s}\\MODELS\\bOLT", .{root});
    for (full_path) |*ch| ch.* = if (ch.* == '\\') '/' else std.ascii.toLower(ch.*);
    const config = try std.json.Stringify.valueAlloc(a, .{ .models = .{
        .{ .dir = full_path, .port = 9011 },
        .{ .dir = "mOdElS\\oTHER\\", .port = 9012 },
        .{ .dir = "checkpoints\\oTHER\\", .port = 9016 },
        .{ .dir = "C:/different/models/SameName", .port = 9013 },
        .{ .dir = "", .port = 9014 },
        .{ .port = 9015 },
        .{ .dir = "bOlT", .parallel = 6 },
    } }, .{});
    try tmp.dir.writeFile(io, .{ .sub_path = models.config_rel, .data = config });

    const root_with_slash = try std.fmt.allocPrint(a, "{s}\\", .{root});
    const cat = models.load(io, a, root_with_slash, "engine.exe", null);
    try testing.expectEqual(5, cat.models.len);
    for (cat.models) |m| {
        const name = util.basename(m.dir);
        if (std.mem.eql(u8, name, "Bolt")) {
            try testing.expectEqual(9011, m.profile.port);
            try testing.expectEqual(6, m.profile.parallel);
        } else if (std.mem.eql(u8, name, "Other")) {
            try testing.expectEqual(9012, m.profile.port);
        } else {
            try testing.expect(m.profile.port >= 8082 and m.profile.port <= 8084);
            try testing.expectEqual(4, m.profile.parallel);
        }
    }
}

fn readConfig(a: std.mem.Allocator, dir: std.Io.Dir) !std.json.Value {
    const bytes = try dir.readFileAlloc(io, models.config_rel, a, .limited(64 * 1024));
    return std.json.parseFromSliceLeaky(std.json.Value, a, bytes, .{ .parse_numbers = false });
}

test "save creates an escaped catalog and preserves unrelated JSON on replacement" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try tempRoot(a, tmp.dir);
    const exe = "C:\\my \"engine\"\\tensorfold.exe";
    var inventory = [_]models.Model{.{
        .dir = "C:\\My Models\\Bolt",
        .name = "Bolt",
        .family = "",
        .quant = "",
        .profile = .{ .extra_args = &.{ "--path", exe } },
    }};
    const cat: models.Catalog = .{ .root = root, .exe = exe, .models = &inventory, .warnings = &.{} };

    models.save(a, io, cat);
    const first = try readConfig(a, tmp.dir);
    try testing.expectEqualStrings(exe, first.object.get("exe").?.string);
    const first_row = first.object.get("models").?.array.items[0].object;
    try testing.expectEqualStrings(inventory[0].dir, first_row.get("dir").?.string);
    try testing.expectEqualStrings(exe, first_row.get("extra_args").?.array.items[1].string);

    try tmp.dir.writeFile(io, .{ .sub_path = models.config_rel, .data =
        \\{"exe":"C:\\my \"engine\"\\tensorfold.exe","other":1.234567890123456789,
        \\ "models":[{"dir":"c:/MY MODELS/bOLT","bind_all":true,"note":{"path":"C:\\my \"engine\"\\tensorfold.exe"},
        \\            "env":{"CUSTOM_PATH":"C:\\my \"engine\"\\tensorfold.exe"},"extra_args":["--path","C:\\my \"engine\"\\tensorfold.exe"],
        \\            "name":"bolt-id","exe":"C:\\my \"engine\"\\tensorfold.exe","drafter":"C:\\Drafters\\Bolt","argv":["serve","{dir}"]},
        \\           {"dir":"Missing","port":7777,"argv":["--vision"]},
        \\           {"dir":"Foo-Bolt","port":8888}]}
    });
    inventory[0].profile = .{ .port = 9444, .parallel = 3, .context = 65536, .cache_gib = 2 };
    models.save(a, io, cat);

    const saved = try readConfig(a, tmp.dir);
    try testing.expectEqualStrings(exe, saved.object.get("exe").?.string);
    try testing.expectEqualStrings("1.234567890123456789", saved.object.get("other").?.number_string);
    const rows = saved.object.get("models").?.array.items;
    try testing.expectEqual(3, rows.len);
    const row = rows[0].object;
    try testing.expectEqualStrings("c:/MY MODELS/bOLT", row.get("dir").?.string);
    try testing.expectEqualStrings("9444", row.get("port").?.number_string);
    try testing.expectEqualStrings("3", row.get("parallel").?.number_string);
    try testing.expectEqualStrings("65536", row.get("context").?.number_string);
    try testing.expectEqualStrings("2", row.get("cache_gib").?.number_string);
    try testing.expectEqual(false, row.get("bind_all").?.bool);
    try testing.expectEqualStrings(exe, row.get("note").?.object.get("path").?.string);
    try testing.expectEqualStrings(exe, row.get("env").?.object.get("CUSTOM_PATH").?.string);
    try testing.expectEqualStrings(exe, row.get("extra_args").?.array.items[1].string);
    try testing.expectEqualStrings("bolt-id", row.get("name").?.string);
    try testing.expectEqualStrings(exe, row.get("exe").?.string);
    try testing.expectEqualStrings("C:\\Drafters\\Bolt", row.get("drafter").?.string);
    try testing.expectEqualStrings("{dir}", row.get("argv").?.array.items[1].string);
    try testing.expectEqualStrings("Missing", rows[1].object.get("dir").?.string);
    try testing.expectEqualStrings("7777", rows[1].object.get("port").?.number_string);
    try testing.expectEqualStrings("--vision", rows[1].object.get("argv").?.array.items[0].string);
    try testing.expectEqualStrings("8888", rows[2].object.get("port").?.number_string);

    const gui = try tmp.dir.openDir(io, "gui", .{ .iterate = true });
    defer gui.close(io);
    var entries = gui.iterate();
    try testing.expectEqualStrings("models.json", (try entries.next(io)).?.name);
    try testing.expectEqual(null, try entries.next(io));
}

test "save leaves malformed or unexpected config untouched" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try tempRoot(a, tmp.dir);
    const cat: models.Catalog = .{ .root = root, .exe = "engine.exe", .models = &.{}, .warnings = &.{} };
    for ([_][]const u8{ "{\"models\":[", "{\"models\":{}}" }) |contents| {
        try tmp.dir.writeFile(io, .{ .sub_path = models.config_rel, .data = contents });
        if (std.mem.eql(u8, contents, "{\"models\":{}}")) {
            try testing.expectError(error.InvalidModelConfig, models.saveChecked(a, io, cat));
        } else {
            try testing.expectError(error.UnexpectedEndOfInput, models.saveChecked(a, io, cat));
        }
        try testing.expectEqualStrings(contents, try tmp.dir.readFileAlloc(io, models.config_rel, a, .limited(1024)));
    }
}

test "buildArgv uses the model executable and expands the serve template" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cat: models.Catalog = .{
        .root = "C:/Tensor Fold",
        .exe = "engine.exe",
        .models = &.{},
        .warnings = &.{},
        .serve_argv = &.{
            "serve",                                   "{dir}",        "--name",    "{name}",       "--host={host}",
            "{port}:{parallel}:{context}:{cache_gib}", "{root}/files", "{unknown}", "{extra_args}",
        },
    };
    var m: models.Model = .{
        .dir = "C:\\Models\\Bolt",
        .name = "Bolt Display",
        .family = "",
        .quant = "",
        .exe = "C:/special engine.exe",
        .profile = .{
            .name = "bolt-id",
            .port = 9090,
            .parallel = 3,
            .context = 65536,
            .cache_gib = 2,
            .bind_all = true,
            .extra_args = &.{ "--vision", "--path", "D:/My Files/vision.bin" },
        },
    };

    const argv = try serve.buildArgv(arena.allocator(), cat, m);
    const expected = [_][]const u8{
        "C:/special engine.exe", "serve",                  "C:\\Models\\Bolt",     "--name",    "bolt-id",
        "--host=0.0.0.0",        "9090:3:65536:2",         "C:/Tensor Fold/files", "{unknown}", "--vision",
        "--path",                "D:/My Files/vision.bin",
    };
    try testing.expectEqual(expected.len, argv.len);
    for (expected, argv) |want, got| try testing.expectEqualStrings(want, got);

    m.exe = "";
    m.profile.argv = &.{ "serve", "--host", "{host}", "{extra_args}" };
    m.profile.extra_args = &.{};
    m.profile.bind_all = false;
    const override = try serve.buildArgv(arena.allocator(), cat, m);
    try testing.expectEqual(4, override.len);
    try testing.expectEqualStrings("engine.exe", override[0]);
    try testing.expectEqualStrings("--host", override[2]);
    try testing.expectEqualStrings("127.0.0.1", override[3]);
}

test "planText quotes spaces and flagsBuf displays only flags and path basenames" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cat: models.Catalog = .{
        .root = "C:/Tensor Fold",
        .exe = "C:/Tensor Fold/engine.exe",
        .models = &.{},
        .warnings = &.{},
        .serve_argv = &.{ "serve", "{dir}", "--name", "{name}", "--port", "{port}", "{extra_args}" },
    };
    const m: models.Model = .{
        .dir = "C:\\My Models\\Bolt",
        .name = "Bolt Display",
        .family = "",
        .quant = "",
        .profile = .{
            .extra_args = &.{ "--drafter", "D:\\Models\\Bolt Draft", "--cache", "C:/Store/cache.bin", "--vision" },
        },
    };
    const plan = try serve.planText(arena.allocator(), cat, m);
    try testing.expectEqualStrings(
        \\"C:/Tensor Fold/engine.exe" serve "C:\My Models\Bolt" --name "Bolt Display" --port 8082 --drafter "D:\Models\Bolt Draft" --cache C:/Store/cache.bin --vision
    , plan);
    var buf: [512]u8 = undefined;
    try testing.expectEqualStrings("--port 8082 --drafter Bolt Draft --cache cache.bin --vision", serve.flagsBuf(&buf, cat, m));
}

fn addCheckpoint(a: std.mem.Allocator, dir: std.Io.Dir, name: []const u8, config: []const u8) !void {
    const folder = try std.fmt.allocPrint(a, "models/{s}", .{name});
    try dir.createDirPath(io, folder);
    try dir.writeFile(io, .{
        .sub_path = try std.fmt.allocPrint(a, "{s}/config.json", .{folder}),
        .data = config,
    });
}

test "save adds an unconfigured model with GUI edits and leaves family defaults inferred" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try tempRoot(a, tmp.dir);
    try addCheckpoint(a, tmp.dir, "NewModel", "{\"model_type\":\"qwen4_exp\"}");
    try tmp.dir.writeFile(io, .{ .sub_path = models.config_rel, .data = "{\"models\":[{\"dir\":\"Missing\",\"port\":8082}]}" });

    const cat = models.load(io, a, root, "engine.exe", null);
    try testing.expectEqual(1, cat.models.len);
    try testing.expectEqual(4, cat.models[0].profile.env.len);
    cat.models[0].profile.port = 9999;
    cat.models[0].profile.bind_all = true;
    try models.saveChecked(a, io, cat);

    const saved = try readConfig(a, tmp.dir);
    const rows = saved.object.get("models").?.array.items;
    try testing.expectEqual(2, rows.len);
    try testing.expectEqualStrings("Missing", rows[0].object.get("dir").?.string);
    const added = rows[1].object;
    try testing.expectEqual(6, added.count());
    for ([_][]const u8{ "dir", "port", "parallel", "context", "cache_gib", "bind_all" }) |key| {
        try testing.expect(added.contains(key));
    }
    const reloaded = models.load(io, a, root, "engine.exe", null);
    try testing.expectEqual(1, reloaded.models.len);
    try testing.expectEqual(9999, reloaded.models[0].profile.port);
    try testing.expect(reloaded.models[0].profile.bind_all);
    try testing.expectEqual(4, reloaded.models[0].profile.env.len);
}

test "save preserves current config layout and omits an unset bind flag" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try tempRoot(a, tmp.dir);
    try addCheckpoint(a, tmp.dir, "Bolt", "{}");

    const before =
        \\{
        \\  "exe": "C:/Engines/tensorfold-native.exe",
        \\  "models": [
        \\    {
        \\      "dir": "models/Bolt",
        \\      "port": 8082,
        \\      "parallel": 4,
        \\      "context": 131072,
        \\      "cache_gib": 4,
        \\      "env": {"BOLT_KV": "bf16", "BOLT_DRAFT_Q8": "1", "BOLT_DRAFT": "C:/Projects/TensorFold/models/Nemotron-3.5-Bolt-LiLiCorr", "TENSORFOLD_NO_UPDATE_CHECK": "1"},
        \\      "extra_args": ["--backend", "cuda"]
        \\    }
        \\  ]
        \\}
        \\
    ;
    try tmp.dir.writeFile(io, .{ .sub_path = models.config_rel, .data = before });
    const cat = models.load(io, a, root, "engine.exe", null);
    try testing.expectEqual(1, cat.models.len);
    try models.saveChecked(a, io, cat);
    try testing.expectEqualStrings(before, try tmp.dir.readFileAlloc(io, models.config_rel, a, .limited(4096)));

    cat.models[0].profile.port = 9999;
    try models.saveChecked(a, io, cat);
    var after: [before.len]u8 = undefined;
    @memcpy(&after, before);
    const offset = std.mem.indexOf(u8, before, "8082").?;
    @memcpy(after[offset..][0..4], "9999");
    try testing.expectEqualStrings(&after, try tmp.dir.readFileAlloc(io, models.config_rel, a, .limited(4096)));
}

test "save refuses read-only model config" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try tempRoot(a, tmp.dir);
    const data = "{\"models\":[]}";
    try tmp.dir.writeFile(io, .{ .sub_path = models.config_rel, .data = data });
    const path = try std.fmt.allocPrint(a, "{s}\\gui\\models.json", .{root});
    const path_w = try std.unicode.wtf8ToWtf16LeAllocZ(a, path);
    const attrs = win.GetFileAttributesW(path_w.ptr);
    try testing.expect(attrs != win.INVALID_FILE_ATTRIBUTES);
    try testing.expect(win.SetFileAttributesW(path_w.ptr, attrs | win.FILE_ATTRIBUTE_READONLY) != 0);
    defer _ = win.SetFileAttributesW(path_w.ptr, attrs);
    var inventory = [_]models.Model{.{ .dir = "NewModel", .name = "NewModel", .family = "", .quant = "", .profile = .{ .port = 9999 } }};
    const cat: models.Catalog = .{ .root = root, .exe = "engine.exe", .models = &inventory, .warnings = &.{} };
    try testing.expectError(error.ConfigReadOnly, models.saveChecked(a, io, cat));
    try testing.expectEqualStrings(data, try tmp.dir.readFileAlloc(io, models.config_rel, a, .limited(1024)));
}

test "save refuses a linked model config with or without a target" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try tempRoot(a, tmp.dir);
    const path = try std.fmt.allocPrint(a, "{s}\\gui\\models.json", .{root});
    const path_w = try std.unicode.wtf8ToWtf16LeAllocZ(a, path);
    const target = std.unicode.utf8ToUtf16LeStringLiteral("target.json");
    if (win.CreateSymbolicLinkW(path_w.ptr, target, win.SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE) == 0) {
        if (win.GetLastError() == win.ERROR_PRIVILEGE_NOT_HELD) return error.SkipZigTest;
        return error.CannotCreateTestSymlink;
    }

    var inventory = [_]models.Model{.{ .dir = "NewModel", .name = "NewModel", .family = "", .quant = "", .profile = .{ .port = 9999 } }};
    const cat: models.Catalog = .{ .root = root, .exe = "engine.exe", .models = &inventory, .warnings = &.{} };
    try testing.expectError(error.ConfigReparsePoint, models.saveChecked(a, io, cat));
    const attrs = win.GetFileAttributesW(path_w.ptr);
    try testing.expect(attrs != win.INVALID_FILE_ATTRIBUTES and attrs & win.FILE_ATTRIBUTE_REPARSE_POINT != 0);
    const target_rel = "gui/target.json";
    try testing.expectError(error.FileNotFound, tmp.dir.statFile(io, target_rel, .{}));
    const original = "{\"models\":[]}";
    try tmp.dir.writeFile(io, .{ .sub_path = target_rel, .data = original });
    try testing.expectError(error.ConfigReparsePoint, models.saveChecked(a, io, cat));
    try testing.expectEqualStrings(original, try tmp.dir.readFileAlloc(io, target_rel, a, .limited(1024)));
    try testing.expect(win.GetFileAttributesW(path_w.ptr) & win.FILE_ATTRIBUTE_REPARSE_POINT != 0);
}

// The lifecycle tests live beside their code; referencing the files here puts them under
// `zig build test` too, so one command covers both the config and the polling state machine.
test {
    _ = @import("app.zig");
    _ = @import("stats.zig");
    _ = @import("tcp.zig");
}
