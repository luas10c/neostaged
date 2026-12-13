const std = @import("std");

const spinner = @import("lib").spinner;

test "visibleLen counts ascii, utf8 codepoints and skips ansi escapes" {
    try std.testing.expectEqual(@as(usize, 0), spinner.visibleLen(""));
    try std.testing.expectEqual(@as(usize, 5), spinner.visibleLen("hello"));

    // Multi-byte characters count as one display column each.
    try std.testing.expectEqual(@as(usize, 2), spinner.visibleLen("áé"));
    try std.testing.expectEqual(@as(usize, 1), spinner.visibleLen("\u{2502}")); // │
    try std.testing.expectEqual(@as(usize, 1), spinner.visibleLen("\u{2713}")); // ✓
    try std.testing.expectEqual(@as(usize, 3), spinner.visibleLen("a✓b"));

    // ANSI escape sequences occupy no columns.
    try std.testing.expectEqual(@as(usize, 1), spinner.visibleLen("\x1b[32mA\x1b[0m"));
    try std.testing.expectEqual(@as(usize, 3), spinner.visibleLen("\x1b[1;36mabc\x1b[0m"));
    try std.testing.expectEqual(@as(usize, 2), spinner.visibleLen("\u{2502}\x1b[90mx\x1b[0m"));
}

test "visibleLen matches codepoint count for plain text" {
    // ASCII: columns == bytes.
    const ascii = "sleep 0.25 - 10 files";
    try std.testing.expectEqual(ascii.len, spinner.visibleLen(ascii));

    // "·" is one display column despite being two UTF-8 bytes.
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

    // Theme names must stay unique so NEOSTAGED_SPINNER stays unambiguous.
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
    // Falls back to 80 when the ioctl is unavailable (CI, pipes).
    try std.testing.expect(spinner.termWidth() >= 40);
}

extern "c" fn dup(old_fd: c_int) c_int;
extern "c" fn dup2(old_fd: c_int, new_fd: c_int) c_int;
extern "c" fn close(fd: c_int) c_int;
extern "c" fn open(path: [*:0]const u8, flags: c_int, mode: c_int) c_int;

/// Runs a command through the animated capture path with stdout sent to
/// /dev/null: `zig build test` carries its control protocol on stdout, so
/// spinner frames must never reach it.
fn captureSilencingStdout(argv: []const []const u8) !spinner.CaptureResult {
    const ansi = @import("lib").ansi;
    const prev_enabled = ansi.enabled;
    ansi.enabled = true;
    defer ansi.enabled = prev_enabled;

    var threaded_io = std.Io.Threaded.init(std.testing.allocator, .{});
    defer threaded_io.deinit();

    const saved_stdout = dup(1);
    if (saved_stdout < 0) return error.DupFailed;
    defer _ = close(saved_stdout);

    const devnull = open("/dev/null", 1, 0); // O_WRONLY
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
    );
}

fn expectExitCode(expected: u8, result: spinner.CaptureResult) !void {
    switch (result.term) {
        .exited => |code| try std.testing.expectEqual(expected, code),
        else => return error.UnexpectedTermination,
    }
}

test "runCaptureWithSpinner terminates for stderr-only failing commands" {
    // Regression: once stdout reached EOF, the final drain loop polled only
    // pollfds[0] (a -1 placeholder), so stderr was never drained to EOF and
    // a command like a failing `cargo fmt` (all output on stderr, empty
    // stdout) hung forever after exiting.
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;

    const result = try captureSilencingStdout(
        &.{ "sh", "-c", "printf 'cargo metadata error' >&2; exit 101" },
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
    );
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 262144), result.stdout.len);
    try std.testing.expectEqual(@as(usize, 262144), result.stderr.len);
    try expectExitCode(0, result);
}

test "runCaptureWithSpinner reports termination by signal" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;

    const result = try captureSilencingStdout(&.{ "sh", "-c", "kill -TERM $$" });
    defer result.deinit(std.testing.allocator);

    switch (result.term) {
        .signal => |sig| try std.testing.expectEqual(std.posix.SIG.TERM, sig),
        else => return error.UnexpectedTermination,
    }
}
