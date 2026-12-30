const std = @import("std");

const spinner = @import("lib").spinner;

test "visibleLen counts ascii, utf8 codepoints and skips ansi escapes" {
    try std.testing.expectEqual(@as(usize, 0), spinner.visibleLen(""));
    try std.testing.expectEqual(@as(usize, 5), spinner.visibleLen("hello"));

    try std.testing.expectEqual(@as(usize, 2), spinner.visibleLen("áé"));
    try std.testing.expectEqual(@as(usize, 1), spinner.visibleLen("\u{2502}"));
    try std.testing.expectEqual(@as(usize, 1), spinner.visibleLen("\u{2713}"));
    try std.testing.expectEqual(@as(usize, 3), spinner.visibleLen("a✓b"));

    try std.testing.expectEqual(@as(usize, 1), spinner.visibleLen("\x1b[32mA\x1b[0m"));
    try std.testing.expectEqual(@as(usize, 3), spinner.visibleLen("\x1b[1;36mabc\x1b[0m"));
    try std.testing.expectEqual(@as(usize, 2), spinner.visibleLen("\u{2502}\x1b[90mx\x1b[0m"));
}

test "visibleLen matches codepoint count for plain text" {
    const ascii = "sleep 0.25 - 10 files";
    try std.testing.expectEqual(ascii.len, spinner.visibleLen(ascii));

    const sample = "sleep 0.25 · 10 files";
    try std.testing.expectEqual(@as(usize, 21), spinner.visibleLen(sample));
}

test "spinner themes are well formed" {
    try std.testing.expect(spinner.themes.len > 0);

    for (spinner.themes) |theme| {
        try std.testing.expect(theme.name.len > 0);
        try std.testing.expect(theme.glyphs.len > 0);
        for (theme.glyphs) |glyph| {
            try std.testing.expect(glyph.len > 0);
        }
    }

    for (spinner.themes, 0..) |a, i| {
        for (spinner.themes[i + 1 ..]) |b| {
            try std.testing.expect(!std.mem.eql(u8, a.name, b.name));
        }
    }
}

test "spinner frames are non-empty" {
    try std.testing.expect(spinner.frames.len > 0);
    for (spinner.frames) |frame| {
        try std.testing.expect(frame.len > 0);
    }
}

test "termWidth always reports a sane minimum" {
    try std.testing.expect(spinner.termWidth() >= 40);
}

extern "c" fn dup(old_fd: c_int) c_int;
extern "c" fn dup2(old_fd: c_int, new_fd: c_int) c_int;
extern "c" fn close(fd: c_int) c_int;
extern "c" fn open(path: [*:0]const u8, flags: c_int, mode: c_int) c_int;

fn captureSilencingStdout(
    argv: []const []const u8,
    environ_map: ?*const std.process.Environ.Map,
) !spinner.CaptureResult {
    const ansi = @import("lib").ansi;
    const prev_enabled = ansi.enabled;
    ansi.enabled = true;
    defer ansi.enabled = prev_enabled;

    var threaded_io = std.Io.Threaded.init(std.testing.allocator, .{
        .environ = @import("lib").env.processEnviron(),
    });
    defer threaded_io.deinit();

    const saved_stdout = dup(1);
    if (saved_stdout < 0) return error.DupFailed;
    defer _ = close(saved_stdout);

    const devnull = open("/dev/null", 1, 0);
    if (devnull < 0) return error.OpenFailed;
    defer _ = close(devnull);
    if (dup2(devnull, 1) < 0) return error.DupFailed;
    defer _ = dup2(saved_stdout, 1);

    return spinner.runCaptureWithSpinner(
        threaded_io.io(),
        std.testing.allocator,
        argv,
        ".",
        "label",
        "",
        environ_map,
    );
}

fn expectExitCode(expected: u8, result: spinner.CaptureResult) !void {
    switch (result.term) {
        .exited => |code| try std.testing.expectEqual(expected, code),
        else => return error.UnexpectedTermination,
    }
}

