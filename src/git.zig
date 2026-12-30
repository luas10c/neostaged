const std = @import("std");

pub const backup_ref = "refs/neostaged/backup";

fn gitRun(
    io: std.Io,
    allocator: std.mem.Allocator,
    repo_root: []const u8,
    argv: []const []const u8,
) !CaptureResult {
    var full_argv: std.ArrayListUnmanaged([]const u8) = .empty;
    defer full_argv.deinit(allocator);

    try full_argv.append(allocator, "git");
    try full_argv.appendSlice(allocator, argv);

    const result = std.process.run(allocator, io, .{
        .argv = full_argv.items,
        .cwd = .{ .path = repo_root },
    }) catch |err| {
        return err;
    };

    return CaptureResult{
        .stdout = result.stdout,
        .stderr = result.stderr,
        .term = result.term,
    };
}

/// Like `gitRun`, but feeds `input` to the child's stdin. The input is written
/// from its own thread so a child that blocks on a full stdout or stderr pipe
/// cannot deadlock against us.
fn gitRunInput(
    io: std.Io,
    allocator: std.mem.Allocator,
    repo_root: []const u8,
    argv: []const []const u8,
    input: []const u8,
) !CaptureResult {
    var full_argv: std.ArrayListUnmanaged([]const u8) = .empty;
    defer full_argv.deinit(allocator);

    try full_argv.append(allocator, "git");
    try full_argv.appendSlice(allocator, argv);

    var child = try std.process.spawn(io, .{
        .argv = full_argv.items,
        .cwd = .{ .path = repo_root },
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
        .create_no_window = true,
    });
    defer child.kill(io);

    const stdin = child.stdin.?;
    child.stdin = null;
    const writer = std.Thread.spawn(.{}, writeInput, .{ io, stdin, input }) catch |err| {
        stdin.close(io);
        return err;
    };
    defer writer.join();

    var buffer: std.Io.File.MultiReader.Buffer(2) = undefined;
    var reader: std.Io.File.MultiReader = undefined;
    reader.init(allocator, io, buffer.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer reader.deinit();

    while (reader.fill(4096, .none)) |_| {} else |err| switch (err) {
        error.EndOfStream => {},
        else => |e| return e,
    }
    try reader.checkAnyError();

    const term = try child.wait(io);

    const stdout = try reader.toOwnedSlice(0);
    errdefer allocator.free(stdout);

    return .{
        .stdout = stdout,
        .stderr = try reader.toOwnedSlice(1),
        .term = term,
    };
}

fn writeInput(io: std.Io, stdin: std.Io.File, input: []const u8) void {
    defer stdin.close(io);
    // A child that exits early closes the pipe; its exit status reports why.
    stdin.writeStreamingAll(io, input) catch {};
}

pub const CaptureResult = struct {
    stdout: []const u8,
    stderr: []const u8,
    term: @FieldType(std.process.RunResult, "term"),

    pub fn deinit(self: CaptureResult, allocator: std.mem.Allocator) void {
        allocator.free(self.stdout);
        allocator.free(self.stderr);
    }

    pub fn ok(self: CaptureResult) bool {
        return self.term == .exited and self.term.exited == 0;
    }
};

pub fn currentBranch(io: std.Io, allocator: std.mem.Allocator, repo_root: []const u8) !?[]const u8 {
    const result = try gitRun(io, allocator, repo_root, &.{ "rev-parse", "--abbrev-ref", "HEAD" });
    defer result.deinit(allocator);

    if (!result.ok()) return null;

    const name = std.mem.trim(u8, result.stdout, " \n\r\t");
    if (name.len == 0 or std.mem.eql(u8, name, "HEAD")) return null;

    return try allocator.dupe(u8, name);
}

pub fn createBackup(io: std.Io, allocator: std.mem.Allocator, repo_root: []const u8) !?Backup {
    const created = try gitRun(io, allocator, repo_root, &.{ "stash", "create", "neostaged automatic backup" });
    defer created.deinit(allocator);

    const hash = std.mem.trim(u8, created.stdout, " \n\r\t");
    if (!created.ok() or hash.len == 0) return null;

    const owned_hash = try allocator.dupe(u8, hash);
    errdefer allocator.free(owned_hash);

    const stored = try gitRun(io, allocator, repo_root, &.{ "update-ref", backup_ref, owned_hash });
    defer stored.deinit(allocator);

    if (!stored.ok()) return error.BackupStoreFailed;

    return .{ .hash = owned_hash };
}

pub const Backup = struct {
    hash: []const u8,

    pub fn deinit(self: Backup, allocator: std.mem.Allocator) void {
        allocator.free(self.hash);
    }
};

pub fn applyBackup(io: std.Io, allocator: std.mem.Allocator, repo_root: []const u8) !void {
    var result = try gitRun(io, allocator, repo_root, &.{ "stash", "apply", "--index", backup_ref });
    defer result.deinit(allocator);

    if (!result.ok()) {
        result.deinit(allocator);
        result = try gitRun(io, allocator, repo_root, &.{ "stash", "apply", backup_ref });
    }

    if (!result.ok()) return error.BackupApplyFailed;
}

pub fn dropBackup(io: std.Io, allocator: std.mem.Allocator, repo_root: []const u8) void {
    const dropped = gitRun(io, allocator, repo_root, &.{ "update-ref", "-d", backup_ref }) catch return;
    dropped.deinit(allocator);
}

pub fn detectPartiallyStaged(
    io: std.Io,
    allocator: std.mem.Allocator,
    repo_root: []const u8,
    staged_files: [][]const u8,
) ![][]const u8 {
    const unstaged = try gitRun(io, allocator, repo_root, &.{ "diff", "--name-only", "-z" });
    defer unstaged.deinit(allocator);

    if (!unstaged.ok()) return error.DetectPartialFailed;

    var modified = std.StringHashMapUnmanaged(void).empty;
    defer modified.deinit(allocator);

    var entries = std.mem.splitScalar(u8, unstaged.stdout, 0);
    while (entries.next()) |entry| {
        if (entry.len == 0) continue;
        try modified.put(allocator, entry, {});
    }

    var partial: std.ArrayListUnmanaged([]const u8) = .empty;
    errdefer {
        for (partial.items) |file| allocator.free(file);
        partial.deinit(allocator);
    }

    for (staged_files) |file| {
        if (modified.contains(file)) {
            try partial.append(allocator, try allocator.dupe(u8, file));
        }
    }

    return try partial.toOwnedSlice(allocator);
}

pub const HiddenPartial = struct {
    path: []const u8,
    base_blob: []const u8,
    theirs_blob: []const u8,

    pub fn deinit(self: HiddenPartial, allocator: std.mem.Allocator) void {
        allocator.free(self.path);
        allocator.free(self.base_blob);
        allocator.free(self.theirs_blob);
    }
};

pub fn snapshotPartiallyStaged(
    io: std.Io,
    allocator: std.mem.Allocator,
    repo_root: []const u8,
    partial_files: [][]const u8,
) ![]HiddenPartial {
    var hidden: std.ArrayListUnmanaged(HiddenPartial) = .empty;
    errdefer {
        for (hidden.items) |item| item.deinit(allocator);
        hidden.deinit(allocator);
    }

    var rest = partial_files;
    while (rest.len > 0) {
        const batch = rest[0..@min(rest.len, partial_batch_size)];
        rest = rest[batch.len..];
        try snapshotBatch(io, allocator, repo_root, batch, &hidden);
    }

    return try hidden.toOwnedSlice(allocator);
}

/// Files handled per git process. Keeps argv well below the OS limit and bounds
/// how many blobs are held in memory while restoring.
const partial_batch_size = 100;

fn snapshotBatch(
    io: std.Io,
    allocator: std.mem.Allocator,
    repo_root: []const u8,
    files: [][]const u8,
    hidden: *std.ArrayListUnmanaged(HiddenPartial),
) !void {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var hash_argv: std.ArrayListUnmanaged([]const u8) = .empty;
    try hash_argv.appendSlice(arena, &.{ "hash-object", "-w", "--" });
    try hash_argv.appendSlice(arena, files);

    var parse_argv: std.ArrayListUnmanaged([]const u8) = .empty;
    try parse_argv.append(arena, "rev-parse");
    for (files) |file| try parse_argv.append(arena, try std.fmt.allocPrint(arena, ":{s}", .{file}));

    const theirs = try gitRun(io, arena, repo_root, hash_argv.items);
    const base = try gitRun(io, arena, repo_root, parse_argv.items);
    if (!theirs.ok() or !base.ok()) return error.SnapshotFailed;

    // Both commands print one object id per argument, in argument order.
    var theirs_oids = std.mem.tokenizeAny(u8, theirs.stdout, "\r\n");
    var base_oids = std.mem.tokenizeAny(u8, base.stdout, "\r\n");

    for (files) |file| {
        const theirs_oid = try allocator.dupe(u8, theirs_oids.next() orelse return error.SnapshotFailed);
        errdefer allocator.free(theirs_oid);

        const base_oid = try allocator.dupe(u8, base_oids.next() orelse return error.SnapshotFailed);
        errdefer allocator.free(base_oid);

        const path = try allocator.dupe(u8, file);
        errdefer allocator.free(path);

        try hidden.append(allocator, .{
            .path = path,
            .base_blob = base_oid,
            .theirs_blob = theirs_oid,
        });
    }

    if (theirs_oids.next() != null or base_oids.next() != null) return error.SnapshotFailed;
}

/// Stages the worktree state of `files`, including deletions. `git add` matches
/// every pathspec against every index entry, which is quadratic for large
/// commits, and treats names such as `[id].ts` as globs. `update-index` looks
/// each path up directly and literally.
pub fn stageFiles(
    io: std.Io,
    allocator: std.mem.Allocator,
    repo_root: []const u8,
    files: [][]const u8,
) !CaptureResult {
    var input: std.ArrayListUnmanaged(u8) = .empty;
    defer input.deinit(allocator);

    for (files) |file| {
        try input.appendSlice(allocator, file);
        try input.append(allocator, 0);
    }

    return gitRunInput(io, allocator, repo_root, &.{
        "update-index",
        "--add",
        "--remove",
        "--ignore-skip-worktree-entries",
        "-z",
        "--stdin",
    }, input.items);
}

pub fn discardWorktreeChanges(
    io: std.Io,
    allocator: std.mem.Allocator,
    repo_root: []const u8,
    files: [][]const u8,
) !void {
    var argv: std.ArrayListUnmanaged([]const u8) = .empty;
    defer argv.deinit(allocator);

    try argv.appendSlice(allocator, &.{ "checkout", "--" });
    try argv.appendSlice(allocator, files);

    const result = try gitRun(io, allocator, repo_root, argv.items);
    defer result.deinit(allocator);

    if (!result.ok()) return error.CheckoutFailed;
}

pub fn restoreHiddenPartials(
    io: std.Io,
    allocator: std.mem.Allocator,
    repo_root: []const u8,
    hidden: []HiddenPartial,
) !bool {
    var rest = hidden;
    while (rest.len > 0) {
        const batch = rest[0..@min(rest.len, partial_batch_size)];
        rest = rest[batch.len..];

        var blobs = try readBlobs(io, allocator, repo_root, batch);
        defer blobs.deinit(allocator);

        for (batch) |item| {
            const base_bytes = try blobs.next(item.base_blob);
            const theirs_bytes = try blobs.next(item.theirs_blob);
            mergeOne(io, allocator, repo_root, item.path, base_bytes, theirs_bytes) catch |err| switch (err) {
                error.MergeConflict => return false,
                else => return err,
            };
        }
    }
    return true;
}

fn mergeOne(
    io: std.Io,
    allocator: std.mem.Allocator,
    repo_root: []const u8,
    path: []const u8,
    base_bytes: []const u8,
    theirs_bytes: []const u8,
) !void {
    const abs_file = try std.fs.path.join(allocator, &.{ repo_root, path });
    defer allocator.free(abs_file);

    const ours_bytes = std.Io.Dir.cwd().readFileAlloc(io, abs_file, allocator, .limited(64 * 1024 * 1024)) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer allocator.free(ours_bytes);

    if (std.mem.eql(u8, ours_bytes, base_bytes)) {
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = abs_file, .data = theirs_bytes });
        return;
    }

    if (std.mem.eql(u8, ours_bytes, theirs_bytes)) {
        return;
    }

    const tmp_ours = try std.fmt.allocPrint(allocator, "{s}.neostaged-ours", .{abs_file});
    defer allocator.free(tmp_ours);
    const tmp_base = try std.fmt.allocPrint(allocator, "{s}.neostaged-base", .{abs_file});
    defer allocator.free(tmp_base);
    const tmp_theirs = try std.fmt.allocPrint(allocator, "{s}.neostaged-theirs", .{abs_file});
    defer allocator.free(tmp_theirs);

    defer {
        std.Io.Dir.cwd().deleteFile(io, tmp_ours) catch {};
        std.Io.Dir.cwd().deleteFile(io, tmp_base) catch {};
        std.Io.Dir.cwd().deleteFile(io, tmp_theirs) catch {};
    }

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_ours, .data = ours_bytes });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_base, .data = base_bytes });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_theirs, .data = theirs_bytes });

    const merge = try gitRun(io, allocator, repo_root, &.{
        "merge-file",
        "-L",
        "current",
        "-L",
        "staged",
        "-L",
        "unstaged",
        "--",
        tmp_ours,
        tmp_base,
        tmp_theirs,
    });
    defer merge.deinit(allocator);

    if (merge.term != .exited or merge.term.exited != 0) return error.MergeConflict;

    const merged_bytes = try std.Io.Dir.cwd().readFileAlloc(io, tmp_ours, allocator, .limited(64 * 1024 * 1024));
    defer allocator.free(merged_bytes);

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = abs_file, .data = merged_bytes });
}

