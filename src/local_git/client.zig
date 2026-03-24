const std = @import("std");

pub const CheckoutResult = struct {
    path: []const u8,
    reused_existing: bool,

    pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
        allocator.free(self.path);
    }
};

pub const LocalGitClient = struct {
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) @This() {
        return .{ .allocator = allocator };
    }

    pub fn ensurePRWorktree(self: *@This(), pr_number: u32) !CheckoutResult {
        const repo_root = try self.findRepoRoot();
        defer self.allocator.free(repo_root);

        const worktree_path = try self.buildWorktreePath(repo_root, pr_number);
        errdefer self.allocator.free(worktree_path);

        const ref_name = try std.fmt.allocPrint(self.allocator, "refs/ghretty/pr/{}", .{pr_number});
        defer self.allocator.free(ref_name);

        const pr_refspec = try std.fmt.allocPrint(
            self.allocator,
            "refs/pull/{}/head:{s}",
            .{ pr_number, ref_name },
        );
        defer self.allocator.free(pr_refspec);

        const remote_name = try self.findRemoteName();
        defer self.allocator.free(remote_name);

        try self.runGitCommand(repo_root, &.{ "fetch", remote_name, pr_refspec });

        if (try self.pathExists(worktree_path)) {
            return .{
                .path = worktree_path,
                .reused_existing = true,
            };
        }

        const parent_dir = std.fs.path.dirname(worktree_path) orelse return error.InvalidWorktreePath;
        try ensureAbsolutePath(parent_dir);

        try self.runGitCommand(repo_root, &.{ "worktree", "add", worktree_path, ref_name });

        return .{
            .path = worktree_path,
            .reused_existing = false,
        };
    }

    pub fn findExistingPRWorktree(self: *@This(), pr_number: u32) !?[]const u8 {
        const repo_root = try self.findRepoRoot();
        defer self.allocator.free(repo_root);

        const worktree_path = try self.buildWorktreePath(repo_root, pr_number);
        errdefer self.allocator.free(worktree_path);

        if (try self.pathExists(worktree_path)) {
            return worktree_path;
        }

        self.allocator.free(worktree_path);
        return null;
    }

    pub fn diffWorktree(self: *@This(), worktree_path: []const u8) ![]const u8 {
        return self.runGitCommandAlloc(worktree_path, &.{ "diff", "--no-ext-diff", "--src-prefix=a/", "--dst-prefix=b/" });
    }

    fn findRepoRoot(self: *@This()) ![]const u8 {
        const output = try self.runGitCommandAlloc(null, &.{ "rev-parse", "--show-toplevel" });
        return trimOwned(self.allocator, output);
    }

    fn findRemoteName(self: *@This()) ![]const u8 {
        const output = try self.runGitCommandAlloc(null, &.{ "remote" });
        defer self.allocator.free(output);

        var lines = std.mem.splitScalar(u8, output, '\n');
        while (lines.next()) |line| {
            const trimmed = std.mem.trim(u8, line, " \r\t");
            if (trimmed.len == 0) continue;
            return try self.allocator.dupe(u8, trimmed);
        }

        return error.NoGitRemote;
    }

    fn buildWorktreePath(self: *@This(), repo_root: []const u8, pr_number: u32) ![]const u8 {
        const repo_name = std.fs.path.basename(repo_root);
        const state_root = try self.resolveStateRoot();
        defer self.allocator.free(state_root);

        const repo_dir_name = try sanitizePathComponent(self.allocator, repo_name);
        defer self.allocator.free(repo_dir_name);

        return std.fmt.allocPrint(
            self.allocator,
            "{s}/ghretty/worktrees/{s}/pr-{}",
            .{ state_root, repo_dir_name, pr_number },
        );
    }

    fn resolveStateRoot(self: *@This()) ![]const u8 {
        if (std.process.getEnvVarOwned(self.allocator, "XDG_STATE_HOME")) |state_home| {
            return state_home;
        } else |err| switch (err) {
            error.EnvironmentVariableNotFound => {},
            else => return err,
        }

        const home = try std.process.getEnvVarOwned(self.allocator, "HOME");
        defer self.allocator.free(home);

        return std.fmt.allocPrint(self.allocator, "{s}/.local/state", .{home});
    }

    fn pathExists(self: *@This(), absolute_path: []const u8) !bool {
        _ = self;
        std.fs.accessAbsolute(absolute_path, .{}) catch |err| switch (err) {
            error.FileNotFound => return false,
            else => return err,
        };
        return true;
    }

    fn runGitCommand(self: *@This(), cwd: ?[]const u8, args: []const []const u8) !void {
        const output = try self.runGitCommandAlloc(cwd, args);
        self.allocator.free(output);
    }

    fn runGitCommandAlloc(self: *@This(), cwd: ?[]const u8, args: []const []const u8) ![]const u8 {
        var process = std.process.Child.init(args, self.allocator);

        const argv = try self.allocator.alloc([]const u8, args.len + 1);
        defer self.allocator.free(argv);
        argv[0] = "git";
        @memcpy(argv[1..], args);
        process.argv = argv;
        process.cwd = cwd;
        process.stdin_behavior = .Pipe;
        process.stdout_behavior = .Pipe;
        process.stderr_behavior = .Pipe;

        var env = try std.process.getEnvMap(self.allocator);
        defer env.deinit();
        try env.put("GIT_PAGER", "cat");
        try env.put("PAGER", "cat");
        try env.put("TERM", "dumb");
        process.env_map = &env;

        try process.spawn();

        const stdout = try process.stdout.?.readToEndAlloc(
            self.allocator,
            std.math.maxInt(usize),
        );

        const stderr = try process.stderr.?.readToEndAlloc(
            self.allocator,
            std.math.maxInt(usize),
        );
        defer self.allocator.free(stderr);

        const term = try process.wait();
        switch (term) {
            .Exited => |code| {
                if (code != 0) {
                    std.debug.print("git command failed with code {}: {s}\n", .{ code, stderr });
                    self.allocator.free(stdout);
                    return error.GitCommandFailed;
                }
            },
            else => {
                std.debug.print("git command terminated unexpectedly: {s}\n", .{stderr});
                self.allocator.free(stdout);
                return error.GitCommandFailed;
            },
        }

        return stdout;
    }
};

fn trimOwned(allocator: std.mem.Allocator, input: []const u8) ![]const u8 {
    defer allocator.free(input);
    return allocator.dupe(u8, std.mem.trimRight(u8, input, "\r\n"));
}

fn sanitizePathComponent(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    var buf = try allocator.alloc(u8, input.len);

    for (input, 0..) |ch, idx| {
        buf[idx] = switch (ch) {
            '/', '\\', ':', ' ', '\t' => '_',
            else => ch,
        };
    }

    return buf;
}

fn ensureAbsolutePath(path: []const u8) !void {
    var iter = std.mem.splitScalar(u8, path, std.fs.path.sep);
    var current = std.ArrayList(u8){};
    defer current.deinit(std.heap.page_allocator);

    if (std.fs.path.isAbsolute(path)) {
        try current.append(std.heap.page_allocator, std.fs.path.sep);
    }

    while (iter.next()) |part| {
        if (part.len == 0) continue;

        if (current.items.len > 1 or (current.items.len == 1 and current.items[0] != std.fs.path.sep)) {
            try current.append(std.heap.page_allocator, std.fs.path.sep);
        }

        try current.appendSlice(std.heap.page_allocator, part);
        std.fs.makeDirAbsolute(current.items) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
    }
}
