//! The TensorFold control surface: model rail on the left, live telemetry on the
//! right. Everything is drawn into a DIB back buffer; hit rects are produced by
//! the same layout code that paints.
const std = @import("std");
const w = @import("win32.zig");
const theme = @import("theme.zig");
const gfx = @import("gfx.zig");
const util = @import("util.zig");
const models = @import("models.zig");
const serve = @import("serve.zig");
const stats = @import("stats.zig");
const gpu = @import("gpu.zig");
const hostmem = @import("hostmem.zig");
const tcp = @import("tcp.zig");
const settings = @import("settings.zig");

pub const W: f32 = 1360;
pub const H: f32 = 860;

pub const Action = enum {
    none,
    close,
    minimize,
    load,
    unload,
    select_model,
    model_menu,
    edit_port,
    edit_parallel,
    edit_context,
    edit_cache,
    bind_toggle,
    rescan,
    probe,
    settings,
    theme_pick,
};

pub const Rect = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,

    pub fn has(r: Rect, x: f32, y: f32) bool {
        return x >= r.x and x <= r.x + r.w and y >= r.y and y <= r.y + r.h;
    }
};

pub const Hit = struct { action: Action, index: usize, rect: Rect };

pub const EditField = enum { port, parallel, context, cache };

pub const Sample = struct { t_ms: i64, decode: f64, prefill: f64, mem: u64 };

pub const History = struct {
    items: [600]Sample = undefined,
    len: usize = 0,
    head: usize = 0,

    pub fn push(h: *History, s: Sample) void {
        if (h.len < h.items.len) {
            h.items[(h.head + h.len) % h.items.len] = s;
            h.len += 1;
        } else {
            h.items[h.head] = s;
            h.head = (h.head + 1) % h.items.len;
        }
    }

    pub fn at(h: *const History, i: usize) Sample {
        return h.items[(h.head + i) % h.items.len];
    }

    pub fn clear(h: *History) void {
        h.len = 0;
        h.head = 0;
    }
};

/// A paired checkpoint is only a candidate. Follow the actual command, then
/// the environment that serve.spawn builds (profile overrides inherited).
fn launchDrafter(a: std.mem.Allocator, cat: models.Catalog, m: models.Model, inherited: []const u8) ![]const u8 {
    const argv = try serve.buildArgv(a, cat, m);
    for (argv[1..], 1..) |arg, i| {
        if (std.mem.eql(u8, arg, "--drafter") and i + 1 < argv.len) return argv[i + 1];
    }
    var path = inherited;
    for (m.profile.env) |e| {
        if (std.ascii.eqlIgnoreCase(e.key, "BOLT_DRAFT")) path = e.value;
    }
    return path;
}

test "serve plan follows expanded arguments and environment, ignoring an unused pairing" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cat: models.Catalog = .{ .exe = "engine", .root = "root", .models = &.{}, .warnings = &.{} };
    var m: models.Model = .{ .dir = "dir", .name = "model", .family = "", .quant = "", .drafter = "unused" };
    try std.testing.expectEqualStrings("", try launchDrafter(a, cat, m, ""));
    try std.testing.expectEqualStrings("parent", try launchDrafter(a, cat, m, "parent"));
    m.profile.env = &.{.{ .key = "BOLT_DRAFT", .value = "env" }};
    try std.testing.expectEqualStrings("env", try launchDrafter(a, cat, m, "parent"));
    m.profile.extra_args = &.{ "--drafter", "explicit" };
    try std.testing.expectEqualStrings("explicit", try launchDrafter(a, cat, m, "parent"));
}

