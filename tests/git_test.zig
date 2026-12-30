const std = @import("std");

const git = @import("lib").git;

const io = std.testing.io;
const allocator = std.testing.allocator;

const Repo = struct {
    tmp: std.testing.TmpDir,
    root: [:0]const u8,

    fn init() !Repo {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        const root = try tmp.dir.realPathFileAlloc(io, ".", allocator);
        errdefer allocator.free(root);

        const repo = Repo{ .tmp = tmp, .root = root };
        try repo.run(&.{ "git", "init", "-q" });
        return repo;
    }

    fn deinit(self: *Repo) void {
        allocator.free(self.root);
        self.tmp.cleanup();
    }

    fn run(self: Repo, argv: []const []const u8) !void {
        allocator.free(try self.output(argv));
    }

    fn output(self: Repo, argv: []const []const u8) ![]const u8 {
        const result = try std.process.run(allocator, io, .{ .argv = argv, .cwd = .{ .path = self.root } });
        defer allocator.free(result.stderr);
        errdefer allocator.free(result.stdout);
        try std.testing.expect(result.term == .exited and result.term.exited == 0);
        return result.stdout;
    }

    fn write(self: Repo, path: []const u8, data: []const u8) !void {
        try self.tmp.dir.writeFile(io, .{ .sub_path = path, .data = data });
    }

    fn expectFile(self: Repo, path: []const u8, expected: []const u8) !void {
        const actual = try self.tmp.dir.readFileAlloc(io, path, allocator, .unlimited);
        defer allocator.free(actual);
        try std.testing.expectEqualStrings(expected, actual);
    }
};

test "partially staged files survive a snapshot, discard and restore round trip" {
    var repo = try Repo.init();
    defer repo.deinit();

    // More files than fit in one batch, so ids must stay paired across batches.
    const count = 130;
    var paths: [count][]const u8 = undefined;
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    for (&paths, 0..) |*path, i| {
        path.* = try std.fmt.allocPrint(arena, "file {d}.txt", .{i});
        try repo.write(path.*, try std.fmt.allocPrint(arena, "a{d}\nb\nc\nd\ne\n", .{i}));
    }
    try repo.run(&.{ "git", "add", "-A" });
    for (paths, 0..) |path, i| {
        try repo.write(path, try std.fmt.allocPrint(arena, "a{d}\nb\nc\nd\nunstaged {d}", .{ i, i }));
    }

    const hidden = try git.snapshotPartiallyStaged(io, allocator, repo.root, &paths);
    defer {
        for (hidden) |item| item.deinit(allocator);
        allocator.free(hidden);
    }
    try std.testing.expectEqual(@as(usize, count), hidden.len);

    try git.discardWorktreeChanges(io, allocator, repo.root, &paths);
    try repo.expectFile(paths[129], "a129\nb\nc\nd\ne\n");

    // A task edits one file, which must be merged with its unstaged change.
    try repo.write(paths[7], "TASK\nb\nc\nd\ne\n");

    try std.testing.expect(try git.restoreHiddenPartials(io, allocator, repo.root, hidden));
    for (paths, 0..) |path, i| {
        if (i == 7) continue;
        try repo.expectFile(path, try std.fmt.allocPrint(arena, "a{d}\nb\nc\nd\nunstaged {d}", .{ i, i }));
    }
    try repo.expectFile(paths[7], "TASK\nb\nc\nd\nunstaged 7");
}

test "restore reports a conflict between a task edit and an unstaged change" {
    var repo = try Repo.init();
    defer repo.deinit();

    var paths = [_][]const u8{"a.txt"};
    try repo.write("a.txt", "one\n");
    try repo.run(&.{ "git", "add", "-A" });
    try repo.write("a.txt", "unstaged\n");

    const hidden = try git.snapshotPartiallyStaged(io, allocator, repo.root, &paths);
    defer {
        for (hidden) |item| item.deinit(allocator);
        allocator.free(hidden);
    }
    try git.discardWorktreeChanges(io, allocator, repo.root, &paths);
    try repo.write("a.txt", "task\n");

    try std.testing.expect(!try git.restoreHiddenPartials(io, allocator, repo.root, hidden));
}
