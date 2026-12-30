const std = @import("std");

const taskenv = @import("env.zig");
const pipeline = @import("pipeline.zig");

const napi_env = ?*opaque {};
const napi_value = ?*opaque {};
const napi_callback_info = ?*opaque {};
const napi_deferred = ?*opaque {};
const napi_async_work = ?*opaque {};

const napi_valuetype = enum(c_int) {
    undefined = 0,
    null = 1,
    boolean = 2,
    number = 3,
    string = 4,
    symbol = 5,
    object = 6,
    function = 7,
    external = 8,
    bigint = 9,
};

extern fn napi_create_function(
    env: napi_env,
    name: [*c]const u8,
    length: usize,
    cb: *const fn (napi_env, napi_callback_info) callconv(.c) napi_value,
    data: ?*anyopaque,
    result: *napi_value,
) c_int;

extern fn napi_get_cb_info(
    env: napi_env,
    info: napi_callback_info,
    argc: *usize,
    argv: [*]napi_value,
    this_arg: ?*napi_value,
    data: ?*?*anyopaque,
) c_int;

extern fn napi_get_named_property(
    env: napi_env,
    object: napi_value,
    name: [*c]const u8,
    result: *napi_value,
) c_int;

extern fn napi_typeof(
    env: napi_env,
    value: napi_value,
    result: *napi_valuetype,
) c_int;

extern fn napi_get_value_bool(
    env: napi_env,
    value: napi_value,
    result: *bool,
) c_int;

extern fn napi_get_value_string_utf8(
    env: napi_env,
    value: napi_value,
    buf: ?[*]u8,
    bufsize: usize,
    result: *usize,
) c_int;

extern fn napi_create_string_utf8(
    env: napi_env,
    str: [*c]const u8,
    length: usize,
    result: *napi_value,
) c_int;

extern fn napi_create_promise(
    env: napi_env,
    deferred: *napi_deferred,
    promise: *napi_value,
) c_int;

extern fn napi_resolve_deferred(
    env: napi_env,
    deferred: napi_deferred,
    resolution: napi_value,
) c_int;

extern fn napi_reject_deferred(
    env: napi_env,
    deferred: napi_deferred,
    rejection: napi_value,
) c_int;

extern fn napi_create_error(
    env: napi_env,
    code: napi_value,
    msg: napi_value,
    result: *napi_value,
) c_int;

extern fn napi_create_async_work(
    env: napi_env,
    async_resource: napi_value,
    async_resource_name: napi_value,
    execute: *const fn (napi_env, ?*anyopaque) callconv(.c) void,
    complete: *const fn (napi_env, c_int, ?*anyopaque) callconv(.c) void,
    data: ?*anyopaque,
    result: *napi_async_work,
) c_int;

extern fn napi_queue_async_work(env: napi_env, work: napi_async_work) c_int;
extern fn napi_delete_async_work(env: napi_env, work: napi_async_work) c_int;

extern fn napi_get_undefined(
    env: napi_env,
    result: *napi_value,
) c_int;

extern fn napi_get_boolean(
    env: napi_env,
    value: bool,
    result: *napi_value,
) c_int;

extern fn napi_throw_error(
    env: napi_env,
    code: [*c]const u8,
    msg: [*c]const u8,
) c_int;

extern fn napi_set_named_property(
    env: napi_env,
    object: napi_value,
    name: [*c]const u8,
    value: napi_value,
) c_int;

/// Options read from the JS object. All strings are owned and freed by `deinit`.
const Options = struct {
    cwd: []const u8,
    config: ?[]const u8,
    list: bool,
    color: bool,
    stash: bool,
    revert: bool,
    allow_empty: bool,

    fn deinit(self: Options) void {
        const allocator = std.heap.smp_allocator;
        allocator.free(self.cwd);
        if (self.config) |config| allocator.free(config);
    }
};

fn parseOptions(env: napi_env, info: napi_callback_info) !Options {
    var argc: usize = 1;
    var argv: [1]napi_value = .{null};

    if (napi_get_cb_info(env, info, &argc, &argv, null, null) != 0) {
        return error.InvalidArguments;
    }

    if (argc < 1 or argv[0] == null) {
        return error.MissingOptions;
    }

    const allocator = std.heap.smp_allocator;

    const cwd = try getOptionalString(env, argv[0], "cwd") orelse try allocator.dupe(u8, ".");
    errdefer allocator.free(cwd);

    var config = try getOptionalString(env, argv[0], "config");
    errdefer if (config) |value| allocator.free(value);
    if (config) |value| {
        if (value.len == 0) {
            allocator.free(value);
            config = null;
        }
    }

    return .{
        .cwd = cwd,
        .config = config,
        .list = try getOptionalBool(env, argv[0], "list") orelse false,
        .color = try getOptionalBool(env, argv[0], "color") orelse false,
        .stash = try getOptionalBool(env, argv[0], "stash") orelse true,
        .revert = try getOptionalBool(env, argv[0], "revert") orelse true,
        .allow_empty = try getOptionalBool(env, argv[0], "allow_empty") orelse false,
    };
}

