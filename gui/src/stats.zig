//! Polls the local TensorFold server: /health, /stats and /metrics, then
//! reduces the replies to the numbers the dashboard draws.
const std = @import("std");
const win = @import("win32.zig");

pub const Snapshot = struct {
    ok: bool = false,
    healthy: bool = false,
    model: []const u8 = "",
    version: []const u8 = "",
    backend: []const u8 = "",
    warming: bool = false,
    decode_tps: f64 = 0,
    prefill_tps: f64 = 0,
    running: u32 = 0,
    waiting: u32 = 0,
    gen_running: u64 = 0,
    prompt_total: u64 = 0,
    gen_total: u64 = 0,
    drafted: u64 = 0,
    accepted: u64 = 0,
    rounds: u64 = 0,
    mem_active: u64 = 0,
    mem_cache: u64 = 0,
    mem_peak: u64 = 0,
    mem_limit: u64 = 0,
    fill_prompt: ?u64 = null,
    fill_left: ?u64 = null,
    kv_ratio: f64 = 0,
    http_total: u64 = 0,
    ctx_window: u64 = 0,
    lanes: u64 = 0,
};

/// Both the mailbox and the UI have their own storage. Copying a Snapshot
/// alone would leave its slices pointing into the previous owner's buffers.
pub const Strings = struct {
    model: [1024]u8 = undefined,
    version: [128]u8 = undefined,
    backend: [128]u8 = undefined,

    pub fn copy(self: *Strings, source: Snapshot) Snapshot {
        var dest = source;
        inline for (.{ "model", "version", "backend" }) |field| {
            const value = @field(source, field);
            const buf = &@field(self, field);
            var n = @min(value.len, buf.len);
            while (n > 0 and n < value.len and value[n] & 0xc0 == 0x80) n -= 1;
            @memcpy(buf[0..n], value[0..n]);
            @field(dest, field) = buf[0..n];
        }
        return dest;
    }
};

/// One mailbox per attachment/load, even when the next server uses the same
/// port. Zig 0.17 Client.fetch has no connect/read deadline (connectTcpOptions
/// doesn't forward timeout either). A stalled worker owns everything it uses
/// until it returns, so switching targets and closing never join it.
pub const Poller = struct {
    port: u16,
    // The UI and worker each keep the lock storage alive until their own
    // ReleaseSRWLockExclusive call has returned, even if the other side exits.
    refs: std.atomic.Value(u32) = .init(2),
    lock: win.SRWLOCK = .{},
    changed: win.CONDITION_VARIABLE = .{},
    stopped: bool = false,
    strings: Strings = .{},
    latest: ?Snapshot = null,

    pub fn start(port: u16) !*Poller {
        const self = try std.heap.page_allocator.create(Poller);
        errdefer std.heap.page_allocator.destroy(self);
        self.* = .{ .port = port };
        const thread = try std.Thread.spawn(.{}, run, .{self});
        thread.detach();
        return self;
    }

    fn release(self: *Poller) void {
        if (self.refs.fetchSub(1, .acq_rel) == 1) std.heap.page_allocator.destroy(self);
    }

    pub fn stop(self: *Poller) void {
        defer self.release();
        win.AcquireSRWLockExclusive(&self.lock);
        defer win.ReleaseSRWLockExclusive(&self.lock);
        self.stopped = true;
        win.WakeConditionVariable(&self.changed);
    }

    /// Timer ticks never wait. Only an initial port probe gets a small budget.
    /// Consume each result once so a faster --shot loop cannot count one
    /// missed poll as several consecutive failures.
    pub fn take(self: *Poller, strings: *Strings, wait_ms: u32) ?Snapshot {
        win.AcquireSRWLockExclusive(&self.lock);
        defer win.ReleaseSRWLockExclusive(&self.lock);
        if (self.latest == null and wait_ms != 0)
            _ = win.SleepConditionVariableSRW(&self.changed, &self.lock, wait_ms, 0);
        const result = self.latest orelse return null;
        self.latest = null;
        return strings.copy(result);
    }

    fn run(self: *Poller) void {
        const a = std.heap.page_allocator;
        defer self.release();
        var threaded = std.Io.Threaded.init(a, .{});
        defer threaded.deinit();
        var client: std.http.Client = .{ .allocator = a, .io = threaded.io() };
        defer client.deinit();
        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();

        while (true) {
            const started = win.GetTickCount64();
            _ = arena.reset(.retain_capacity);
            var snap: Snapshot = .{};
            _ = poll(&client, arena.allocator(), self.port, &snap);

            win.AcquireSRWLockExclusive(&self.lock);
            defer win.ReleaseSRWLockExclusive(&self.lock);
            if (self.stopped) return;
            self.latest = self.strings.copy(snap);
            win.WakeConditionVariable(&self.changed);
            const elapsed = win.GetTickCount64() - started;
            if (elapsed < 1000)
                _ = win.SleepConditionVariableSRW(&self.changed, &self.lock, @intCast(1000 - elapsed), 0);
            if (self.stopped) return;
        }
    }
};

