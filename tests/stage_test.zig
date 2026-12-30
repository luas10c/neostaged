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

fn stage(repo: Repo, files: [][]const u8) !void {
    const result = try git.stageFiles(io, allocator, repo.root, files);
    defer result.deinit(allocator);
    try std.testing.expect(result.ok());
}

test "stageFiles stages edits, additions and deletions of the given files only" {
    var repo = try Repo.init();
    defer repo.deinit();

    try repo.write("edited.txt", "old\n");
    try repo.write("deleted.txt", "old\n");
    try repo.write("other.txt", "old\n");
    try repo.run(&.{ "git", "add", "-A" });

    try repo.write("edited.txt", "new\n");
    try repo.write("other.txt", "new\n");
    try repo.write("added \u{e9}.txt", "new\n");
    try repo.tmp.dir.deleteFile(io, "deleted.txt");

    var files = [_][]const u8{ "edited.txt", "deleted.txt", "added \u{e9}.txt" };
    try stage(repo, &files);

    const staged = try repo.output(&.{ "git", "ls-files", "-z" });
    defer allocator.free(staged);
    try std.testing.expectEqualStrings("added \u{e9}.txt\x00edited.txt\x00other.txt\x00", staged);

    const unstaged = try repo.output(&.{ "git", "diff", "--name-only" });
    defer allocator.free(unstaged);
    try std.testing.expectEqualStrings("other.txt\n", unstaged);
}

test "stageFiles treats glob characters in names literally" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;

    var repo = try Repo.init();
    defer repo.deinit();

    try repo.write("[id].ts", "old\n");
    try repo.write("i.ts", "old\n");
    try repo.run(&.{ "git", "add", "-A" });
    try repo.write("[id].ts", "new\n");
    try repo.write("i.ts", "new\n");

    var files = [_][]const u8{"[id].ts"};
    try stage(repo, &files);

    const unstaged = try repo.output(&.{ "git", "diff", "--name-only" });
    defer allocator.free(unstaged);
    try std.testing.expectEqualStrings("i.ts\n", unstaged);
}