test "runCaptureWithSpinner terminates for stderr-only failing commands" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;

    const result = try captureSilencingStdout(
        &.{ "sh", "-c", "printf 'cargo metadata error' >&2; exit 101" },
        null,
    );
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 0), result.stdout.len);
    try std.testing.expectEqualStrings("cargo metadata error", result.stderr);
    try expectExitCode(101, result);
}

test "runCaptureWithSpinner drains large stderr output without stalling" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;

    const result = try captureSilencingStdout(
        &.{ "sh", "-c", "head -c 262144 /dev/zero | tr '\\0' e >&2; exit 3" },
        null,
    );
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 0), result.stdout.len);
    try std.testing.expectEqual(@as(usize, 262144), result.stderr.len);
    try std.testing.expectEqual(@as(u8, 'e'), result.stderr[0]);
    try std.testing.expectEqual(@as(u8, 'e'), result.stderr[result.stderr.len - 1]);
    try expectExitCode(3, result);
}

test "runCaptureWithSpinner captures stdout and stderr separately" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;

    const result = try captureSilencingStdout(
        &.{ "sh", "-c", "printf out; printf err >&2" },
        null,
    );
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("out", result.stdout);
    try std.testing.expectEqualStrings("err", result.stderr);
    try expectExitCode(0, result);
}

test "runCaptureWithSpinner drains both pipes beyond their buffers" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;

    const result = try captureSilencingStdout(
        &.{ "sh", "-c", "head -c 262144 /dev/zero; head -c 262144 /dev/zero >&2" },
        null,
    );
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 262144), result.stdout.len);
    try std.testing.expectEqual(@as(usize, 262144), result.stderr.len);
    try expectExitCode(0, result);
}

test "runCaptureWithSpinner reports termination by signal" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;

    const result = try captureSilencingStdout(&.{ "sh", "-c", "kill -TERM $$" }, null);
    defer result.deinit(std.testing.allocator);

    switch (result.term) {
        .signal => |sig| try std.testing.expectEqual(std.posix.SIG.TERM, sig),
        else => return error.UnexpectedTermination,
    }
}

test "task can invoke a fake executable found only via the prepended PATH" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;

    const io = std.testing.io;
    const allocator = std.testing.allocator;

    var tmp_dir = std.testing.tmpDir(.{});
    defer tmp_dir.cleanup();

    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp_dir.dir.realPath(io, &path_buf);
    const root = path_buf[0..root_len];

    try tmp_dir.dir.createDirPath(io, "node_modules/.bin");

    var file = try tmp_dir.dir.createFile(io, "node_modules/.bin/neostaged-fake-tool", .{});
    var write_buf: [256]u8 = undefined;
    var writer = file.writer(io, &write_buf);
    try writer.interface.writeAll("#!/bin/sh\necho fake-tool-ok\n");
    try writer.interface.flush();
    if (std.c.fchmod(file.handle, 0o755) != 0) return error.ChmodFailed;
    file.close(io);

    var environ_map = try @import("lib").env.taskEnvironMap(allocator, root);
    defer environ_map.deinit();

    const result = try captureSilencingStdout(
        &.{ "sh", "-c", "neostaged-fake-tool" },
        &environ_map,
    );
    defer result.deinit(allocator);

    try expectExitCode(0, result);
    try std.testing.expectEqualStrings("fake-tool-ok\n", result.stdout);
}

test "runCaptureWithSpinner does not hold fast commands until the next frame" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;

    var total_ms: i64 = 0;
    for (0..20) |_| {
        const result = try captureSilencingStdout(&.{ "sh", "-c", "exit 3" }, null);
        defer result.deinit(std.testing.allocator);
        try expectExitCode(3, result);
        total_ms += result.elapsed_ms;
    }

    // Waiting for one 80ms frame per command would take at least 1600ms.
    try std.testing.expect(total_ms < 1000);
}

test "runCaptureWithSpinner waits for a child that closes its output early" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;

    const result = try captureSilencingStdout(
        &.{ "sh", "-c", "echo out; exec >&- 2>&-; sleep 0.3; exit 7" },
        null,
    );
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("out\n", result.stdout);
    try expectExitCode(7, result);
    try std.testing.expect(result.elapsed_ms >= 300);
}