/// Sequential reader over `git cat-file --batch` output, where each object is
/// `<oid> <type> <size>\n<contents>\n`.
const BlobReader = struct {
    output: CaptureResult,
    pos: usize = 0,

    fn deinit(self: *BlobReader, allocator: std.mem.Allocator) void {
        self.output.deinit(allocator);
    }

    fn next(self: *BlobReader, oid: []const u8) ![]const u8 {
        const rest = self.output.stdout[self.pos..];
        const header_end = std.mem.indexOfScalar(u8, rest, '\n') orelse return error.CatFileFailed;

        var fields = std.mem.splitScalar(u8, rest[0..header_end], ' ');
        if (!std.mem.eql(u8, fields.first(), oid)) return error.CatFileFailed;
        if (!std.mem.eql(u8, fields.next() orelse "", "blob")) return error.CatFileFailed;
        const size = std.fmt.parseInt(usize, fields.next() orelse "", 10) catch return error.CatFileFailed;

        const contents = rest[header_end + 1 ..];
        if (size >= contents.len) return error.CatFileFailed;
        self.pos += header_end + 1 + size + 1;
        return contents[0..size];
    }
};

fn readBlobs(
    io: std.Io,
    allocator: std.mem.Allocator,
    repo_root: []const u8,
    items: []HiddenPartial,
) !BlobReader {
    var input: std.ArrayListUnmanaged(u8) = .empty;
    defer input.deinit(allocator);

    for (items) |item| {
        for ([_][]const u8{ item.base_blob, item.theirs_blob }) |oid| {
            try input.appendSlice(allocator, oid);
            try input.append(allocator, '\n');
        }
    }

    const result = try gitRunInput(io, allocator, repo_root, &.{ "cat-file", "--batch" }, input.items);
    if (!result.ok()) {
        result.deinit(allocator);
        return error.CatFileFailed;
    }

    return .{ .output = result };
}

pub fn indexIsEmptyAgainstHead(
    io: std.Io,
    allocator: std.mem.Allocator,
    repo_root: []const u8,
) !bool {
    const result = try gitRun(io, allocator, repo_root, &.{ "diff", "--cached", "--quiet", "HEAD" });
    defer result.deinit(allocator);

    if (result.term != .exited) return error.DiffFailed;

    return switch (result.term.exited) {
        0 => true,
        1 => false,
        else => error.DiffFailed,
    };
}