pub const App = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    hwnd: w.HWND = null,
    scale: f32 = 1.0,
    width: f32 = W,
    height: f32 = H,

    cat: models.Catalog,
    selected: usize = 0,
    server: ?serve.Server = null,
    attached_port: ?u16 = null,
    attached_since_ms: i64 = 0,
    attach_failures: u32 = 0,
    poller: ?*stats.Poller = null,
    snap_strings: stats.Strings = .{},
    snap: stats.Snapshot = .{},
    snap_ok: bool = false,
    last_result_ms: i64 = 0,
    last_stall_count_ms: ?i64 = null,
    last_sample_ms: i64 = 0,
    parent_env: *const std.process.Environ.Map,
    log_buf: [16 << 10]u8 = undefined,
    log_len: usize = 0,
    log_path: []const u8 = "",
    /// The engine binary's own version, probed once from `<exe> --version` ("1.2.6").
    engine_version: []const u8 = "",
    /// The exe the engine_version badge was probed from (fixed buffers, so no arena
    /// reset can dangle them): re-probed only when the selected model's engine changes.
    ver_exe_buf: [512]u8 = undefined,
    ver_exe_len: usize = 0,
    ver_val_buf: [64]u8 = undefined,
    status_buf: [160]u8 = undefined,
    status_len: usize = 0,
    status_color: theme.Color = theme.ultraviolet.text_mute,

    editing: ?EditField = null,
    edit_buf: [24]u8 = undefined,
    edit_len: usize = 0,

    hover: Action = .none,
    hover_index: usize = 0,
    press: Action = .none,
    press_index: usize = 0,
    mouse_x: f32 = 0,
    mouse_y: f32 = 0,

    history: History = .{},
    nvml: gpu.Nvml = .{},
    gpu_info: gpu.Info = .{},
    host: hostmem.Host = .{},
    proc_rss: u64 = 0,
    last_gpu_ms: i64 = 0,
    anim_decode: f64 = 0,
    anim_prefill: f64 = 0,
    anim_peak: f64 = 0,

    hits: std.ArrayList(Hit) = .empty,
    frame: std.heap.ArenaAllocator,
    cat_arena: *std.heap.ArenaAllocator,
    serve_arena: std.heap.ArenaAllocator,
    demo: bool = false,
    settings_open: bool = false,
    /// The model selector's dropdown list is open (the rail's compact selector).
    menu_open: bool = false,
    quit: bool = false,

    pub fn init(
        gpa: std.mem.Allocator,
        io: std.Io,
        root: []const u8,
        exe: []const u8,
        parent_env: *const std.process.Environ.Map,
    ) !App {
        const arena = try gpa.create(std.heap.ArenaAllocator);
        arena.* = std.heap.ArenaAllocator.init(gpa);
        var app: App = .{
            .gpa = gpa,
            .io = io,
            .cat = undefined,
            .parent_env = parent_env,
            .frame = std.heap.ArenaAllocator.init(gpa),
            .cat_arena = arena,
            .serve_arena = std.heap.ArenaAllocator.init(gpa),
        };
        app.cat = models.load(io, arena.allocator(), root, exe, parent_env);
        settings.load(io, root, arena.allocator());
        app.host = hostmem.sample();
        return app;
    }

    pub fn deinit(app: *App) void {
        if (app.server) |*s| serve.stop(app.io, s);
        app.endPolling();
        app.hits.deinit(app.gpa);
        app.frame.deinit();
        app.nvml.close();
        app.cat_arena.deinit();
        app.gpa.destroy(app.cat_arena);
        app.serve_arena.deinit();
    }

    // ---- state -------------------------------------------------------------

    pub fn currentModel(app: *App) ?*models.Model {
        if (app.selected >= app.cat.models.len) return null;
        return &app.cat.models[app.selected];
    }

    /// Re-probe the engine version badge for the engine the SELECTED model would launch
    /// (its own exe pin, else the catalog's). With per-model engine pinning the badge must
    /// follow the selection, or every pinned model shows the catalog install's version.
    /// Skips the spawn when the engine is the one already probed.
    pub fn refreshEngineVersion(app: *App) void {
        const m = app.currentModel() orelse return;
        const exe = if (m.exe.len > 0) m.exe else app.cat.exe;
        if (exe.len == 0 or exe.len > app.ver_exe_buf.len) return;
        if (app.ver_exe_len == exe.len and std.mem.eql(u8, exe, app.ver_exe_buf[0..app.ver_exe_len])) return;
        var fba_buf: [512]u8 = undefined;
        var fba = std.heap.FixedBufferAllocator.init(&fba_buf);
        const v = serve.engineVersion(app.io, fba.allocator(), exe, app.cat.root, app.parent_env);
        if (v.len == 0 or v.len > app.ver_val_buf.len) return;
        @memcpy(app.ver_exe_buf[0..exe.len], exe);
        app.ver_exe_len = exe.len;
        @memcpy(app.ver_val_buf[0..v.len], v);
        app.engine_version = app.ver_val_buf[0..v.len];
    }

    /// Which catalog entry the endpoint says it is serving. /health, /stats and
    /// /v1/models all report the name the engine was launched with, so the port
    /// stops being the identity key: two entries can claim one port, and the first
    /// match then labels a Qwen4 server as "…-vision".
    pub fn claimedIndex(app: *const App, reported: []const u8) ?usize {
        if (reported.len == 0) return null;
        // A row with its own served id ("name") is matched by that first: it is
        // exactly what the endpoint reports for a server the GUI spawned.
        for (app.cat.models, 0..) |m, i| {
            if (m.profile.name.len > 0 and std.ascii.eqlIgnoreCase(m.profile.name, reported)) return i;
        }
        for (app.cat.models, 0..) |m, i| if (std.ascii.eqlIgnoreCase(m.name, reported)) return i;
        for (app.cat.models, 0..) |m, i| if (std.ascii.eqlIgnoreCase(util.basename(m.dir), reported)) return i;
        for (app.cat.models, 0..) |m, i| if (containsNoCase(m.name, reported)) return i;
        for (app.cat.models, 0..) |m, i| if (containsNoCase(reported, m.name)) return i;
        return null;
    }

    fn containsNoCase(haystack: []const u8, needle: []const u8) bool {
        if (needle.len == 0 or needle.len > haystack.len) return false;
        var i: usize = 0;
        while (i + needle.len <= haystack.len) : (i += 1) {
            if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return true;
        }
        return false;
    }

    pub fn servingIndex(app: *const App) ?usize {
        if (app.server) |s| return s.model_index;
        if (app.attached_port) |port| {
            // Believe the endpoint before believing the port.
            if (app.claimedIndex(app.snap.model)) |i| return i;
            for (app.cat.models, 0..) |m, i| if (m.profile.port == port) return i;
        }
        return null;
    }

    fn endPolling(app: *App) void {
        if (app.poller) |worker| worker.stop();
        app.poller = null;
        app.last_stall_count_ms = null;
        app.snap = .{};
        app.snap_ok = false;
    }

    /// Monitor a server this app did not start (serve-bolt.bat, another port).
    pub fn attach(app: *App, port: u16) bool {
        if (app.server != null) app.stopServer();
        app.endPolling();
        return app.tryAttach(port, false);
    }

    fn tryAttach(app: *App, port: u16, automatic: bool) bool {
        const worker = stats.Poller.start(port) catch {
            app.setStatus("could not start server monitor", theme.pal.red);
            return false;
        };
        const first = worker.take(&app.snap_strings, 600);
        // A pending poll may already have passed /health and be waiting for
        // counters. Keep that worker when the listener is a known engine.
        if (automatic and !(if (first) |reply| reply.ok else tcp.isTensorfoldServer(port))) {
            worker.stop();
            return false;
        }
        app.poller = worker;
        app.attached_port = port;
        app.attach_failures = 0;
        app.attached_since_ms = util.nowMs(app.io);
        app.last_result_ms = app.attached_since_ms;
        for (app.cat.models, 0..) |m, i| if (m.profile.port == port) {
            app.selected = i;
        };
        app.refreshEngineVersion();
        app.history.clear();
        app.snap = first orelse .{};
        app.snap_ok = app.snap.ok;
        if (first == null) {
            app.setStatus("attached · waiting for first reply", theme.pal.amber);
            return true;
        }
        if (app.snap_ok) {
            // Ask the endpoint what it is serving and bind the selection to that,
            // instead of to whichever entry happens to declare the port first.
            if (app.claimedIndex(app.snap.model)) |i| {
                app.selected = i;
                app.refreshEngineVersion();
                var msg: [96]u8 = undefined;
                const line = std.fmt.bufPrint(&msg, "attached · {s}", .{app.snap.model}) catch "attached to external server";
                app.setStatus(line, theme.pal.cyan);
            } else {
                app.setStatus("attached · endpoint did not name a known model", theme.pal.amber);
            }
            return true;
        }
        app.setStatus("nothing answering on that port", theme.pal.amber);
        return false;
    }

    /// Attach to whichever configured port already answers /health.
    pub fn autoAttach(app: *App) void {
        ports: for (app.cat.models, 0..) |m, i| {
            for (app.cat.models[0..i]) |prev| {
                if (prev.profile.port == m.profile.port) continue :ports;
            }
            if (app.tryAttach(m.profile.port, true)) return;
        }
    }

    pub fn setStatus(app: *App, msg: []const u8, c: theme.Color) void {
        const n = @min(msg.len, app.status_buf.len);
        @memcpy(app.status_buf[0..n], msg[0..n]);
        app.status_len = n;
        app.status_color = c;
    }

    pub fn loadSelected(app: *App) void {
        app.refreshEngineVersion();
        const m = app.currentModel() orelse return;
        if (app.server != null) {
            app.stopServer();
        }
        app.attached_port = null;
        app.endPolling();
        // a server already listening on this port would load the model and then
        // die on bind; catch that before spending 30 s on the load
        const worker = stats.Poller.start(m.profile.port) catch {
            app.setStatus("could not start server monitor", theme.pal.red);
            return;
        };
        const probe = worker.take(&app.snap_strings, 600) orelse stats.Snapshot{};
        // A slow listener is still occupying the port. A refused loopback
        // connection on Windows can also take longer than our UI budget.
        if (probe.ok or tcp.pidOnPort(m.profile.port) != null) {
            worker.stop();
            // Two entries may legitimately share a port (they are mutually exclusive
            // loads), so say which model already owns it instead of just "busy".
            var buf: [160]u8 = undefined;
            const msg = if (probe.model.len > 0)
                std.fmt.bufPrint(&buf, ":{d} is already serving {s}", .{ m.profile.port, probe.model }) catch "port in use"
            else
                std.fmt.bufPrint(&buf, ":{d} is already in use", .{m.profile.port}) catch "port in use";
            app.setStatus(msg, theme.pal.amber);
            return;
        }
        _ = app.serve_arena.reset(.retain_capacity);
        const server = serve.spawn(app.io, app.serve_arena.allocator(), app.cat, app.selected, app.parent_env) catch |err| {
            worker.stop();
            var buf: [96]u8 = undefined;
            const msg = std.fmt.bufPrint(&buf, "spawn failed: {s}", .{@errorName(err)}) catch "spawn failed";
            app.setStatus(msg, theme.pal.red);
            return;
        };
        app.poller = worker;
        app.server = server;
        app.last_result_ms = server.started_ms;
        app.log_path = server.log_path;
        app.history.clear();
        app.setStatus("loading checkpoint — watch the log below", theme.pal.amber);
    }

    pub fn stopServer(app: *App) void {
        app.endPolling();
        if (app.attached_port) |port| {
            app.attached_port = null;
            // the server was not our child, so find it by the port it listens on
            // and only terminate it when the image really is tensorfold-native
            if (tcp.stopTensorfoldServer(port)) {
                app.setStatus("stopped the external server", theme.pal.text_mute);
                return;
            }
            app.setStatus("detached — that server keeps running", theme.pal.amber);
            return;
        }
        if (app.server) |*s| {
            serve.stop(app.io, s);
            app.setStatus("unloaded", theme.pal.text_mute);
        }
        app.server = null;
    }

    /// Fires one short completion so the counters and chart show activity.
    pub fn sendProbe(app: *App) void {
        const port: u16 = if (app.server) |s| s.port else if (app.attached_port) |p| p else {
            app.setStatus("no server to probe", theme.pal.amber);
            return;
        };
        const model_name: []const u8 = if (app.snap.model.len > 0) app.snap.model else if (app.servingIndex()) |i| app.cat.models[i].name else "";
        stats.startWarmup(port, model_name, 96) catch {
            app.setStatus("could not start test prompt", theme.pal.amber);
            return;
        };
        app.setStatus("test prompt sent — watch the counters", theme.pal.violet);
    }

    pub fn rescan(app: *App) void {
        const root = app.cat.root;
        const exe = app.cat.exe;
        _ = app.cat_arena.reset(.retain_capacity);
        app.cat = models.load(app.io, app.cat_arena.allocator(), root, exe, app.parent_env);
        if (app.selected >= app.cat.models.len) app.selected = 0;
        app.ver_exe_len = 0; // the catalog was reloaded; force a re-probe
        app.refreshEngineVersion();
        app.setStatus("model folder rescanned", theme.pal.text_mute);
    }

    fn missedAttachment(app: *App) void {
        app.attach_failures += 1;
        if (app.attach_failures > 5) {
            app.attached_port = null;
            app.endPolling();
            app.history.clear();
            app.setStatus("external server went away — detached", theme.pal.text_mute);
        }
    }

    /// A blocked fetch never publishes a failed result. Keep the child alive
    /// for recovery, but give a stalled attachment the usual detach policy.
    fn checkStall(app: *App, now: i64) void {
        const silence = now - app.last_result_ms;
        if (silence <= 5000) return;
        app.snap_ok = false;
        var buf: [64]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "no reply for {d} s", .{@divTrunc(silence, 1000)}) catch "no reply";
        app.setStatus(msg, theme.pal.amber);
        if (app.attached_port != null) {
            // --shot ticks four times a second. Charge at most one missed
            // poll per second, independent of how often the UI drains it.
            if (app.last_stall_count_ms) |last| {
                if (now - last < 1000) return;
            }
            app.last_stall_count_ms = now;
            app.missedAttachment();
        }
    }

    /// One-second housekeeping: process liveness, completed polls, log tail.
    pub fn tick(app: *App) void {
        _ = app.frame.reset(.retain_capacity);
        const now = util.nowMs(app.io);
        const result = if (app.poller) |worker| worker.take(&app.snap_strings, 0) else null;
        if (result) |snap| {
            app.snap = snap;
            app.last_result_ms = now;
            app.last_stall_count_ms = null;
        } else if (app.attached_port != null or (app.server != null and app.server.?.state == .serving)) {
            app.checkStall(now);
        }
        if (app.server) |*s| {
            if (serve.exited(s)) {
                if (s.state == .loading) {
                    app.setStatus("process exited while loading — see log", theme.pal.red);
                    s.state = .failed;
                } else {
                    app.setStatus("server exited", theme.pal.text_mute);
                    s.state = .stopped;
                }
                if (s.child.id != null) _ = s.child.wait(app.io) catch {};
                app.server = null;
                app.endPolling();
            } else {
                const elapsed: i64 = @divTrunc(now - s.started_ms, 1000);
                if (s.state == .loading) {
                    if (result != null and app.snap.healthy) {
                        s.state = .serving;
                        app.history.clear();
                    }
                    // Large checkpoints can take longer than five minutes. Only
                    // process exit ends a load before /health says it is ready.
                    if (s.state == .loading and elapsed >= 300) {
                        var buf: [96]u8 = undefined;
                        const msg = std.fmt.bufPrint(&buf, "still loading ({d} s) — see log", .{elapsed}) catch "still loading — see log";
                        app.setStatus(msg, theme.pal.amber);
                    }
                }
                if (s.state == .serving and result != null) {
                    if (app.snap.ok) {
                        app.snap_ok = true;
                        app.setStatus("serving", theme.pal.green);
                    } else {
                        app.snap_ok = false;
                        app.setStatus("server not answering — retrying", theme.pal.amber);
                    }
                }
                const tail = serve.logTail(app.io, app.frame.allocator(), s.log_path, app.log_buf.len);
                @memcpy(app.log_buf[0..tail.len], tail);
                app.log_len = tail.len;
            }
        } else if (app.attached_port != null and result != null) {
            if (app.snap.ok) {
                app.attach_failures = 0;
                app.snap_ok = true;
                // Name what the endpoint says it is serving: "monitoring external
                // server" ran every tick and overwrote the attach message, so the
                // header never said which model was actually answering.
                var st_buf: [96]u8 = undefined;
                const st: []const u8 = if (app.snap.model.len > 0)
                    std.fmt.bufPrint(&st_buf, "attached · {s}", .{app.snap.model}) catch "attached"
                else
                    "attached";
                app.setStatus(st, theme.pal.cyan);
            } else {
                app.snap_ok = false;
                app.setStatus("external server not answering", theme.pal.amber);
                app.missedAttachment();
            }
            app.log_len = 0;
        }
        if (result != null and app.snap_ok and now - app.last_sample_ms >= 900) {
            app.history.push(.{
                .t_ms = now,
                .decode = app.snap.decode_tps,
                .prefill = app.snap.prefill_tps,
                .mem = app.snap.mem_active,
            });
            app.last_sample_ms = now;
        }
        if (now - app.last_gpu_ms >= 2000) {
            app.gpu_info = app.nvml.sample();
            app.host = hostmem.sample();
            app.proc_rss = if (app.server) |s| hostmem.processRss(s.child.id) else 0;
            app.last_gpu_ms = now;
        }

        // ease the drawn values toward the sampled ones
        app.anim_decode += (app.snap.decode_tps - app.anim_decode) * 0.35;
        app.anim_prefill += (app.snap.prefill_tps - app.anim_prefill) * 0.35;
        app.anim_peak = @max(app.anim_peak * 0.995, app.anim_decode);
    }

    /// True while the drawn values are still easing toward the sampled ones.
    pub fn animating(app: *const App) bool {
        if (!app.snap_ok and !app.demo) return false;
        if (@abs(app.anim_decode - app.snap.decode_tps) > 0.3) return true;
        if (@abs(app.anim_prefill - app.snap.prefill_tps) > 1.0) return true;
        if (app.snap.fill_prompt != null) return true;
        return false;
    }

    // ---- layout ------------------------------------------------------------

    pub const RailGeom = struct {
        card_h: f32,
        gap: f32,
        cards_y: f32,
        plan_y: f32,
        plan_h: f32,
    };

    /// The rail shows a compact model selector (dropdown) plus ONE card -- the selected
    /// model's -- so the checkpoint count no longer squeezes the serve plan: every added
    /// model is one more row in the popup, not one more card in the rail. The open list's
    /// geometry is menuRowRect's, shared by paint and hit-test.
    pub fn railGeom(app: *const App) RailGeom {
        _ = app;
        return .{
            .card_h = 112,
            .gap = 8,
            .cards_y = 146,
            .plan_y = 262,
            .plan_h = 362,
        };
    }

    /// The selected model's card rect -- the only card in the rail now.
    pub fn cardRect(app: *const App, i: usize) Rect {
        _ = i;
        const g = railGeom(app);
        return .{ .x = 24, .y = g.cards_y, .w = 308, .h = g.card_h };
    }

    /// The selector bar that opens and closes the model list.
    fn menuBarRect() Rect {
        return .{ .x = 24, .y = 104, .w = 308, .h = 34 };
    }

    /// Row i of the open model list (only meaningful while menu_open): a popup over the
    /// card and plan area below the bar, so it never needs rail space of its own.
    /// 38px carries the name line plus the family line; 32 overlapped them by 4px.
    fn menuRowRect(i: usize) Rect {
        return .{ .x = 24, .y = 140 + @as(f32, @floatFromInt(i)) * 40, .w = 308, .h = 38 };
    }

    fn loadRect(app: *const App, i: usize) Rect {
        const c = app.cardRect(i);
        const h: f32 = 26;
        // LOAD is the app's primary action, so it is the card's full width instead of
        // a 100px chip in the corner with dead space to its right.
        return .{ .x = c.x + 12, .y = c.y + c.h - h - 10, .w = c.w - 24, .h = h };
    }

    fn fieldRect(i: usize) Rect {
        // Two 150px columns with an 8px gutter: 24..174 and 182..332. At 146/154 the
        // block stopped at 324 while the rail content ends at 332, so the BIND row
        // below it overhung the grid by 8px on the right.
        const x = 24 + @as(f32, @floatFromInt(i % 2)) * 158;
        const y = 632 + @as(f32, @floatFromInt(i / 2)) * 64;
        return .{ .x = x, .y = y, .w = 150, .h = 56 };
    }

    /// The bind-address row under the launch fields: checked launches with
    /// --host 0.0.0.0 instead of 127.0.0.1 (the {host} placeholder's source).
    fn bindRect() Rect {
        // 8px below the last field row (752), 28 tall: at y=754/h=22 it was glued to
        // the fields and half their height, reading as a stray strip rather than a row.
        return .{ .x = 24, .y = 760, .w = 308, .h = 28 };
    }

    /// Rescan sits in the MODELS header: same function paints it and hit-tests it.
    fn rescanRect() Rect {
        return .{ .x = 268, .y = 71, .w = 62, .h = 18 };
    }

    fn settingsBtn() Rect {
        return .{ .x = W - 164, .y = 12, .w = 36, .h = 28 };
    }

    fn settingsRow(i: usize) Rect {
        const px = (W - 560) / 2;
        const py = (H - 430) / 2;
        return .{ .x = px + 28, .y = py + 96 + @as(f32, @floatFromInt(i)) * 74, .w = 504, .h = 66 };
    }

    pub fn hitTest(app: *App, x: f32, y: f32) ?Hit {
        if (app.settings_open) {
            const min_r = Rect{ .x = W - 96, .y = 8, .w = 40, .h = 30 };
            if (min_r.has(x, y)) return .{ .action = .minimize, .index = 0, .rect = min_r };
            const close_r = Rect{ .x = W - 52, .y = 8, .w = 40, .h = 30 };
            if (close_r.has(x, y)) return .{ .action = .close, .index = 0, .rect = close_r };
            const sb = settingsBtn();
            if (sb.has(x, y)) return .{ .action = .settings, .index = 0, .rect = sb };
            for (theme.themes, 0..) |_, i| {
                const r = settingsRow(i);
                if (r.has(x, y)) return .{ .action = .theme_pick, .index = i, .rect = r };
            }
            return null; // click outside closes the overlay
        }
        // window chrome
        const min_r = Rect{ .x = W - 96, .y = 8, .w = 40, .h = 30 };
        if (min_r.has(x, y)) return .{ .action = .minimize, .index = 0, .rect = min_r };
        const close_r = Rect{ .x = W - 52, .y = 8, .w = 40, .h = 30 };
        if (close_r.has(x, y)) return .{ .action = .close, .index = 0, .rect = close_r };

        // Model selector. While the list is open it swallows rail clicks -- a miss
        // returns null and click()'s orelse closes it, the same dismiss pattern the
        // settings overlay uses -- and hover on a row highlights it.
        const bar_r = menuBarRect();
        if (app.menu_open) {
            for (app.cat.models, 0..) |_, i| {
                const r = menuRowRect(i);
                if (r.has(x, y)) return .{ .action = .select_model, .index = i, .rect = r };
            }
            if (bar_r.has(x, y)) return .{ .action = .model_menu, .index = 0, .rect = bar_r };
            return null;
        }
        if (bar_r.has(x, y)) return .{ .action = .model_menu, .index = 0, .rect = bar_r };

        // the selected model's card -- the only card in the rail now
        {
            const i = app.selected;
            if (app.loadRect(i).has(x, y)) {
                const serving = if (app.servingIndex()) |si| si == i else false;
                return .{ .action = if (serving) .unload else .load, .index = i, .rect = app.loadRect(i) };
            }
            const c = app.cardRect(i);
            if (c.has(x, y)) return .{ .action = .select_model, .index = i, .rect = c };
        }
        const fields = [_]Action{ .edit_port, .edit_parallel, .edit_context, .edit_cache };
        for (fields, 0..) |action, i| {
            if (fieldRect(i).has(x, y)) return .{ .action = action, .index = i, .rect = fieldRect(i) };
        }
        const sb = settingsBtn();
        if (sb.has(x, y)) return .{ .action = .settings, .index = 0, .rect = sb };
        const bind_r = bindRect();
        if (bind_r.has(x, y)) return .{ .action = .bind_toggle, .index = 0, .rect = bind_r };
        const rescan_r = rescanRect();
        if (rescan_r.has(x, y)) return .{ .action = .rescan, .index = 0, .rect = rescan_r };
        const probe_r = Rect{ .x = 1236, .y = 424, .w = 96, .h = 20 };
        // same condition the paint uses: an undrawn control must not be clickable
        if ((app.demo or app.attached_port != null or app.server != null) and probe_r.has(x, y))
            return .{ .action = .probe, .index = 0, .rect = probe_r };
        return null;
    }

    pub fn click(app: *App, x: f32, y: f32) void {
        if (app.settings_open) {
            if (app.hitTest(x, y)) |h| switch (h.action) {
                .theme_pick => {
                    app.setTheme(h.index);
                    return;
                },
                .settings => app.settings_open = false,
                .close => app.quit = true,
                .minimize => _ = w.ShowWindow(app.hwnd, w.SW_MINIMIZE),
                else => {},
            } else {
                app.settings_open = false;
            }
            return;
        }

        const hit = app.hitTest(x, y) orelse {
            app.editing = null;
            app.menu_open = false; // a click outside the open list dismisses it
            return;
        };
        switch (hit.action) {
            .close => app.quit = true,
            .minimize => _ = w.ShowWindow(app.hwnd, w.SW_MINIMIZE),
            .load => {
                app.selected = hit.index;
                app.refreshEngineVersion();
                app.loadSelected();
            },
            .unload => app.stopServer(),
            .settings => app.settings_open = !app.settings_open,
            .theme_pick => app.setTheme(hit.index),
            .select_model => {
                app.selected = hit.index;
                app.editing = null;
                app.menu_open = false; // a row pick selects and closes the list
                app.refreshEngineVersion();
            },
            .model_menu => app.menu_open = !app.menu_open,
            .edit_port, .edit_parallel, .edit_context, .edit_cache => {
                app.editing = switch (hit.action) {
                    .edit_port => .port,
                    .edit_parallel => .parallel,
                    .edit_context => .context,
                    else => .cache,
                };
                const m = app.currentModel() orelse return;
                const value: u32 = switch (app.editing.?) {
                    .port => m.profile.port,
                    .parallel => m.profile.parallel,
                    .context => m.profile.context,
                    .cache => m.profile.cache_gib,
                };
                const s2 = std.fmt.bufPrint(&app.edit_buf, "{d}", .{value}) catch app.edit_buf[0..0];
                app.edit_len = s2.len;
            },
            .bind_toggle => {
                const m = app.currentModel() orelse return;
                m.profile.bind_all = !m.profile.bind_all;
                var b: [96]u8 = undefined;
                const msg = std.fmt.bufPrint(&b, "bind {s} saved", .{if (m.profile.bind_all) "0.0.0.0" else "127.0.0.1"}) catch "bind saved";
                app.persist(msg, theme.pal.violet);
            },
            .rescan => app.rescan(),
            .probe => app.sendProbe(),
            .none => {},
        }
    }

    pub fn char(app: *App, cp: u21) void {
        const field = app.editing orelse return;
        _ = field;
        if (cp >= '0' and cp <= '9') {
            if (app.edit_len < app.edit_buf.len - 1) {
                app.edit_buf[app.edit_len] = @intCast(cp);
                app.edit_len += 1;
            }
        }
    }

    pub fn backspace(app: *App) void {
        if (app.editing == null or app.edit_len == 0) return;
        app.edit_len -= 1;
    }

    pub fn commit(app: *App) void {
        const field = app.editing orelse return;
        const value = std.fmt.parseInt(u32, app.edit_buf[0..app.edit_len], 10) catch 0;
        const m = app.currentModel() orelse {
            app.editing = null;
            return;
        };
        switch (field) {
            .port => if (value >= 1 and value <= 65535) {
                m.profile.port = @intCast(value);
            },
            .parallel => if (value >= 1 and value <= 512) {
                m.profile.parallel = value;
            },
            .context => if (value >= 512) {
                m.profile.context = value;
            },
            .cache => m.profile.cache_gib = @min(value, 256),
        }
        app.editing = null;
        app.persist("launch settings saved", theme.pal.text_mute);
    }

    /// Writes models.json and says so only when it really landed. save() swallowed every
    /// failure, so a sharing violation (an editor or AV scan holding the file) or a
    /// read-only models.json reported "saved" while the edit lived only in memory.
    fn persist(app: *App, ok_msg: []const u8, ok_color: theme.Color) void {
        models.saveChecked(app.cat_arena.allocator(), app.io, app.cat) catch |err| {
            var b: [96]u8 = undefined;
            const msg = std.fmt.bufPrint(&b, "models.json not saved: {s} (applies until restart)", .{@errorName(err)}) catch "models.json not saved";
            app.setStatus(msg, theme.pal.red);
            return;
        };
        app.setStatus(ok_msg, ok_color);
    }

    pub fn setTheme(app: *App, i: usize) void {
        theme.apply(i);
        settings.save(app.io, app.cat.root, i);
        var buf: [64]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "skin: {s}", .{theme.themes[theme.current].name}) catch "skin changed";
        app.setStatus(msg, theme.pal.violet);
    }

    // ---- painting ----------------------------------------------------------

    fn label(app: *App, p: *gfx.Paint, s: []const u8, x: f32, y: f32) void {
        _ = app;
        // Panel titles are a distinct step from the .ui_label field labels inside
        // them: at 10px muted both read as the same rank, so nothing tells you
        // where a section starts.
        p.textTracking(s, .section, theme.pal.text_dim, x, y, 1);
    }

    fn chip(p: *gfx.Paint, x: f32, y: f32, text: []const u8, c: theme.Color) void {
        const tw = p.textWidth(text, .ui_small, 0) + 18;
        p.panel(x, y, tw, 20, 10, theme.over(c, theme.pal.panel, 22), theme.over(c, theme.pal.panel, 12), theme.alpha(c, 90), null);
        p.text(text, .ui_small, c, x + 9, y + 4);
    }

    fn bar(p: *gfx.Paint, r: Rect, frac: f32, c: theme.Color) void {
        const f = std.math.clamp(frac, 0.0, 1.0);
        p.panel(r.x, r.y, r.w, r.h, r.h / 2, theme.pal.panel_sunk, theme.pal.panel_sunk, theme.pal.line, null);
        if (f > 0.001) {
            p.panel(r.x, r.y, @max(r.h, r.w * f), r.h, r.h / 2, theme.alpha(c, 210), theme.alpha(c, 150), theme.alpha(c, 0), null);
        }
    }

    /// One live counter. No tile box: eight bordered cells read as eight equally
    /// important things, and the border is what the eye sorts by instead of the
    /// numbers. Label above value, hairline under the row instead.
    fn tile(app: *App, p: *gfx.Paint, r: Rect, name: []const u8, value: []const u8, c: theme.Color) void {
        _ = app;
        p.textTracking(name, .ui_label, theme.pal.text_mute, r.x, r.y + 4, 1);
        p.text(value, .mono_bold, c, r.x, r.y + 24);
    }

    pub fn paint(app: *App, p: *gfx.Paint) void {
        _ = app.frame.reset(.retain_capacity);
        app.hits.clearRetainingCapacity();
        p.beginFrame();

        // backdrop
        p.vgrad(0, 0, W, H, theme.pal.bg_top, theme.pal.bg_bot);
        p.glow(240, 120, 520, 320, theme.pal.violet, 16);
        p.glow(1180, 780, 420, 300, theme.pal.magenta, 12);

        switch (theme.pal.texture) {
            .grid => {
                var gx: f32 = 0;
                while (gx <= W) : (gx += 28) p.line(gx, 54, gx, H, theme.alpha(theme.pal.line, 46), 1);
                var gy: f32 = 54;
                while (gy <= H) : (gy += 28) p.line(0, gy, W, gy, theme.alpha(theme.pal.line, 34), 1);
            },
            .scanlines => {
                var sy: f32 = 0;
                while (sy <= H) : (sy += 3) p.line(0, sy, W, sy, theme.alpha(theme.pal.line, 30), 1);
            },
            .none => {},
        }

        // header
        p.rect(0, 0, W, 54, theme.alpha(theme.pal.header_bar, 200));
        p.line(0, 54, W, 54, theme.pal.line, 1);
        // logo diamond
        p.glow(30, 27, 20, 20, theme.pal.violet, 60);
        p.fillCircle(30, 27, 6, theme.pal.violet);
        p.fillCircle(30, 27, 2.5, theme.pal.mark_core);
        p.text("TENSORFOLD", .display, theme.pal.text, 46, 12);
        const wordmark_w = p.textWidth("TENSORFOLD", .display, 0);
        p.textTracking("CONTROL · N1X", .ui_label, theme.pal.violet, 46 + wordmark_w + 18, 22, 2);

        // window buttons
        for ([_]struct { x: f32, label: []const u8, act: Action }{
            .{ .x = W - 96, .label = "—", .act = .minimize },
            .{ .x = W - 52, .label = "✕", .act = .close },
        }) |btn| {
            const hovered = app.hover == btn.act;
            p.panel(btn.x, 8, 40, 30, 8, if (hovered) theme.pal.panel_hi else theme.pal.panel, theme.pal.panel_sunk, if (hovered) theme.pal.line_hi else theme.pal.line, null);
            p.textIn(btn.label, .ui_small, if (hovered) theme.pal.text else theme.pal.text_dim, btn.x, 8, 40, 30);
        }

        // skin button (settings overlay)
        {
            const sb = settingsBtn();
            const hovered = app.hover == .settings or app.settings_open;
            p.panel(sb.x, sb.y, sb.w, sb.h, 8, if (hovered) theme.pal.panel_hi else theme.pal.panel, theme.pal.panel_sunk, if (hovered) theme.pal.line_hi else theme.pal.line, null);
            // three sliders as a settings glyph
            var gy: f32 = sb.y + 8;
            var k: usize = 0;
            while (k < 3) : (k += 1) {
                p.line(sb.x + 9, gy, sb.x + sb.w - 9, gy, theme.pal.text_dim, 1);
                const knob_x = sb.x + 12 + @as(f32, @floatFromInt((k * 7) % 14));
                p.fillCircle(knob_x, gy, 2.5, theme.pal.violet);
                gy += 6;
            }
        }

        // connection chip: a badge for a state worth reporting. Idle is the default
        // state, so it draws nothing -- a permanent "IDLE" pill is furniture. The
        // demo frame says it is a demo instead of presenting invented numbers as a
        // live server.
        const state_text = if (app.attached_port != null) "ATTACHED" else if (app.server) |s| switch (s.state) {
            .loading => "LOADING",
            .serving => if (app.snap_ok) "SERVING" else "NO REPLY",
            .failed => "FAILED",
            else => "IDLE",
        } else "IDLE";
        const state_color = if (app.attached_port != null) (if (app.snap_ok) theme.pal.cyan else theme.pal.amber) else if (app.server) |s| switch (s.state) {
            .loading => theme.pal.amber,
            .serving => if (app.snap_ok) theme.pal.green else theme.pal.amber,
            .failed => theme.pal.red,
            else => theme.pal.text_mute,
        } else theme.pal.text_mute;
        var chip_left: f32 = W - 176;
        if (app.demo) {
            const sample = "SAMPLE DATA";
            const sw = p.textWidth(sample, .ui_small, 1) + 26;
            chip_left = W - 176 - sw;
            p.panel(chip_left, 12, sw, 28, 14, theme.pal.panel, theme.pal.panel_sunk, theme.pal.line, null);
            p.textTracking(sample, .ui_small, theme.pal.text_mute, chip_left + 13, p.textCapTopIn(.ui_small, 12, 28), 1);
        } else if (app.attached_port != null or app.server != null) {
            var chip_buf: [96]u8 = undefined;
            const endpoint = if (app.attached_port) |aport| std.fmt.bufPrint(&chip_buf, "{s} · 127.0.0.1:{d}", .{ state_text, aport }) catch state_text else if (app.server) |s| std.fmt.bufPrint(&chip_buf, "{s} · 127.0.0.1:{d}", .{ state_text, s.port }) catch state_text else state_text;
            const chip_track: i32 = 1;
            const cw = p.textWidth(endpoint, .ui_small, chip_track) + 46;
            chip_left = W - 176 - cw;
            p.panel(chip_left, 12, cw, 28, 14, theme.pal.panel_hi, theme.pal.panel_sunk, theme.alpha(state_color, 120), null);
            p.fillCircle(chip_left + 16, 26, 4, state_color);
            p.textTracking(endpoint, .ui_small, state_color, chip_left + 28, p.textCapTopIn(.ui_small, 12, 28), chip_track);
        }

        // engine version: what the binary on disk is (probed once) and what the server reports.
        // A mismatch is the case worth seeing, so it is the one that turns amber.
        var left_x: f32 = 46 + wordmark_w + 18 + p.textWidth("CONTROL · N1X", .ui_label, 2) + 18;
        {
            const built = app.engine_version;
            const running = if ((app.demo or app.snap_ok) and app.snap.healthy and app.snap.version.len > 0) app.snap.version else "";
            const mismatch = running.len > 0 and built.len > 0 and !std.mem.eql(u8, running, built);
            var vbuf: [96]u8 = undefined;
            const vtext: []const u8 = if (mismatch)
                std.fmt.bufPrint(&vbuf, "TF {s}  ·  built {s}", .{ running, built }) catch ""
            else if (running.len > 0)
                std.fmt.bufPrint(&vbuf, "TF {s}", .{running}) catch ""
            else if (built.len > 0)
                std.fmt.bufPrint(&vbuf, "TF {s}", .{built}) catch ""
            else "";
            if (vtext.len > 0) {
                const vc = if (mismatch) theme.pal.amber else if (running.len > 0) theme.pal.green else theme.pal.text_mute;
                const vw = p.textWidth(vtext, .mono, 0) + 18;
                p.panel(left_x, 13, vw, 26, 13, theme.pal.panel_sunk, theme.pal.panel_sunk, theme.alpha(vc, 130), null);
                p.text(vtext, .mono, vc, left_x + 9, p.textCapTopIn(.mono, 13, 26));
                left_x += vw + 16;
            }
        }

        if (app.server != null or app.attached_port != null) {
            const si = app.servingIndex();
            const m = app.cat.models[si orelse 0];
            // When the endpoint names a model the catalog does not hold, print that
            // name rather than borrowing the port owner's identity.
            const nm: []const u8 = if (si == null and app.snap.model.len > 0) app.snap.model else m.name;
            const lanes: u64 = if (si == null and app.snap.lanes > 0) app.snap.lanes else m.profile.parallel;
            const ctx: u64 = if (si == null and app.snap.ctx_window > 0) app.snap.ctx_window else m.profile.context;
            var up_buf: [64]u8 = undefined;
            const started: i64 = if (app.server) |s| s.started_ms else app.attached_since_ms;
            const up_s: u64 = @intCast(@max(0, @divTrunc(util.nowMs(app.io) - started, 1000)));
            const up = util.fmtDuration(&up_buf, up_s);
            var head2: [192]u8 = undefined;
            const htxt = std.fmt.bufPrint(&head2, "{s}  ·  {s}  ·  {d} lanes  ·  ctx {d}  ·  up {s}", .{
                nm,
                if (app.snap.backend.len > 0) app.snap.backend else "cuda",
                lanes,
                ctx,
                up,
            }) catch "";
            const room = chip_left - 16 - left_x;
            if (room > 120) p.textFit(htxt, .ui_small, theme.pal.text_dim, left_x, 20, room);
        }

        // ---- left rail -----------------------------------------------------
        p.panel(12, 62, 332, 786, 14, theme.pal.panel_hi, theme.pal.panel_sunk, theme.pal.line, null);
        app.label(p, "MODELS", 26, 76);
        // The rescan action belongs to the model list, so it lives in that list's
        // header. It used to be a 308px full-width bar between the plan and the
        // launch fields, where it read as part of neither.
        {
            const rr = rescanRect();
            const rescan_hot = app.hover == .rescan;
            var count_buf: [32]u8 = undefined;
            const count_text = std.fmt.bufPrint(&count_buf, "{d} FOUND", .{app.cat.models.len}) catch "";
            p.textRight(count_text, .ui_label, theme.pal.text_mute, rr.x - 12, 77);
            p.panel(rr.x, rr.y, rr.w, rr.h, 5, if (rescan_hot) theme.pal.panel else theme.pal.panel_sunk, theme.pal.panel_sunk, if (rescan_hot) theme.alpha(theme.pal.violet, 150) else theme.pal.line, null);
            p.textIn("RESCAN", .ui_label, if (rescan_hot) theme.pal.violet else theme.pal.text_mute, rr.x, rr.y, rr.w, rr.h);
        }

        const rg = railGeom(app);
        if (app.cat.models.len == 0) {
            p.text("No checkpoints found.", .ui, theme.pal.text_dim, 26, 108);
            p.text("Put a model folder under models/.", .ui_small, theme.pal.text_mute, 26, 130);
        } else {
            app.paintSelectorBar(p);
            app.paintModelCard(p);
        }

        // rescan now lives in the MODELS header; this space belongs to the plan

        // serve plan: fills exactly the space the cards leave
        if (rg.plan_h >= 76) {
            // A section inside the rail, not a panel inside a panel. The rail is the
            // container; the second border only gave the eye another box to sort and
            // made three nested surfaces in 332px.
            p.line(24, rg.plan_y, 332, rg.plan_y, theme.pal.line, 1);
            app.label(p, "SERVE PLAN", 26, rg.plan_y + 12);
            if (app.currentModel()) |m| {
                var y = rg.plan_y + 25;
                const row_h: f32 = 30;
                const show_engine = rg.plan_h >= 150;
                // FLAGS outranks DRAFTER on purpose. The launch command is data now
                // (gui/serve.json), and this row is the only place the GUI says which
                // file is in force -- hiding it while showing a decorative drafter line
                // would spend the scarce height on the least actionable of the two.
                const show_drafter = rg.plan_h >= 235;
                const show_flags = rg.plan_h >= 190;
                const show_env = rg.plan_h >= 170;

                var ep_buf: [96]u8 = undefined;
                const ep = std.fmt.bufPrint(&ep_buf, "http://127.0.0.1:{d}/v1", .{m.profile.port}) catch "";
                p.textTracking("ENDPOINT", .ui_label, theme.pal.text_mute, 38, y, 1);
                p.textFit(ep, .mono, theme.pal.cyan, 38, y + 12, 280);
                y += row_h;

                if (show_engine) {
                    p.textTracking("ENGINE", .ui_label, theme.pal.text_mute, 38, y, 1);
                    p.textFit(util.basename(if (m.exe.len > 0) m.exe else app.cat.exe), .mono, theme.pal.text_dim, 38, y + 12, 280);
                    y += row_h;
                }
                if (show_drafter) {
                    p.textTracking("DRAFTER", .ui_label, theme.pal.text_mute, 38, y, 1);
                    const dr = launchDrafter(app.frame.allocator(), app.cat, m.*, app.parent_env.get("BOLT_DRAFT") orelse "") catch "—";
                    const label_text = if (dr.len > 0) std.fs.path.basename(dr) else "MTP head / none";
                    p.textFit(label_text, .mono, if (dr.len > 0) theme.pal.text_dim else theme.pal.text_mute, 38, y + 12, 280);
                    y += row_h;
                }
                if (show_flags) {
                    // Name the file the template came from, so it is obvious what to edit.
                    var src_buf: [80]u8 = undefined;
                    const lbl = std.fmt.bufPrint(&src_buf, "FLAGS · {s}", .{std.fs.path.basename(app.cat.serve_src)}) catch "FLAGS";
                    p.textTracking(lbl, .ui_label, theme.pal.text_mute, 38, y, 1);
                    // Derived from the argv that will actually be spawned. The launch
                    // line runs ~110 characters, and one textFit cut it at "--par…",
                    // so it wraps into the space above ENVIRONMENT instead.
                    var fl_buf: [1024]u8 = undefined;
                    const flags = serve.flagsBuf(&fl_buf, app.cat, m.*);
                    var line: [160]u8 = undefined;
                    var llen: usize = 0;
                    var fy = y + 12;
                    var rows: usize = 0;
                    var truncated = false;
                    var it = std.mem.tokenizeScalar(u8, flags, ' ');
                    while (it.next()) |word| {
                        const sep: usize = if (llen > 0) 1 else 0;
                        if (llen + sep + word.len > line.len) {
                            truncated = true;
                            break;
                        }
                        if (sep == 1) line[llen] = ' ';
                        @memcpy(line[llen + sep ..][0..word.len], word);
                        const cand = line[0 .. llen + sep + word.len];
                        const cand_w = p.textWidth(cand, .mono_small, 0);
                        if (llen > 0 and cand_w > 292) {
                            p.textFit(line[0..llen], .mono_small, theme.pal.text_dim, 38, fy, 292);
                            fy += 13;
                            rows += 1;
                            @memcpy(line[0..word.len], word);
                            llen = word.len;
                            if (rows == 5) {
                                truncated = true;
                                llen = 0;
                                break;
                            }
                        } else if (llen == 0 and cand_w > 292) {
                            // A single value wider than the column still gets drawn cut,
                            // never at full width: an unbounded p.text here ran across
                            // the rail border into the MEMORY panel.
                            p.textFit(cand, .mono_small, theme.pal.text_dim, 38, fy, 292);
                            fy += 13;
                            rows += 1;
                            llen = 0;
                            if (rows == 5) {
                                truncated = true;
                                break;
                            }
                        } else {
                            llen = cand.len;
                        }
                    }
                    // Five rows fit above ENVIRONMENT's rule (y 389..454, rule at 470);
                    // a sixth plus the ellipsis would draw through it.
                    if (llen > 0 and rows < 5) {
                        p.textFit(line[0..llen], .mono_small, theme.pal.text_dim, 38, fy, 292);
                        fy += 13;
                    }
                    if (truncated) p.text("…", .mono_small, theme.pal.text_mute, 38, fy);
                    y = @max(y + row_h, fy);
                }
                // ENVIRONMENT is its own section, not the tail of the plan's row flow.
                // Anchoring it here closes the 150px hole the old rail left between the
                // plan and the launch fields, and gives the overrides a heading of their
                // own instead of hanging off FLAGS.
                if (show_env) {
                    const env_top = rg.plan_y + 220;
                    p.line(24, env_top - 12, 332, env_top - 12, theme.pal.line, 1);
                    var lbl_buf: [40]u8 = undefined;
                    const env_lbl = if (m.profile.env.len == 0)
                        "ENVIRONMENT"
                    else
                        std.fmt.bufPrint(&lbl_buf, "ENVIRONMENT · {d}", .{m.profile.env.len}) catch "ENVIRONMENT";
                    p.textTracking(env_lbl, .ui_label, theme.pal.text_mute, 26, env_top, 1);
                    var ey = env_top + 14;
                    if (m.profile.env.len == 0) {
                        p.text("none", .mono_small, theme.pal.text_mute, 38, ey);
                    } else {
                        const max_rows: usize = 7;
                        const keep = if (m.profile.env.len > max_rows and max_rows > 1) max_rows - 1 else @min(m.profile.env.len, max_rows);
                        for (m.profile.env[0..keep]) |e| {
                            var env_buf: [160]u8 = undefined;
                            const etxt = std.fmt.bufPrint(&env_buf, "{s}={s}", .{ e.key, if (e.value.len > 40) util.basename(e.value) else e.value }) catch "";
                            p.textFit(etxt, .mono_small, theme.pal.text_mute, 38, ey, 292);
                            ey += 13;
                        }
                        if (keep < m.profile.env.len) {
                            var more_buf: [32]u8 = undefined;
                            const more = std.fmt.bufPrint(&more_buf, "+{d} more", .{m.profile.env.len - keep}) catch "";
                            p.text(more, .mono_small, theme.pal.text_dim, 38, ey);
                        }
                    }
                }
            } else {
                p.text("Select a checkpoint on the left.", .ui_small, theme.pal.text_mute, 38, rg.plan_y + 30);
            }
        }

        // launch settings: the last section of the rail, split by a rule
        p.line(24, 600, 332, 600, theme.pal.line, 1);
        app.label(p, "LAUNCH SETTINGS", 26, 612);
        // While a server is up the caveat outranks the folder name, which the card and
        // the plan already carry. Both in one row would overdraw.
        if (app.server != null or app.attached_port != null) {
            p.textRight("unload before editing ports", .ui_small, theme.pal.amber, 330, 612);
        } else if (app.currentModel()) |m| {
            // sit the folder name after the section label, using the rest of the
            // header row instead of right-aligning it into the label
            const label_w = p.textWidth("LAUNCH SETTINGS", .section, 1);
            const name_x = 26 + label_w + 16;
            p.textFit(util.basename(m.dir), .ui_small, theme.pal.text_mute, name_x, 612, 330 - name_x);
        }

        const field_names = [_][]const u8{ "PORT", "LANES", "CONTEXT", "CACHE GiB" };
        const edit_actions = [_]Action{ .edit_port, .edit_parallel, .edit_context, .edit_cache };
        const edit_fields = [_]EditField{ .port, .parallel, .context, .cache };
        for (0..4) |i| {
            const fr = fieldRect(i);
            const field = edit_fields[i];
            const active = app.editing != null and app.editing.? == field;
            const hot = app.hover == edit_actions[i];
            p.panel(fr.x, fr.y, fr.w, fr.h, 10, if (active) theme.pal.panel_hi else theme.pal.panel, theme.pal.panel_sunk, if (active) theme.alpha(theme.pal.violet, 230) else if (hot) theme.alpha(theme.pal.violet, 120) else theme.pal.line, null);
            // label inside the field, top-left, with room under it for the value
            p.textTracking(field_names[i], .ui_label, theme.pal.text_mute, fr.x + 12, fr.y + 9, 1);

            if (active) {
                p.text(app.edit_buf[0..app.edit_len], .mono_bold, theme.pal.text, fr.x + 12, fr.y + 27);
                const caret_x = fr.x + 12 + p.textWidth(app.edit_buf[0..app.edit_len], .mono_bold, 0) + 2;
                p.line(caret_x, fr.y + 24, caret_x, fr.y + 44, theme.pal.violet, 2);
            } else if (app.currentModel()) |m| {
                var vb: [24]u8 = undefined;
                const v: u32 = switch (i) {
                    0 => m.profile.port,
                    1 => m.profile.parallel,
                    2 => m.profile.context,
                    else => m.profile.cache_gib,
                };
                const txt = std.fmt.bufPrint(&vb, "{d}", .{v}) catch "";
                p.text(txt, .mono_bold, theme.pal.text, fr.x + 12, fr.y + 27);
            }
        }

        // bind-address checkbox: launch on 0.0.0.0 instead of loopback-only
        if (app.currentModel()) |m| {
            const bd = bindRect();
            const on = m.profile.bind_all;
            const hot = app.hover == .bind_toggle;
            p.panel(bd.x, bd.y, bd.w, bd.h, 6, if (hot or on) theme.pal.panel_hi else theme.pal.panel, theme.pal.panel_sunk, if (on) theme.alpha(theme.pal.violet, 180) else if (hot) theme.pal.line_hi else theme.pal.line, null);
            // Checkbox sits on the same 12px inset as a field's label, so the row's first
            // mark lines up with PORT, LANES, CONTEXT and CACHE above it.
            const box_y = bd.y + (bd.h - 14) / 2;
            p.panel(bd.x + 12, box_y, 14, 14, 3, if (on) theme.alpha(theme.pal.violet, 230) else theme.pal.panel_sunk, theme.pal.panel_sunk, theme.pal.line, null);
            if (on) {
                p.line(bd.x + 15, box_y + 7, bd.x + 18, box_y + 10, theme.pal.on_accent, 2);
                p.line(bd.x + 18, box_y + 10, bd.x + 24, box_y + 2, theme.pal.on_accent, 2);
            }
            // The label names the toggle, the right-hand value names the resulting
            // address: "BIND 0.0.0.0 … 0.0.0.0" said the same thing twice.
            p.text("BIND ALL INTERFACES", .ui_label, if (on) theme.pal.violet else theme.pal.text_mute, bd.x + 36, p.textCapTopIn(.ui_label, bd.y, bd.h));
            var host_buf: [16]u8 = undefined;
            const host = std.fmt.bufPrint(&host_buf, "{s}", .{if (on) "0.0.0.0" else "127.0.0.1"}) catch "";
            p.textRight(host, .mono, if (on) theme.pal.violet else theme.pal.text_dim, bd.x + bd.w - 12, p.textCapTopIn(.mono, bd.y, bd.h));
        }

        // Footer: only the case no other element covers. An attached server is
        // already named by the ATTACHED chip, the header line, the log's status and
        // its empty-state sentence; a fifth "monitoring external server" here was the
        // duplicate this pass is meant to remove.
        if (app.attached_port == null and app.server != null) {
            p.text("server started by this GUI", .ui_small, theme.pal.text_mute, 26, 800);
        }
        // idle draws nothing: the state already appears once, in the log's empty state

        // ---- telemetry -----------------------------------------------------
        const live = app.demo or (app.snap_ok and (app.server != null or app.attached_port != null));
        const snap = if (live) app.snap else stats.Snapshot{};

        // gauge
        p.panel(356, 62, 430, 332, 14, theme.pal.panel_hi, theme.pal.panel_sunk, theme.pal.line, if (live) theme.pal.violet else null);
        app.label(p, "DECODE", 374, 78);
        const mode_text = if (snap.fill_prompt != null) "PREFILL" else if (live and snap.running > 0) "DECODING" else if (live) "READY" else "IDLE";
        p.textRight(mode_text, .ui_label, if (snap.fill_prompt != null) theme.pal.cyan else if (live) theme.pal.violet else theme.pal.text_mute, 768, 78);

        const gx = 356 + 215;
        const gy = 62 + 178;
        const gr: f32 = 108;
        const max_rate: f64 = 300;
        p.glow(gx, gy, 130, 130, if (live) theme.pal.violet else theme.pal.line_hi, if (live) 26 else 12);
        p.arc(gx, gy, gr, 16, 135, 270, theme.alpha(theme.pal.mark_core, 14));
        const frac: f32 = @floatCast(std.math.clamp(app.anim_decode / max_rate, 0.0, 1.0));
        if (live and frac > 0.002) {
            p.arcGradient(gx, gy, gr, 16, 135, 270 * frac, theme.pal.violet, theme.accentFor(app.anim_decode));
            // tip
            const tip_a = (135.0 + 270.0 * frac) * std.math.pi / 180.0;
            const tx = gx + gr * @cos(tip_a);
            const ty = gy + gr * @sin(tip_a);
            p.glow(tx, ty, 22, 22, theme.accentFor(app.anim_decode), 110);
            p.fillCircle(tx, ty, 4, theme.pal.mark_core);
        }
        // ticks
        var t: usize = 0;
        while (t <= 4) : (t += 1) {
            const a_t = (135.0 + 270.0 * (@as(f32, @floatFromInt(t)) / 4.0)) * std.math.pi / 180.0;
            const x1 = gx + (gr - 13) * @cos(a_t);
            const y1 = gy + (gr - 13) * @sin(a_t);
            const x2 = gx + (gr - 5) * @cos(a_t);
            const y2 = gy + (gr - 5) * @sin(a_t);
            p.line(x1, y1, x2, y2, theme.alpha(theme.pal.text_dim, 90), 1);
            var tick_buf: [16]u8 = undefined;
            const lbl = std.fmt.bufPrint(&tick_buf, "{d}", .{@as(u32, @intFromFloat(max_rate * (@as(f64, @floatFromInt(t)) / 4.0)))}) catch "";
            p.textCentered(lbl, .ui_label, theme.pal.text_mute, gx + (gr + 16) * @cos(a_t), gy + (gr + 16) * @sin(a_t) - 5);
        }

        var big_buf: [24]u8 = undefined;
        const big = if (live) util.fmtF(&big_buf, app.anim_decode, 1) else "—";
        p.textCentered(big, .display, if (live) theme.pal.text else theme.pal.text_dim, gx, gy - 22);
        p.textCentered("tok/s decode", .ui_small, theme.pal.text_mute, gx, gy + 14);

        var pre_num: [24]u8 = undefined;
        var pre_line: [64]u8 = undefined;
        const pl = std.fmt.bufPrint(&pre_line, "{s} tok/s prefill", .{util.fmtInt(&pre_num, @intFromFloat(app.anim_prefill))}) catch "";
        // Same rule as the gauge: no server, no number. "0 tok/s prefill" reads as a
        // measurement, and there is nothing being measured.
        p.textCentered(if (live) pl else "— tok/s prefill", .ui_small, if (live and snap.prefill_tps > 0) theme.pal.cyan else theme.pal.text_mute, gx, gy + 34);

        // acceptance + in-flight strip
        var acc_buf: [48]u8 = undefined;
        const acc_pct: f64 = if (snap.drafted > 0) @as(f64, @floatFromInt(snap.accepted)) / @as(f64, @floatFromInt(snap.drafted)) * 100 else 0;
        const acc = std.fmt.bufPrint(&acc_buf, "MTP {d:.0}% accepted", .{acc_pct}) catch "";
        p.textCentered(if (live) acc else "MTP — accepted", .ui_small, if (live and acc_pct > 0) theme.pal.magenta else theme.pal.text_mute, gx, gy + 52);

        // idle: name the last measured rate instead of leaving the gauge blank
        if (!live or snap.running == 0) {
            const now_ms = util.nowMs(app.io);
            var i: usize = app.history.len;
            var last_rate: f64 = 0;
            var last_age: i64 = 0;
            while (i > 0) {
                i -= 1;
                const smp = app.history.at(i);
                if (smp.decode > 0.5) {
                    last_rate = smp.decode;
                    last_age = @divTrunc(now_ms - smp.t_ms, 1000);
                    break;
                }
            }
            if (last_rate > 0) {
                var last_buf: [64]u8 = undefined;
                var dur_buf: [32]u8 = undefined;
                const last = std.fmt.bufPrint(&last_buf, "last {d:.1} tok/s · {s} ago", .{ last_rate, util.fmtDuration(&dur_buf, @intCast(@max(0, last_age))) }) catch "";
                p.textCentered(last, .ui_small, theme.pal.text_mute, gx, gy + 70);
            }
        }

        // fill progress while prefilling
        if (snap.fill_prompt) |total| {
            const left = snap.fill_left orelse 0;
            const done: f64 = if (total > 0) 1.0 - @as(f64, @floatFromInt(left)) / @as(f64, @floatFromInt(total)) else 0;
            bar(p, .{ .x = 380, .y = 350, .w = 382, .h = 6 }, @floatCast(done), theme.pal.cyan);
        }

        // throughput chart
        p.panel(802, 62, 546, 332, 14, theme.pal.panel_hi, theme.pal.panel_sunk, theme.pal.line, null);
        app.label(p, "THROUGHPUT · 5 MIN", 820, 78);
        // No legend: the chart plots decode only, so a "prefill" key is a key for a
        // line that is not there. NOW / PEAK / AVG name the numbers at the right.

        // Labels sit in a 40px gutter inside the panel. At x=820 they were right-aligned
        // 6px left of the plot, which put "153" and "115" across the panel border.
        const plot = Rect{ .x = 860, .y = 104, .w = 432, .h = 240 };
        var peak_raw: f64 = 0;
        for (0..app.history.len) |i| peak_raw = @max(peak_raw, app.history.at(i).decode);
        const peak: f64 = @max(100, peak_raw * 1.2);
        // grid
        var g: usize = 0;
        while (g <= 4) : (g += 1) {
            const y = plot.y + plot.h * (@as(f32, @floatFromInt(g)) / 4.0);
            p.dashedLine(plot.x, y, plot.x + plot.w, y, theme.alpha(theme.pal.line_hi, 120), 1);
            var lbl_buf: [16]u8 = undefined;
            const lbl = std.fmt.bufPrint(&lbl_buf, "{d:.0}", .{peak * (1.0 - @as(f64, @floatFromInt(g)) / 4.0)}) catch "";
            p.textRight(lbl, .ui_label, theme.pal.text_mute, plot.x - 12, y - 6);
        }
        if (app.history.len >= 2) {
            const now = util.nowMs(app.io);
            var pts: std.ArrayList(w.GpPointF) = .empty;
            const arena = app.frame.allocator();
            for (0..app.history.len) |i| {
                const s = app.history.at(i);
                const age: f64 = @floatFromInt(now - s.t_ms);
                if (age > 300_000) continue;
                const x = plot.x + plot.w * (1.0 - @as(f32, @floatCast(age / 300_000.0)));
                const y = plot.y + plot.h * (1.0 - @as(f32, @floatCast(std.math.clamp(s.decode / peak, 0.0, 1.0))));
                pts.append(arena, .{ .X = x, .Y = y }) catch {};
            }
            p.clip(plot.x, plot.y, plot.w, plot.h);
            p.area(pts.items, plot.y + plot.h, theme.alpha(theme.pal.violet, 120), theme.alpha(theme.pal.violet, 0), theme.pal.violet, true);
            p.resetClip();
        } else {
            p.textCentered("no decode samples yet", .ui_small, theme.pal.text_mute, plot.x + plot.w / 2, plot.y + plot.h / 2);
        }
        p.text("5 min", .ui_label, theme.pal.text_mute, plot.x, plot.y + plot.h + 8);
        p.textRight("now", .ui_label, theme.pal.text_mute, plot.x + plot.w, plot.y + plot.h + 8);

        // chart side stats
        var now_buf: [16]u8 = undefined;
        var pk_buf: [16]u8 = undefined;
        var avg_buf: [16]u8 = undefined;
        var avg_sum: f64 = 0;
        for (0..app.history.len) |i| avg_sum += app.history.at(i).decode;
        const avg = if (app.history.len > 0) avg_sum / @as(f64, @floatFromInt(app.history.len)) else 0;
        p.text("NOW", .ui_label, theme.pal.text_mute, 1308, 112);
        p.textRight(util.fmtF(&now_buf, app.anim_decode, 1), .mono_bold, theme.pal.violet, 1332, 126);
        // No samples, no statistics: "PEAK 0.0" invites the reading that the model
        // measured zero rather than that nothing has run.
        const has_hist = app.history.len > 0;
        p.text("PEAK", .ui_label, theme.pal.text_mute, 1308, 158);
        if (has_hist) p.textRight(util.fmtF(&pk_buf, peak_raw, 1), .mono_bold, theme.pal.text_dim, 1332, 172) else p.textRight("—", .mono_bold, theme.pal.text_mute, 1332, 172);
        p.text("AVG", .ui_label, theme.pal.text_mute, 1308, 204);
        if (has_hist) p.textRight(util.fmtF(&avg_buf, avg, 1), .mono_bold, theme.pal.text_dim, 1332, 218) else p.textRight("—", .mono_bold, theme.pal.text_mute, 1332, 218);

        // memory: device (NVML) and host (Win32) side by side
        p.panel(356, 410, 430, 206, 14, theme.pal.panel_hi, theme.pal.panel_sunk, theme.pal.line, null);
        app.label(p, "MEMORY", 374, 426);
        p.textRight("DEVICE · HOST", .ui_label, theme.pal.text_mute, 768, 426);
        const gi = app.gpu_info;
        const host = app.host;

        p.textTracking("VRAM", .ui_label, theme.pal.text_mute, 374, 442, 1);
        if (gi.ok) {
            var tot_buf: [24]u8 = undefined;
            var used_buf: [24]u8 = undefined;
            var vbuf: [64]u8 = undefined;
            const vtxt = std.fmt.bufPrint(&vbuf, "{s} / {s}", .{ util.fmtGiB(&used_buf, gi.used), util.fmtGiB(&tot_buf, gi.total) }) catch "";
            p.text(vtxt, .display_small, theme.pal.text, 374, 456);
            var pct_buf: [16]u8 = undefined;
            const pct = @as(f64, @floatFromInt(gi.used)) / @as(f64, @floatFromInt(gi.total)) * 100.0;
            p.textRight(std.fmt.bufPrint(&pct_buf, "{d:.0}%", .{pct}) catch "", .mono_bold, theme.pal.violet, 556, 460);
            bar(p, .{ .x = 374, .y = 490, .w = 182, .h = 8 }, @floatCast(pct / 100.0), theme.pal.violet);
            var tel_buf: [96]u8 = undefined;
            const tel = std.fmt.bufPrint(&tel_buf, "{d}% · {d} °C · {d:.1} W", .{ gi.util_gpu, gi.temp_c, @as(f64, @floatFromInt(gi.power_mw)) / 1000.0 }) catch "";
            p.text(tel, .ui_small, theme.pal.text_dim, 374, 504);
        } else {
            p.text("—", .display_small, theme.pal.text_dim, 374, 456);
            p.text("nvml.dll did not answer", .ui_small, theme.pal.text_mute, 374, 504);
        }

        p.textTracking("SYSTEM RAM", .ui_label, theme.pal.text_mute, 596, 442, 1);
        if (host.ok) {
            var hbuf: [64]u8 = undefined;
            var ubuf: [24]u8 = undefined;
            var tbuf: [24]u8 = undefined;
            var hnum: [24]u8 = undefined;
            const used = host.total - host.avail;
            const htxt = std.fmt.bufPrint(&hbuf, "{s} / {s}", .{ util.fmtGiB(&ubuf, used), util.fmtGiB(&tbuf, host.total) }) catch "";
            p.text(htxt, .display_small, theme.pal.text, 596, 456);
            var hpct: [16]u8 = undefined;
            const host_frac = @as(f64, @floatFromInt(used)) / @as(f64, @floatFromInt(@max(1, host.total)));
            p.textRight(std.fmt.bufPrint(&hpct, "{d:.0}%", .{host_frac * 100.0}) catch "", .mono_bold, theme.pal.cyan, 768, 460);
            bar(p, .{ .x = 596, .y = 490, .w = 172, .h = 8 }, @floatCast(host_frac), theme.pal.cyan);
            var cap_buf: [64]u8 = undefined;
            const cap = std.fmt.bufPrint(&cap_buf, "free {s} GiB", .{util.fmtGiB(&hnum, host.avail)}) catch "";
            p.text(cap, .ui_small, theme.pal.text_dim, 596, 504);
        } else {
            p.text("—", .display_small, theme.pal.text_dim, 596, 456);
            p.text("GlobalMemoryStatusEx failed", .ui_small, theme.pal.text_mute, 596, 504);
        }

        p.line(374, 524, 768, 524, theme.pal.line, 1);
        // left column: what the engine claims about device memory. One colour for
        // three numbers of the same kind, and the unit on every one of them: the
        // bare "cache 4.0" said nothing about what 4.0 was.
        if (snap.mem_active > 0 or snap.mem_limit > 0) {
            var abuf: [32]u8 = undefined;
            var cbuf: [32]u8 = undefined;
            var pbuf: [32]u8 = undefined;
            var gbuf: [16]u8 = undefined;
            p.text(std.fmt.bufPrint(&abuf, "engine active {s} GiB", .{util.fmtGiB(&gbuf, snap.mem_active)}) catch "", .mono, theme.pal.text_dim, 374, 532);
            p.text(std.fmt.bufPrint(&cbuf, "cache {s} GiB", .{util.fmtGiB(&gbuf, snap.mem_cache)}) catch "", .mono, theme.pal.text_dim, 374, 548);
            p.text(std.fmt.bufPrint(&pbuf, "peak {s} GiB", .{util.fmtGiB(&gbuf, snap.mem_peak)}) catch "", .mono, theme.pal.text_dim, 374, 564);
        } else {
            p.text("engine reports no device memory on this backend;", .ui_small, theme.pal.text_mute, 374, 548);
            p.text("the NVML figures above are the real framebuffer.", .ui_small, theme.pal.text_mute, 374, 562);
        }

        // right column: what the serve process itself holds in host RAM
        var rss_num: [24]u8 = undefined;
        var proc_buf: [64]u8 = undefined;
        const proc = std.fmt.bufPrint(&proc_buf, "serve RSS {s}", .{util.fmtBytes(&rss_num, app.proc_rss)}) catch "";
        if (app.proc_rss > 0) {
            p.text(proc, .mono, theme.pal.magenta, 596, 532);
            var share_buf: [48]u8 = undefined;
            const share = std.fmt.bufPrint(&share_buf, "{d:.1}% of host", .{@as(f64, @floatFromInt(app.proc_rss)) / @as(f64, @floatFromInt(@max(1, host.total))) * 100.0}) catch "";
            p.text(share, .ui_small, theme.pal.text_mute, 596, 548);
        } else if (app.attached_port != null) {
            p.text("attached — RSS unknown", .ui_small, theme.pal.text_mute, 596, 532);
            p.text("(server started outside the GUI)", .ui_small, theme.pal.text_mute, 596, 548);
        }
        if (gi.ok) {
            // The driver's full marketing string ("… (6144-core Blackwell RTX GPU)")
            // is a spec sheet in a status row; the card name is the part you read.
            const cut = std.mem.indexOf(u8, gi.name, " (") orelse gi.name.len;
            p.textRight(gi.name[0..cut], .ui_small, theme.pal.text_mute, 768, 584);
        }

        // counters
        p.panel(802, 410, 546, 206, 14, theme.pal.panel_hi, theme.pal.panel_sunk, theme.pal.line, null);
        app.label(p, "LIVE COUNTERS", 820, 426);
        const probe_hot = app.hover == .probe;
        const probe_live = live or app.attached_port != null;
        // An action that cannot run is not drawn. A dimmed dead control is worse than
        // an absent one: it promises a request line that will never appear.
        if (probe_live) {
            p.panel(1236, 424, 96, 20, 10, if (probe_hot) theme.alpha(theme.pal.violet, 90) else theme.pal.panel_sunk, theme.pal.panel_sunk, theme.alpha(theme.pal.violet, 150), null);
            p.textIn("TEST PROMPT", .ui_label, if (probe_hot) theme.pal.text else theme.pal.violet, 1236, 424, 96, 20);
        }
        var tvals: [8][24]u8 = undefined;
        var tnums: [8][24]u8 = undefined;
        var ttexts: [8][]const u8 = undefined;
        ttexts[0] = std.fmt.bufPrint(&tvals[0], "{d}", .{snap.running}) catch "—";
        ttexts[1] = std.fmt.bufPrint(&tvals[1], "{d}", .{snap.waiting}) catch "—";
        ttexts[2] = std.fmt.bufPrint(&tvals[2], "{s}", .{util.fmtInt(&tnums[2], snap.prompt_total)}) catch "—";
        ttexts[3] = std.fmt.bufPrint(&tvals[3], "{s}", .{util.fmtInt(&tnums[3], snap.gen_total)}) catch "—";
        ttexts[4] = std.fmt.bufPrint(&tvals[4], "{d:.0}%", .{acc_pct}) catch "—";
        ttexts[5] = std.fmt.bufPrint(&tvals[5], "{s}", .{util.fmtInt(&tnums[5], snap.rounds)}) catch "—";
        ttexts[6] = std.fmt.bufPrint(&tvals[6], "{d}%", .{gi.util_gpu}) catch "—";
        ttexts[7] = std.fmt.bufPrint(&tvals[7], "{d} °C", .{gi.temp_c}) catch "—";
        const names = [_][]const u8{ "RUNNING", "WAITING", "PROMPT TOK", "GEN TOK", "MTP ACC", "ROUNDS", "GPU UTIL", "GPU TEMP" };
        // One accent for the number that means "work in flight", neutral for the rest,
        // and colour only where a threshold is actually crossed. Eight different hues
        // on eight numbers encodes nothing you can read back.
        const colors = [_]theme.Color{
            theme.pal.violet, theme.pal.text, theme.pal.text,         theme.pal.text,
            theme.pal.text,   theme.pal.text, theme.utilColor(gi.util_gpu), theme.utilColor(gi.temp_c),
        };
        for (0..8) |i| {
            const r = Rect{
                .x = 820 + @as(f32, @floatFromInt(i % 4)) * 130,
                .y = 444 + @as(f32, @floatFromInt(i / 4)) * 76,
                .w = 120,
                .h = 62,
            };
            if (i == 4) p.line(820, 518, 1332, 518, theme.pal.line, 1);
            const show = if (i >= 6) gi.ok else live;
            app.tile(p, r, names[i], if (show) ttexts[i] else "—", if (show) colors[i] else theme.pal.text_mute);
        }

        // log
        p.panel(356, 632, 992, 216, 14, theme.pal.panel_hi, theme.pal.panel_sunk, theme.pal.line, null);
        app.label(p, "SERVER LOG", 374, 648);
        // Right side of the log header: the action status when there is one ("load
        // failed: …", "skin: PHOSPHOR", rescan counts), otherwise the log file. That
        // slot used to say "idle", which the empty state below now says in a sentence;
        // and setStatus() had no home at all before this.
        if (app.status_len > 0) {
            const st = app.status_buf[0..app.status_len];
            if (p.textWidth(st, .ui_small, 0) <= 430)
                p.textRight(st, .ui_small, app.status_color, 1330, 648)
            else
                p.textFit(st, .ui_small, app.status_color, 900, 648, 430);
        } else if (app.server) |s| {
            p.textRight(s.log_path, .ui_small, theme.pal.text_mute, 1330, 648);
        }
        p.line(374, 670, 1330, 670, theme.pal.line, 1);

        const log_area = Rect{ .x = 374, .y = 676, .w = 956, .h = 160 };
        if (app.log_len == 0) {
            var hint_buf: [192]u8 = undefined;
            const hint: []const u8 = if (app.demo)
                "Sample frame — the numbers above are invented, no server was launched."
            else if (app.server != null)
                "No output yet — the engine is loading."
            else if (app.attached_port) |aport| std.fmt.bufPrint(&hint_buf, "Attached to 127.0.0.1:{d}. Requests and warnings appear here.", .{aport}) catch ""
            else if (app.currentModel()) |m| std.fmt.bufPrint(&hint_buf, "Nothing running. LOAD starts {s} on :{d}.", .{ m.name, m.profile.port }) catch ""
            else "Nothing running.";
            p.textFit(hint, .ui_small, theme.pal.text_mute, log_area.x, log_area.y + 6, log_area.w);
        } else {
            var lines: [14][]const u8 = undefined;
            var n: usize = 0;
            var it = std.mem.splitScalar(u8, app.log_buf[0..app.log_len], '\n');
            while (it.next()) |line| {
                const trimmed = std.mem.trimEnd(u8, line, &[_]u8{13});
                if (trimmed.len == 0) continue;
                // skip our own polling noise so load progress stays visible
                if (std.mem.indexOf(u8, trimmed, "\"GET /health") != null or
                    std.mem.indexOf(u8, trimmed, "\"GET /metrics") != null or
                    std.mem.indexOf(u8, trimmed, "\"GET /stats") != null) continue;
                if (n < lines.len) {
                    lines[n] = trimmed;
                    n += 1;
                } else {
                    std.mem.copyForwards([]const u8, lines[0 .. lines.len - 1], lines[1..]);
                    lines[lines.len - 1] = trimmed;
                }
            }
            p.clip(log_area.x, log_area.y, log_area.w, log_area.h);
            var y = log_area.y;
            for (lines[0..n], 0..) |line, i| {
                const c = if (std.mem.indexOf(u8, line, "error") != null or std.mem.indexOf(u8, line, "ERROR") != null)
                    theme.pal.red
                else if (std.mem.indexOf(u8, line, "warn") != null or std.mem.indexOf(u8, line, "WARN") != null)
                    theme.pal.amber
                else if (i == n - 1)
                    theme.pal.text
                else
                    theme.pal.text_mute;
                const max_chars: usize = 150;
                const shown = if (line.len > max_chars) line[0..max_chars] else line;
                p.textFit(shown, .mono, c, log_area.x, y, log_area.w);
                y += 11.5;
            }
            p.resetClip();
        }

        if (app.menu_open) app.paintModelMenu(p);
        if (app.settings_open) app.paintSettings(p);
    }

    fn modelAccent(app: *const App, serving: bool) theme.Color {
        if (!serving) return theme.pal.violet;
        return if (app.snap_ok) theme.pal.green else theme.pal.amber;
    }

    /// The closed model selector: current model, its status dot, port, and a chevron.
    /// One compact bar replaces the per-model card list the rail used to draw.
    fn paintSelectorBar(app: *App, p: *gfx.Paint) void {
        const bar_r = menuBarRect();
        const m = app.currentModel() orelse return;
        const hot = app.hover == .model_menu or app.menu_open;
        p.panel(bar_r.x, bar_r.y, bar_r.w, bar_r.h, 10, if (hot) theme.pal.panel_hi else theme.pal.panel, theme.pal.panel_sunk, if (hot) theme.pal.line_hi else theme.pal.line, null);
        const serving = if (app.servingIndex()) |si| si == app.selected else false;
        const loading = serving and app.server != null and app.server.?.state == .loading;
        const accent = app.modelAccent(serving);
        p.fillCircle(bar_r.x + 16, bar_r.y + bar_r.h / 2, 4, accent);
        if (loading) p.glow(bar_r.x + 16, bar_r.y + bar_r.h / 2, 12, 12, theme.pal.amber, 90);
        // The port and the chevron own the right end; the name is fitted to what is
        // actually left. At a fixed w-88 it ran into ":8888" and read "…vis…8888".
        var port_buf: [16]u8 = undefined;
        const port_text = std.fmt.bufPrint(&port_buf, ":{d}", .{m.profile.port}) catch "";
        const chev_x = bar_r.x + bar_r.w - 20;
        const port_right = chev_x - 8;
        const port_w = p.textWidth(port_text, .mono, 0);
        const name_x = bar_r.x + 28;
        const name_w = @max(48.0, (port_right - port_w) - name_x - 10);
        p.textFit(m.name, .ui_bold, theme.pal.text, name_x, p.textTopIn(.ui_bold, bar_r.y, bar_r.h), name_w);
        p.textRight(port_text, .mono, theme.pal.text_mute, port_right, p.textTopIn(.mono, bar_r.y, bar_r.h));
        p.text(if (app.menu_open) "▲" else "▼", .ui_small, theme.pal.text_dim, chev_x, p.textTopIn(.ui_small, bar_r.y, bar_r.h));
    }

    /// The selected model's card: the only card in the rail. Same content the old
    /// per-model card carried (name, family·quant, size·shards, LOAD/UNLOAD, state).
    fn paintModelCard(app: *App, p: *gfx.Paint) void {
        const m = app.currentModel() orelse return;
        const i = app.selected;
        const c = app.cardRect(i);
        const selected = true;
        const serving = if (app.servingIndex()) |si| si == i else false;
        const loading = serving and app.server != null and app.server.?.state == .loading;
        const accent = app.modelAccent(serving);
        const border = if (selected) theme.alpha(accent, 200) else theme.pal.line;
        p.panel(c.x, c.y, c.w, c.h, 10, if (selected) theme.pal.panel_hi else theme.pal.panel, theme.pal.panel_sunk, border, if (selected) accent else null);

        p.fillCircle(c.x + 16, c.y + 18, 4, accent);
        if (loading) p.glow(c.x + 16, c.y + 18, 12, 12, theme.pal.amber, 90);
        // No name and no port here: the selector bar directly above already carries
        // both, and reading the same string twice in 40px is not a heading.
        var fam_buf: [64]u8 = undefined;
        const fam = if (m.quant.len > 0)
            std.fmt.bufPrint(&fam_buf, "{s} · {s}", .{ m.family, m.quant }) catch m.family
        else
            m.family;
        p.textFit(fam, .ui_small, theme.pal.text_dim, c.x + 28, c.y + 14, c.w - 40);
        var size_buf: [32]u8 = undefined;
        var meta_buf: [128]u8 = undefined;
        const size = util.fmtBytes(&size_buf, m.bytes);
        // "0 shards" reads as a defect; a single-file checkpoint just has none to name.
        const meta = if (m.shards > 0)
            std.fmt.bufPrint(&meta_buf, "{s} · {d} shards", .{ size, m.shards }) catch size
        else
            size;
        p.textFit(meta, .ui_small, theme.pal.text_mute, c.x + 28, c.y + 32, c.w - 40);

        const br = app.loadRect(i);
        const attached = serving and app.server == null and app.attached_port != null;
        const hot = (app.hover == .load or app.hover == .unload) and app.hover_index == i;
        if (serving) {
            p.panel(br.x, br.y, br.w, br.h, 7, theme.over(theme.pal.red, theme.pal.panel, if (hot) 90 else 60), theme.pal.panel_sunk, theme.alpha(theme.pal.red, 160), null);
            p.textIn("UNLOAD", .ui_label, theme.pal.red, br.x, br.y, br.w, br.h);
        } else {
            p.panel(br.x, br.y, br.w, br.h, 7, theme.alpha(theme.pal.violet, if (hot) 255 else 200), theme.alpha(theme.pal.violet_deep, 200), theme.alpha(theme.pal.violet, 255), null);
            p.textIn("LOAD", .ui_label, theme.pal.on_accent, br.x, br.y, br.w, br.h);
        }

        var state_buf: [64]u8 = undefined;
        // Nothing to say when nothing is serving: the drafter is already a row in
        // SERVE PLAN, so "drafter paired" beside LOAD only repeated it.
        var state_line: ?[]const u8 = null;
        if (loading) {
            state_line = std.fmt.bufPrint(&state_buf, "loading · {d}s", .{@divTrunc(util.nowMs(app.io) - app.server.?.started_ms, 1000)}) catch null;
        } else if (attached) {
            state_line = std.fmt.bufPrint(&state_buf, "attached · {d} lanes · ctx {d}", .{ m.profile.parallel, m.profile.context }) catch null;
        } else if (serving) {
            state_line = std.fmt.bufPrint(&state_buf, "{d} lanes · ctx {d}", .{ m.profile.parallel, m.profile.context }) catch null;
        }
        // The state line sits on the meta row, right-aligned: the button now spans the
        // card, so there is no room beside it.
        if (state_line) |sl| p.textRight(sl, .ui_small, accent, c.x + c.w - 12, c.y + 32);
    }

    /// The open model list: an opaque popup over the card and plan area. Text queued by
    /// the panels underneath is flushed first (the scrim rule), or it would draw on top
    /// of this list. Hit rectangles are menuRowRect's -- the same function, by rule.
    fn paintModelMenu(app: *App, p: *gfx.Paint) void {
        p.flushTextNow();
        // Opaque backdrop over the whole rows region, ending in the gutter between the
        // plan panel's text rows: without it, the plan's ENDPOINT line pokes out under
        // the last row half-clipped (the popup's edge falls mid-line).
        const g = railGeom(app);
        const n = app.cat.models.len;
        const last = menuRowRect(if (n > 0) n - 1 else 0);
        const cover_bottom = @max(last.y + last.h + 6, g.plan_y + 53);
        p.rect(12, 138, 332, cover_bottom - 138, theme.pal.bg_bot);
        for (app.cat.models, 0..) |m, i| {
            const r = menuRowRect(i);
            const serving = if (app.servingIndex()) |si| si == i else false;
            const accent = app.modelAccent(serving);
            const sel = app.selected == i;
            const hot = app.hover == .select_model and app.hover_index == i;
            p.panel(r.x, r.y, r.w, r.h, 8, if (sel or hot) theme.pal.panel_hi else theme.pal.panel, theme.pal.panel_sunk, if (sel) theme.alpha(accent, 200) else if (hot) theme.pal.line_hi else theme.pal.line, if (sel) accent else null);
            p.fillCircle(r.x + 16, r.y + 12, 4, accent);
            p.textFit(m.name, .ui, theme.pal.text, r.x + 28, r.y + 3, r.w - 96);
            var port_buf: [16]u8 = undefined;
            const port_text = std.fmt.bufPrint(&port_buf, ":{d}", .{m.profile.port}) catch "";
            // No warning on a shared port: entries on the same port are mutually
            // exclusive loads by design, and identity comes from the endpoint.
            p.textRight(port_text, .mono, theme.pal.text_mute, r.x + r.w - 12, r.y + 3);
            var eng_buf: [64]u8 = undefined;
            if (m.exe.len > 0) {
                const eng = std.fmt.bufPrint(&eng_buf, "{s}", .{util.basename(m.exe)}) catch "";
                p.textFit(eng, .ui_small, theme.pal.text_dim, r.x + 28, r.y + 23, r.w - 48);
            } else {
                p.textFit(m.family, .ui_small, theme.pal.text_dim, r.x + 28, r.y + 23, r.w - 48);
            }
        }
    }

    fn paintSettings(app: *App, p: *gfx.Paint) void {
        const px = (W - 560) / 2;
        const py = (H - 430) / 2;
        // the dashboard's text is queued for the end-of-frame flush; draw it now
        // so the scrim can actually cover it
        p.flushTextNow();
        // opaque scrim: the dashboard behind must not compete with the panel text
        p.rect(0, 0, W, H, theme.over(theme.pal.bg_bot, theme.rgb(0, 0, 0), 210));
        // solid body first so the gradient can never read as translucent
        p.panel(px, py, 560, 430, 16, theme.pal.panel_sunk, theme.pal.panel_sunk, theme.pal.panel_sunk, null);
        p.panel(px, py, 560, 430, 16, theme.pal.panel_hi, theme.pal.panel_sunk, theme.alpha(theme.pal.violet, 180), theme.pal.violet);
        app.label(p, "APPEARANCE", px + 28, py + 22);
        // No "saved to settings.json" and no "the window repaints immediately": the
        // first is a file the user never handles, the second is what a click is.
        p.text("Pick a chassis. Applies at once.", .ui_small, theme.pal.text_dim, px + 28, py + 50);

        for (theme.themes, 0..) |t, i| {
            const r = settingsRow(i);
            const active = theme.current == i;
            const hot = app.hover == .theme_pick and app.hover_index == i;
            p.panel(r.x, r.y, r.w, r.h, 10, if (active) theme.over(t.pal.violet, theme.pal.panel, 26) else if (hot) theme.pal.panel_hi else theme.pal.panel, theme.pal.panel_sunk, if (active) theme.alpha(t.pal.violet, 220) else theme.pal.line, null);
            var sx = r.x + 14;
            for ([_]theme.Color{ t.pal.bg_top, t.pal.panel_hi, t.pal.violet, t.pal.cyan, t.pal.magenta }) |c| {
                p.panel(sx, r.y + 13, 22, 40, 4, c, theme.alpha(c, 210), theme.pal.line, null);
                sx += 24;
            }
            p.text(t.name, .ui_bold, if (active) t.pal.violet else theme.pal.text, r.x + 150, r.y + 13);
            p.text(t.blurb, .ui_small, theme.pal.text_mute, r.x + 150, r.y + 33);
            // the accent border already says which one is active; a second "ACTIVE"
            // pill says it again in the loudest type in the row
        }

        p.text("Esc or click outside to close", .ui_small, theme.pal.text_mute, px + 28, py + 402);
    }
};

