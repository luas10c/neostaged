const std = @import("std");

const env = @import("lib").env;

test "prependPathValue prepends dir to existing PATH" {
    const allocator = std.testing.allocator;
    const sep = env.path_separator;

    const result = try env.prependPathValue(allocator, "/work/node_modules/.bin", "/usr/bin");
    defer allocator.free(result);

    const expected = try std.fmt.allocPrint(allocator, "/work/node_modules/.bin{c}/usr/bin", .{sep});
    defer allocator.free(expected);
    try std.testing.expectEqualStrings(expected, result);
}

test "prependPathValue handles missing or empty PATH" {
    const allocator = std.testing.allocator;

    const no_path = try env.prependPathValue(allocator, "/work/node_modules/.bin", null);
    defer allocator.free(no_path);
    try std.testing.expectEqualStrings("/work/node_modules/.bin", no_path);

    const empty_path = try env.prependPathValue(allocator, "/work/node_modules/.bin", "");
    defer allocator.free(empty_path);
    try std.testing.expectEqualStrings("/work/node_modules/.bin", empty_path);
}

test "prependPathValue does not duplicate an already leading dir" {
    const allocator = std.testing.allocator;
    const sep = env.path_separator;

    const existing = try std.fmt.allocPrint(allocator, "/work/node_modules/.bin{c}/usr/bin", .{sep});
    defer allocator.free(existing);

    const result = try env.prependPathValue(allocator, "/work/node_modules/.bin", existing);
    defer allocator.free(result);
    try std.testing.expectEqualStrings(existing, result);
}

test "prependPathValue with empty dir returns PATH unchanged" {
    const allocator = std.testing.allocator;

    const result = try env.prependPathValue(allocator, "", "/usr/bin");
    defer allocator.free(result);
    try std.testing.expectEqualStrings("/usr/bin", result);
}

test "taskEnvironMap inherits PATH and prepends node_modules/.bin" {
    const allocator = std.testing.allocator;
    const sep = env.path_separator;

    var map = try env.taskEnvironMap(allocator, "/work");
    defer map.deinit();

    const path = map.get("PATH") orelse return error.MissingPath;
    const bin_dir = "/work/node_modules/.bin";
    try std.testing.expect(std.mem.startsWith(u8, path, bin_dir));
    if (path.len > bin_dir.len) {
        try std.testing.expectEqual(sep, path[bin_dir.len]);
    }
    if (std.c.getenv("PATH")) |inherited| {
        if (std.mem.span(inherited).len > 0) {
            try std.testing.expect(std.mem.indexOf(u8, path, std.mem.span(inherited)) != null);
        }
    }
}