test "poller storage survives until both owners release it" {
    const worker = try std.heap.page_allocator.create(Poller);
    worker.* = .{ .port = 0 };
    worker.stop();
    try std.testing.expectEqual(@as(u32, 1), worker.refs.load(.acquire));
    try std.testing.expect(worker.stopped);
    worker.release();

    const ui = try std.heap.page_allocator.create(Poller);
    ui.* = .{ .port = 0 };
    ui.release();
    try std.testing.expectEqual(@as(u32, 1), ui.refs.load(.acquire));
    ui.stop();
}

test "taking a poll isolates strings and consumes the result once" {
    var mailbox: Poller = .{ .port = 0 };
    var ui: Strings = .{};
    var name = "original".*;
    mailbox.latest = mailbox.strings.copy(.{ .model = &name, .version = "1", .backend = "cuda" });
    name[0] = 'X';
    const snap = mailbox.take(&ui, 0).?;
    try std.testing.expect(mailbox.take(&ui, 0) == null);
    mailbox.latest = mailbox.strings.copy(.{ .model = "next", .version = "2", .backend = "cpu" });
    try std.testing.expectEqualStrings("original", snap.model);
    try std.testing.expectEqualStrings("1", snap.version);
    try std.testing.expectEqualStrings("cuda", snap.backend);
}

fn objGet(v: std.json.Value, key: []const u8) ?std.json.Value {
    return switch (v) {
        .object => |o| o.get(key),
        else => null,
    };
}

fn num(v: ?std.json.Value) f64 {
    const val = v orelse return 0;
    return switch (val) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .number_string => |s| std.fmt.parseFloat(f64, s) catch 0,
        else => 0,
    };
}

fn uint(v: ?std.json.Value) u64 {
    return @intFromFloat(@max(0, num(v)));
}

fn str(v: ?std.json.Value) []const u8 {
    const val = v orelse return "";
    return switch (val) {
        .string => |s| s,
        else => "",
    };
}

pub fn httpGet(client: *std.http.Client, port: u16, path: []const u8, buf: []u8) ![]const u8 {
    var url_buf: [256]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}{s}", .{ port, path });
    var w = std.Io.Writer.fixed(buf);
    const res = try client.fetch(.{
        .location = .{ .url = url },
        .response_writer = &w,
        .keep_alive = false,
    });
    if (@intFromEnum(res.status) < 200 or @intFromEnum(res.status) >= 300) return error.BadStatus;
    return w.buffered();
}

/// A completion can outlive a rescan, the next snapshot, or the window itself.
/// Give it a private model name and I/O state so shutdown never has to join it.
pub fn startWarmup(port: u16, model: []const u8, max_tokens: u32) !void {
    const copy = try std.heap.page_allocator.dupe(u8, model);
    errdefer std.heap.page_allocator.free(copy);
    const thread = try std.Thread.spawn(.{}, runWarmup, .{ port, copy, max_tokens });
    thread.detach();
}

fn runWarmup(port: u16, model: []const u8, max_tokens: u32) void {
    const a = std.heap.page_allocator;
    defer a.free(model);
    var threaded = std.Io.Threaded.init(a, .{});
    defer threaded.deinit();
    var client: std.http.Client = .{ .allocator = a, .io = threaded.io() };
    defer client.deinit();
    const ok = warmup(&client, port, model, max_tokens);
    std.debug.print("warmup ok={}\n", .{ok});
}

