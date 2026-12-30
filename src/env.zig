const builtin = @import("builtin");
const std = @import("std");

pub const path_separator: u8 = if (builtin.os.tag == .windows) ';' else ':';

pub fn processEnviron() std.process.Environ {
    if (comptime builtin.os.tag == .windows) {
        return .{ .block = .global };
    } else {
        // Dynamic libraries on macOS cannot rely on the `environ` symbol.
        const c_environ = if (comptime builtin.os.tag.isDarwin()) _NSGetEnviron().* else std.c.environ;
        var count: usize = 0;
        while (c_environ[count] != null) : (count += 1) {}
        const slice: [:null]const ?[*:0]const u8 = @ptrCast(c_environ[0..count :null]);
        return .{ .block = .{ .slice = slice } };
    }
}

extern "c" fn _NSGetEnviron() *[*:null]?[*:0]u8;

pub fn prependPathValue(
    allocator: std.mem.Allocator,
    dir: []const u8,
    existing: ?[]const u8,
) ![]u8 {
    const current = existing orelse "";
    if (dir.len == 0) return try allocator.dupe(u8, current);
    if (current.len == 0) return try allocator.dupe(u8, dir);
    if (std.mem.eql(u8, current, dir)) return try allocator.dupe(u8, current);
    if (std.mem.startsWith(u8, current, dir) and current[dir.len] == path_separator) {
        return try allocator.dupe(u8, current);
    }
    return try std.fmt.allocPrint(allocator, "{s}{c}{s}", .{ dir, path_separator, current });
}

pub fn prependToPath(
    allocator: std.mem.Allocator,
    map: *std.process.Environ.Map,
    dir: []const u8,
) !void {
    if (dir.len == 0) return;
    const updated = try prependPathValue(allocator, dir, map.get("PATH"));
    defer allocator.free(updated);
    try map.put("PATH", updated);
}

pub fn taskEnvironMap(
    allocator: std.mem.Allocator,
    cwd: []const u8,
) !std.process.Environ.Map {
    var map = try std.process.Environ.createMap(processEnviron(), allocator);
    errdefer map.deinit();

    const bin_dir = try std.fs.path.join(allocator, &.{ cwd, "node_modules", ".bin" });
    defer allocator.free(bin_dir);
    try prependToPath(allocator, &map, bin_dir);

    return map;
}
