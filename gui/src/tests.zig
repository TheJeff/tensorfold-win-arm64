const std = @import("std");
const models = @import("models.zig");
const serve = @import("serve.zig");
const util = @import("util.zig");

const testing = std.testing;
const io = testing.io;

fn tempRoot(a: std.mem.Allocator, dir: std.Io.Dir) ![]const u8 {
    try dir.createDirPath(io, "gui");
    return dir.realPathFileAlloc(io, ".", a);
}

test "load matches whole model paths and relative basenames" {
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
        .{ .dir = "checkpoints\\oTHER\\", .port = 9012 },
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
        \\ "models":[{"dir":"c:/MY MODELS/bOLT","bind_all":true,"note":{"path":"C:\\my \"engine\"\\tensorfold.exe"}},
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
        models.save(a, io, cat);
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