/// One short chat request so the dashboard has decode numbers to show.
pub fn warmup(client: *std.http.Client, port: u16, model: []const u8, max_tokens: u32) bool {
    var url_buf: [256]u8 = undefined;
    const url = std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/v1/chat/completions", .{port}) catch return false;
    var body_buf: [512]u8 = undefined;
    const body = std.fmt.bufPrint(&body_buf,
        "{{\"model\":\"{s}\",\"messages\":[{{\"role\":\"user\",\"content\":\"Write a paragraph about the sea.\"}}],\"max_tokens\":{d},\"temperature\":0.2}}",
        .{ model, max_tokens }) catch return false;
    var out: [64 << 10]u8 = undefined;
    var w = std.Io.Writer.fixed(&out);
    const res = client.fetch(.{
        .location = .{ .url = url },
        .method = .POST,
        .payload = body,
        .response_writer = &w,
        .keep_alive = false,
        .headers = .{ .content_type = .{ .override = "application/json" } },
    }) catch return false;
    return @intFromEnum(res.status) >= 200 and @intFromEnum(res.status) < 300;
}

/// Fills `out` from /health and /stats. Returns false when the server is not answering.
pub fn poll(
    client: *std.http.Client,
    a: std.mem.Allocator,
    port: u16,
    out: *Snapshot,
) bool {
    out.* = .{};

    var health_buf: [64 << 10]u8 = undefined;
    const health_body = httpGet(client, port, "/health", &health_buf) catch return false;
    // The returned strings must survive health_buf until the worker copies them.
    const health = std.json.parseFromSliceLeaky(std.json.Value, a, health_body, .{ .allocate = .alloc_always }) catch return false;
    out.ok = true;
    out.healthy = std.mem.eql(u8, str(objGet(health, "status")), "ok");
    out.model = str(objGet(health, "model"));
    out.version = str(objGet(health, "version"));
    out.backend = str(objGet(health, "backend"));
    out.warming = switch (objGet(health, "warming") orelse std.json.Value{ .bool = false }) {
        .bool => |b| b,
        else => false,
    };
    out.lanes = uint(objGet(health, "max_batch_size"));
    if (objGet(health, "memory")) |mem| {
        out.mem_active = uint(objGet(mem, "active"));
        out.mem_cache = uint(objGet(mem, "cache"));
        out.mem_peak = uint(objGet(mem, "peak"));
        out.mem_limit = uint(objGet(mem, "limit"));
    }

    var stats_buf: [128 << 10]u8 = undefined;
    const stats_body = httpGet(client, port, "/stats?poll=1", &stats_buf) catch return true;
    const stats = std.json.parseFromSliceLeaky(std.json.Value, a, stats_body, .{}) catch return true;
    out.decode_tps = num(objGet(stats, "decode_tokens_per_second"));
    out.prefill_tps = num(objGet(stats, "prefill_tokens_per_second"));
    out.running = @intCast(@min(uint(objGet(stats, "running")), std.math.maxInt(u32)));
    out.waiting = @intCast(@min(uint(objGet(stats, "waiting")), std.math.maxInt(u32)));
    out.gen_running = uint(objGet(stats, "generation_tokens_running"));
    out.prompt_total = uint(objGet(stats, "prompt_tokens_total"));
    out.gen_total = uint(objGet(stats, "generation_tokens_total"));
    out.drafted = uint(objGet(stats, "mtp_drafted_total"));
    out.accepted = uint(objGet(stats, "mtp_accepted_total"));
    out.rounds = uint(objGet(stats, "decode_rounds_total"));
    if (objGet(stats, "fill_prompt_tokens")) |v| out.fill_prompt = uint(v);
    if (objGet(stats, "fill_tokens_left")) |v| out.fill_left = uint(v);
    if (objGet(stats, "memory")) |mem| {
        out.mem_active = uint(objGet(mem, "active"));
        out.mem_cache = uint(objGet(mem, "cache"));
        out.mem_peak = uint(objGet(mem, "peak"));
        if (objGet(mem, "limit")) |v| out.mem_limit = uint(v);
    }

    var metrics_buf: [256 << 10]u8 = undefined;
    if (httpGet(client, port, "/metrics", &metrics_buf)) |body| {
        var it = std.mem.splitScalar(u8, body, '\n');
        while (it.next()) |line| {
            if (std.mem.startsWith(u8, line, "tensorfold:kv_cache_usage_ratio{")) {
                if (std.mem.lastIndexOfScalar(u8, line, ' ')) |sp| {
                    const v = std.fmt.parseFloat(f64, line[sp + 1 ..]) catch 0;
                    out.kv_ratio = @max(out.kv_ratio, v);
                }
            } else if (std.mem.startsWith(u8, line, "tensorfold:requests_total{")) {
                if (std.mem.lastIndexOfScalar(u8, line, ' ')) |sp| {
                    out.http_total += std.fmt.parseInt(u64, line[sp + 1 ..], 10) catch 0;
                }
            }
        }
    } else |_| {}
    return true;
}