test "a live child can become healthy after the five-minute warning" {
    // An unsignalled event looks alive to serve.exited without starting a
    // process. Feed the timer directly so the test needs no socket or GPU.
    const handle = w.CreateEventW(null, 1, 0, null) orelse return error.CreateEvent;
    defer _ = w.CloseHandle(handle);
    const now = util.nowMs(std.testing.io);
    var mailbox: stats.Poller = .{ .port = 0 };
    var app: App = .{
        .gpa = std.testing.allocator,
        .io = std.testing.io,
        .cat = undefined,
        .parent_env = undefined,
        .cat_arena = undefined,
        .serve_arena = undefined,
        .frame = std.heap.ArenaAllocator.init(std.testing.allocator),
        .last_gpu_ms = now,
        .poller = &mailbox,
        .server = .{
            .child = undefined,
            .port = 0,
            .model_index = 0,
            .log_path = "C:/nonexistent-tensorfold-test/absent.log",
            .started_ms = now - 352_000,
        },
    };
    defer app.frame.deinit();
    app.server.?.child.id = @ptrCast(handle);
    app.tick();
    try std.testing.expectEqual(serve.State.loading, app.server.?.state);
    try std.testing.expectEqual(theme.pal.amber, app.status_color);
    try std.testing.expect(std.mem.startsWith(u8, app.status_buf[0..app.status_len], "still loading ("));
    mailbox.latest = .{ .ok = true, .healthy = true };
    app.tick();
    try std.testing.expectEqual(serve.State.serving, app.server.?.state);
    try std.testing.expect(app.snap_ok);
    try std.testing.expectEqual(theme.pal.green, app.status_color);

    app.last_result_ms -= 6000;
    app.tick();
    try std.testing.expect(!app.snap_ok);
    try std.testing.expectEqual(theme.pal.amber, app.status_color);
    try std.testing.expect(std.mem.startsWith(u8, app.status_buf[0..app.status_len], "no reply for "));
    try std.testing.expectEqual(serve.State.serving, app.server.?.state);
    mailbox.latest = .{ .ok = true, .healthy = true };
    app.tick();
    try std.testing.expect(app.snap_ok);
    try std.testing.expectEqual(theme.pal.green, app.status_color);
}

test "a stalled attachment counts missed seconds rather than timer ticks" {
    var app: App = .{
        .gpa = std.testing.allocator,
        .io = std.testing.io,
        .cat = undefined,
        .parent_env = undefined,
        .cat_arena = undefined,
        .serve_arena = undefined,
        .frame = std.heap.ArenaAllocator.init(std.testing.allocator),
        .attached_port = 1234,
        .snap_ok = true,
        .last_result_ms = 1000,
    };
    defer app.frame.deinit();
    app.checkStall(6000);
    try std.testing.expect(app.snap_ok);
    app.checkStall(7000);
    try std.testing.expect(!app.snap_ok);
    try std.testing.expectEqualStrings("no reply for 6 s", app.status_buf[0..app.status_len]);
    var now: i64 = 7250;
    while (now < 12000) : (now += 250) app.checkStall(now);
    try std.testing.expectEqual(@as(u32, 5), app.attach_failures);
    try std.testing.expect(app.attached_port != null);
    app.checkStall(12000);
    try std.testing.expect(app.attached_port == null);
}