/// Runs the pipeline. Safe to call from any thread (does not touch N-API).
fn execute(options: Options) bool {
    const allocator = std.heap.smp_allocator;

    var threaded_io = std.Io.Threaded.init(allocator, .{ .environ = taskenv.processEnviron() });
    defer threaded_io.deinit();

    pipeline.run(threaded_io.io(), allocator, .{
        .cwd = options.cwd,
        .config = options.config,
        .list = options.list,
        .color = options.color,
        .stash = options.stash,
        .revert = options.revert,
        .allow_empty = options.allow_empty,
    }) catch |err| {
        pipeline.dbgErrName(@errorName(err));
        return false;
    };

    return true;
}

fn throwError(env: napi_env, err: anyerror) void {
    const allocator = std.heap.smp_allocator;
    const msg = std.fmt.allocPrintSentinel(allocator, "neostaged failed: {s}", .{@errorName(err)}, 0) catch {
        _ = napi_throw_error(env, null, "neostaged failed");
        return;
    };
    defer allocator.free(msg);
    _ = napi_throw_error(env, null, msg.ptr);
}

fn boolValue(env: napi_env, value: bool) napi_value {
    var result: napi_value = null;
    _ = napi_get_boolean(env, value, &result);
    return result;
}

const AsyncWork = struct {
    options: Options,
    deferred: napi_deferred = null,
    work: napi_async_work = null,
    ok: bool = false,
};

fn executeAsync(_: napi_env, data: ?*anyopaque) callconv(.c) void {
    const work: *AsyncWork = @ptrCast(@alignCast(data));
    work.ok = execute(work.options);
}

fn completeAsync(env: napi_env, _: c_int, data: ?*anyopaque) callconv(.c) void {
    const work: *AsyncWork = @ptrCast(@alignCast(data));
    defer {
        _ = napi_delete_async_work(env, work.work);
        work.options.deinit();
        std.heap.smp_allocator.destroy(work);
    }

    _ = napi_resolve_deferred(env, work.deferred, boolValue(env, work.ok));
}

/// `runAsync(options): Promise<boolean>` - runs the pipeline on the libuv thread pool.
fn runAsync(env: napi_env, info: napi_callback_info) callconv(.c) napi_value {
    const allocator = std.heap.smp_allocator;

    const options = parseOptions(env, info) catch |err| {
        pipeline.dbgErrName(@errorName(err));
        throwError(env, err);
        return null;
    };

    const work = allocator.create(AsyncWork) catch {
        options.deinit();
        _ = napi_throw_error(env, null, "neostaged failed: OutOfMemory");
        return null;
    };
    work.* = .{ .options = options };

    var promise: napi_value = null;
    var name: napi_value = null;
    _ = napi_create_string_utf8(env, "neostaged", 9, &name);

    if (napi_create_promise(env, &work.deferred, &promise) != 0 or
        napi_create_async_work(env, null, name, executeAsync, completeAsync, work, &work.work) != 0 or
        napi_queue_async_work(env, work.work) != 0)
    {
        options.deinit();
        allocator.destroy(work);
        _ = napi_throw_error(env, null, "neostaged failed: AsyncWork");
        return null;
    }

    return promise;
}

fn getOptionalBool(env: napi_env, object: napi_value, name: [*c]const u8) !?bool {
    var value: napi_value = null;
    if (napi_get_named_property(env, object, name, &value) != 0) return null;

    var value_type: napi_valuetype = undefined;
    if (napi_typeof(env, value, &value_type) != 0) return null;

    if (value_type == .undefined or value_type == .null) return null;
    if (value_type != .boolean) return error.InvalidOptionType;

    var out: bool = false;
    if (napi_get_value_bool(env, value, &out) != 0) return error.InvalidOptionType;
    return out;
}

fn getOptionalString(env: napi_env, object: napi_value, name: [*c]const u8) !?[]const u8 {
    var value: napi_value = null;
    if (napi_get_named_property(env, object, name, &value) != 0) return null;

    var value_type: napi_valuetype = undefined;
    if (napi_typeof(env, value, &value_type) != 0) return null;

    if (value_type == .undefined or value_type == .null) return null;
    if (value_type != .string) return error.InvalidOptionType;

    var len: usize = 0;
    if (napi_get_value_string_utf8(env, value, null, 0, &len) != 0) {
        return error.InvalidOptionType;
    }

    if (len == 0) {
        return try std.heap.smp_allocator.dupe(u8, "");
    }

    const buf = try std.heap.smp_allocator.alloc(u8, len + 1);
    defer std.heap.smp_allocator.free(buf);

    var written: usize = 0;
    if (napi_get_value_string_utf8(env, value, buf.ptr, buf.len, &written) != 0) {
        return error.InvalidOptionType;
    }

    return try std.heap.smp_allocator.dupe(u8, buf[0..written]);
}

fn register(env: napi_env, exports: napi_value, name: [*c]const u8, cb: *const fn (napi_env, napi_callback_info) callconv(.c) napi_value) void {
    var fn_value: napi_value = null;
    _ = napi_create_function(env, name, std.mem.len(name), cb, null, &fn_value);
    _ = napi_set_named_property(env, exports, name, fn_value);
}

export fn napi_register_module_v1(
    env: napi_env,
    exports: napi_value,
) callconv(.c) napi_value {
    register(env, exports, "runAsync", runAsync);
    return exports;
}
