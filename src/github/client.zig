const std = @import("std");
const PR = @import("../models/pr.zig").PR;
const PRDetails = @import("../models/pr.zig").PRDetails;
const PRState = @import("../models/pr.zig").PRState;
const FileChange = @import("../models/pr.zig").FileChange;
const PRReviewAction = @import("../models/pr.zig").PRReviewAction;
const PRMergeAction = @import("../models/pr.zig").PRMergeAction;
const OverviewEvent = @import("../models/pr.zig").OverviewEvent;
const OverviewComment = @import("../models/pr.zig").OverviewComment;
const ReviewEvent = @import("../models/pr.zig").ReviewEvent;
const ReviewEventState = @import("../models/pr.zig").ReviewEventState;
const ReviewThread = @import("../models/pr.zig").ReviewThread;
const ReviewThreadStatus = @import("../models/pr.zig").ReviewThreadStatus;
const ReviewThreadComment = @import("../models/pr.zig").ReviewThreadComment;
const ThreadContextLine = @import("../models/pr.zig").ThreadContextLine;
const ThreadContextLineKind = @import("../models/pr.zig").ThreadContextLineKind;
const ThreadContextMode = @import("../models/pr.zig").ThreadContextMode;
const git = @import("../models/git.zig");

pub const GitHubClient = struct {
    const RepoSlug = struct {
        owner: []const u8,
        name: []const u8,
    };

    const ReviewMetadata = struct {
        state: ReviewEventState,
        author: []const u8,
        body: []const u8,
        timestamp: ?[]const u8,
    };

    const RawReviewComment = struct {
        id: u64,
        in_reply_to_id: ?u64,
        review_id: ?u64,
        author: []const u8,
        body: []const u8,
        timestamp: ?[]const u8,
        path: []const u8,
        line: ?u32,
        start_line: ?u32,
        diff_hunk: ?[]const u8,

        fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
            allocator.free(self.author);
            allocator.free(self.body);
            allocator.free(self.path);
            if (self.timestamp) |timestamp| allocator.free(timestamp);
            if (self.diff_hunk) |diff_hunk| allocator.free(diff_hunk);
        }
    };

    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) @This() {
        return @This(){
            .allocator = allocator,
        };
    }

    pub fn fetchPRs(self: *@This()) !std.ArrayList(PR) {
        const result = try self.runGhCommand(&.{ "pr", "list", "--json", "number,title,author,state,isDraft,reviewRequests" });
        defer self.allocator.free(result);

        return try self.parsePRList(result);
    }

    pub fn fetchPRDetails(self: *@This(), pr_number: u32) !PRDetails {
        const pr_str = try std.fmt.allocPrint(self.allocator, "{}", .{pr_number});
        defer self.allocator.free(pr_str);

        const repo = try self.resolveRepoSlug();
        defer {
            self.allocator.free(repo.owner);
            self.allocator.free(repo.name);
        }

        const pr_result = try self.runGhCommand(&.{ "pr", "view", pr_str, "--json", "title,author,state,isDraft,body,files,number,reviewRequests" });
        defer self.allocator.free(pr_result);

        const comments_endpoint = try std.fmt.allocPrint(
            self.allocator,
            "repos/{s}/{s}/issues/{}/comments?per_page=100",
            .{ repo.owner, repo.name, pr_number },
        );
        defer self.allocator.free(comments_endpoint);
        const comments_result = try self.runGhCommand(&.{ "api", comments_endpoint });
        defer self.allocator.free(comments_result);

        const reviews_endpoint = try std.fmt.allocPrint(
            self.allocator,
            "repos/{s}/{s}/pulls/{}/reviews?per_page=100",
            .{ repo.owner, repo.name, pr_number },
        );
        defer self.allocator.free(reviews_endpoint);
        const reviews_result = try self.runGhCommand(&.{ "api", reviews_endpoint });
        defer self.allocator.free(reviews_result);

        const review_comments_endpoint = try std.fmt.allocPrint(
            self.allocator,
            "repos/{s}/{s}/pulls/{}/comments?per_page=100",
            .{ repo.owner, repo.name, pr_number },
        );
        defer self.allocator.free(review_comments_endpoint);
        const review_comments_result = try self.runGhCommand(&.{ "api", review_comments_endpoint });
        defer self.allocator.free(review_comments_result);

        return try self.parsePRDetails(pr_result, comments_result, reviews_result, review_comments_result);
    }

    pub fn fetchPRDiff(self: *@This(), pr: PR) !std.ArrayList(git.FileDiff) {
        const pr_str = try std.fmt.allocPrint(self.allocator, "{}", .{pr.number});
        defer self.allocator.free(pr_str);

        const raw_diff = try self.runGhCommand(&.{ "pr", "diff", pr_str }); //, "--patch" });
        defer self.allocator.free(raw_diff);

        return try self.parsePRDiff(raw_diff);
    }

    pub fn submitPRReview(
        self: *@This(),
        pr_number: u32,
        action: PRReviewAction,
        body: ?[]const u8,
    ) !void {
        const pr_str = try std.fmt.allocPrint(self.allocator, "{}", .{pr_number});
        defer self.allocator.free(pr_str);

        switch (action) {
            .approve => {
                if (body) |review_body| {
                    const result = try self.runGhCommand(&.{ "pr", "review", pr_str, "--approve", "--body", review_body });
                    defer self.allocator.free(result);
                } else {
                    const result = try self.runGhCommand(&.{ "pr", "review", pr_str, "--approve" });
                    defer self.allocator.free(result);
                }
            },
            .request_changes => {
                if (body) |review_body| {
                    const result = try self.runGhCommand(&.{ "pr", "review", pr_str, "--request-changes", "--body", review_body });
                    defer self.allocator.free(result);
                } else {
                    const result = try self.runGhCommand(&.{ "pr", "review", pr_str, "--request-changes" });
                    defer self.allocator.free(result);
                }
            },
            .comment => {
                const review_body = body orelse return error.MissingReviewBody;
                const result = try self.runGhCommand(&.{ "pr", "review", pr_str, "--comment", "--body", review_body });
                defer self.allocator.free(result);
            },
        }
    }

    pub fn submitPRMergeAction(
        self: *@This(),
        pr_number: u32,
        action: PRMergeAction,
        message: ?[]const u8,
    ) !void {
        const pr_str = try std.fmt.allocPrint(self.allocator, "{}", .{pr_number});
        defer self.allocator.free(pr_str);

        switch (action) {
            .merge_commit => {
                if (message) |subject| {
                    const result = try self.runGhCommand(&.{ "pr", "merge", pr_str, "--merge", "--subject", subject });
                    defer self.allocator.free(result);
                } else {
                    const result = try self.runGhCommand(&.{ "pr", "merge", pr_str, "--merge" });
                    defer self.allocator.free(result);
                }
            },
            .squash => {
                if (message) |subject| {
                    const result = try self.runGhCommand(&.{ "pr", "merge", pr_str, "--squash", "--subject", subject });
                    defer self.allocator.free(result);
                } else {
                    const result = try self.runGhCommand(&.{ "pr", "merge", pr_str, "--squash" });
                    defer self.allocator.free(result);
                }
            },
            .rebase => {
                const result = try self.runGhCommand(&.{ "pr", "merge", pr_str, "--rebase" });
                defer self.allocator.free(result);
            },
            .close => {
                if (message) |comment| {
                    const result = try self.runGhCommand(&.{ "pr", "close", pr_str, "--comment", comment });
                    defer self.allocator.free(result);
                } else {
                    const result = try self.runGhCommand(&.{ "pr", "close", pr_str });
                    defer self.allocator.free(result);
                }
            },
        }
    }

    fn resolveRepoSlug(self: *@This()) !RepoSlug {
        const remote = try self.runProcess("git", &.{ "remote", "get-url", "origin" });
        defer self.allocator.free(remote);

        const trimmed = std.mem.trim(u8, remote, " \t\r\n");
        if (trimmed.len == 0) return error.MissingField;

        var path: []const u8 = trimmed;
        if (std.mem.startsWith(u8, path, "git@")) {
            const colon = std.mem.indexOfScalar(u8, path, ':') orelse return error.MissingField;
            path = path[colon + 1 ..];
        } else if (std.mem.indexOf(u8, path, "github.com/")) |idx| {
            path = path[idx + "github.com/".len ..];
        } else {
            return error.MissingField;
        }

        if (std.mem.endsWith(u8, path, ".git")) {
            path = path[0 .. path.len - 4];
        }
        path = std.mem.trim(u8, path, "/");

        const slash = std.mem.indexOfScalar(u8, path, '/') orelse return error.MissingField;
        return .{
            .owner = try self.allocator.dupe(u8, path[0..slash]),
            .name = try self.allocator.dupe(u8, path[slash + 1 ..]),
        };
    }

    fn runProcess(self: *@This(), executable: []const u8, args: []const []const u8) ![]const u8 {
        var process = std.process.Child.init(args, self.allocator);

        const argv = try self.allocator.alloc([]const u8, args.len + 1);
        defer self.allocator.free(argv);
        argv[0] = executable;
        @memcpy(argv[1..], args);
        process.argv = argv;
        process.stdin_behavior = .Ignore;
        process.stdout_behavior = .Pipe;
        process.stderr_behavior = .Pipe;

        try process.spawn();

        const stdout = try process.stdout.?.readToEndAlloc(self.allocator, std.math.maxInt(usize));
        const stderr = try process.stderr.?.readToEndAlloc(self.allocator, std.math.maxInt(usize));
        defer self.allocator.free(stderr);

        const term = try process.wait();
        switch (term) {
            .Exited => |code| {
                if (code != 0) return error.GhCommandFailed;
            },
            else => return error.GhCommandFailed,
        }

        return stdout;
    }

    fn runGhCommand(self: *@This(), args: []const []const u8) ![]const u8 {
        var process = std.process.Child.init(args, self.allocator);

        const argv = try self.allocator.alloc([]const u8, args.len + 1);
        defer self.allocator.free(argv);
        argv[0] = "gh";
        @memcpy(argv[1..], args);
        process.argv = argv;

        process.stdin_behavior = .Pipe;
        process.stdout_behavior = .Pipe;
        process.stderr_behavior = .Pipe;

        var env = try std.process.getEnvMap(self.allocator);
        defer env.deinit();
        try env.put("TERM", "dumb");
        try env.put("GIT_PAGER", "cat");
        try env.put("PAGER", "cat");
        try env.put("GH_PAGER", "cat");
        try env.put("GH_FORCE_TTY", "0");
        try env.put("NO_COLOR", "1");
        try env.put("CLICOLOR", "0");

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
                    std.debug.print("gh command failed with code {}: {s}\n", .{ code, stderr });
                    return error.GhCommandFailed;
                }
            },
            else => {
                std.debug.print("gh command terminated unexpectedly: {s}\n", .{stderr});
                return error.GhCommandFailed;
            },
        }
        return stdout;
    }

    fn parsePRDiff(self: *@This(), raw_diff_str: []const u8) !std.ArrayList(git.FileDiff) {
        var file_diffs = std.ArrayList(git.FileDiff){};
        errdefer {
            for (file_diffs.items) |*file_diff| {
                file_diff.deinit(self.allocator);
            }
            file_diffs.deinit(self.allocator);
        }

        var current_file: ?git.FileDiff = null;
        var current_hunk: ?git.Hunk = null;
        var current_file_lines = std.ArrayList([]const u8){};
        defer current_file_lines.deinit(self.allocator);

        var lines = std.mem.splitScalar(u8, raw_diff_str, '\n');

        while (lines.next()) |raw_line| {
            const line = std.mem.trimRight(u8, raw_line, "\r");

            // Check for file header
            if (std.mem.startsWith(u8, line, "diff --git")) {
                // Save previous file if exists
                if (current_file) |*file| {
                    // Save previous hunk if exists
                    if (current_hunk) |*hunk| {
                        try file.hunks.append(self.allocator, hunk.*);
                        current_hunk = null;
                    }

                    // Determine file operation from collected lines
                    file.operation = git.parseFileOperation(current_file_lines.items);
                    try file_diffs.append(self.allocator, file.*);
                    current_file = null;
                    current_file_lines.clearRetainingCapacity();
                }

                // Extract filename from "diff --git a/path/to/file b/path/to/file"
                if (std.mem.indexOf(u8, line, " b/")) |b_pos| {
                    const file_start = b_pos + 3; // Skip " b/"
                    const file_end = line.len;
                    const file_path = line[file_start..file_end];

                    current_file = git.FileDiff{
                        .file_path = try self.allocator.dupe(u8, file_path),
                        .hunks = std.ArrayList(git.Hunk){},
                    };
                }

                // Add this line to current file lines for operation detection
                try current_file_lines.append(self.allocator, line);
                continue;
            }

            // Add line to current file lines for operation detection
            if (current_file != null) {
                try current_file_lines.append(self.allocator, line);
            }

            // Check for hunk header
            if (std.mem.startsWith(u8, line, "@@")) {
                // Save previous hunk if exists
                if (current_hunk) |*hunk| {
                    if (current_file) |*file| {
                        try file.hunks.append(self.allocator, hunk.*);
                    }
                    current_hunk = null;
                }

                // Start new hunk
                const safe_header = try escapeForDisplay(self.allocator, line);
                current_hunk = git.Hunk{
                    .header = safe_header,
                    .lines = std.ArrayList(git.DiffLine){},
                };
                continue;
            }

            // Handle regular diff lines
            if (current_hunk) |*hunk| {
                const kind = git.classify(line);
                const safe_line = try escapeForDisplay(self.allocator, line);
                try hunk.lines.append(self.allocator, git.DiffLine{
                    .kind = kind,
                    .text = safe_line,
                });
            }
        }

        // Save the last file and hunk
        if (current_hunk) |*hunk| {
            if (current_file) |*file| {
                try file.hunks.append(self.allocator, hunk.*);
            }
        }
        if (current_file) |*file| {
            // Determine operation for the last file
            file.operation = git.parseFileOperation(current_file_lines.items);
            try file_diffs.append(self.allocator, file.*);
        }

        return file_diffs;
    }

    fn escapeForDisplay(
        allocator: std.mem.Allocator,
        input: []const u8,
    ) ![]u8 {
        const hex = comptime "0123456789abcdef";

        // ---------- PASS 1: compute final size ----------
        var out_len: usize = 0;

        for (input) |b| {
            if (b == 0x1b or
                (b < 0x20 and b != '\n' and b != '\t') or
                b == 0x7f)
            {
                out_len += 4; // "\xHH"
            } else {
                out_len += 1;
            }
        }

        // ---------- Allocate exactly once ----------
        var out = try allocator.alloc(u8, out_len);

        // ---------- PASS 2: fill ----------
        var j: usize = 0;

        for (input) |b| {
            if (b == 0x1b or
                (b < 0x20 and b != '\n' and b != '\t') or
                b == 0x7f)
            {
                out[j] = '\\';
                j += 1;
                out[j] = 'x';
                j += 1;
                out[j] = hex[b >> 4];
                j += 1;
                out[j] = hex[b & 0xF];
                j += 1;
            } else {
                out[j] = b;
                j += 1;
            }
        }

        return out;
    }

    fn parsePRList(self: *@This(), json_str: []const u8) !std.ArrayList(PR) {
        var parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, json_str, .{ .allocate = .alloc_if_needed });
        defer parsed.deinit();
        var prs = std.ArrayList(PR){};
        errdefer {
            for (prs.items) |*pr| {
                pr.deinit(self.allocator);
            }
            prs.deinit(self.allocator);
        }

        if (parsed.value != .array) {
            return error.InvalidJson;
        }

        for (parsed.value.array.items) |item| {
            const pr = try self.parsePRFromJson(item);
            try prs.append(self.allocator, pr);
        }

        return prs;
    }

    fn parsePRDetails(
        self: *@This(),
        pr_json_str: []const u8,
        comments_json_str: []const u8,
        reviews_json_str: []const u8,
        review_comments_json_str: []const u8,
    ) !PRDetails {
        var pr_parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, pr_json_str, .{});
        defer pr_parsed.deinit();

        var comments_parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, comments_json_str, .{});
        defer comments_parsed.deinit();

        var reviews_parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, reviews_json_str, .{});
        defer reviews_parsed.deinit();

        var review_comments_parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, review_comments_json_str, .{});
        defer review_comments_parsed.deinit();

        const pr = try self.parsePRFromJson(pr_parsed.value);
        errdefer {
            var pr_copy = pr;
            pr_copy.deinit(self.allocator);
        }

        var review_metadata = try self.parseReviewMetadata(reviews_parsed.value);
        defer {
            var it = review_metadata.iterator();
            while (it.next()) |entry| {
                self.allocator.free(entry.value_ptr.author);
                self.allocator.free(entry.value_ptr.body);
                if (entry.value_ptr.timestamp) |timestamp| self.allocator.free(timestamp);
            }
            review_metadata.deinit();
        }

        const overview_events = try self.parseOverviewEvents(comments_parsed.value, reviews_parsed.value);
        errdefer {
            for (overview_events) |*event| {
                event.deinit(self.allocator);
            }
            self.allocator.free(overview_events);
        }

        const review_threads = try self.parseReviewThreads(review_comments_parsed.value, &review_metadata);
        errdefer {
            for (review_threads) |*thread| {
                thread.deinit(self.allocator);
            }
            self.allocator.free(review_threads);
        }

        return .{
            .pr = pr,
            .overview_events = overview_events,
            .review_threads = review_threads,
        };
    }

    fn parsePRFromJson(self: *@This(), json: std.json.Value) !PR {
        const obj = json.object;

        const number = if (obj.get("number")) |n|
            @as(u32, @intCast(@as(i64, @intCast(n.integer))))
        else
            return error.MissingField;

        const title = if (obj.get("title")) |t|
            try self.allocator.dupe(u8, t.string)
        else
            return error.MissingField;

        const author_obj = obj.get("author") orelse return error.MissingField;
        const author = if (author_obj.object.get("login")) |login|
            try self.allocator.dupe(u8, login.string)
        else
            return error.MissingField;

        const state_str = if (obj.get("state")) |s| s.string else return error.MissingField;
        const state: PRState = if (std.mem.eql(u8, state_str, "OPEN"))
            .open
        else if (std.mem.eql(u8, state_str, "CLOSED"))
            .closed
        else
            .merged;

        const is_draft = if (obj.get("isDraft")) |d| d.bool else false;

        const review_requested = if (obj.get("reviewRequests")) |requests|
            requests.array.items.len > 0
        else
            false;

        var pr = PR{
            .number = number,
            .title = title,
            .author = author,
            .state = state,
            .is_draft = is_draft,
            .review_requested = review_requested,
        };

        // Parse body if present
        if (obj.get("body")) |body_val| {
            if (body_val == .string) {
                pr.body = try self.allocator.dupe(u8, body_val.string);
            }
        }

        // Parse files if present
        if (obj.get("files")) |files_val| {
            if (files_val == .array) {
                var files = std.ArrayList(FileChange){}; //.init(self.allocator);
                for (files_val.array.items) |file_item| {
                    const file_obj = file_item.object;

                    const path = if (file_obj.get("path")) |p|
                        try self.allocator.dupe(u8, p.string)
                    else
                        continue;

                    const additions = if (file_obj.get("additions")) |a|
                        @as(u32, @intCast(@as(i64, @intCast(a.integer))))
                    else
                        0;

                    const deletions = if (file_obj.get("deletions")) |d|
                        @as(u32, @intCast(@as(i64, @intCast(d.integer))))
                    else
                        0;

                    const changes = if (file_obj.get("changes")) |c|
                        @as(u32, @intCast(@as(i64, @intCast(c.integer))))
                    else
                        0;

                    try files.append(self.allocator, FileChange{
                        .path = path,
                        .additions = additions,
                        .deletions = deletions,
                        .changes = changes,
                    });
                }
                pr.files = files;
            }
        }

        return pr;
    }

    fn parseOverviewEvents(self: *@This(), comments_json: std.json.Value, reviews_json: std.json.Value) ![]OverviewEvent {
        var events = std.ArrayList(OverviewEvent){};
        errdefer {
            for (events.items) |*event| {
                event.deinit(self.allocator);
            }
            events.deinit(self.allocator);
        }

        if (comments_json != .array or reviews_json != .array) return error.InvalidJson;

        for (comments_json.array.items) |item| {
            const obj = item.object;
            const author = try self.parseAuthorField(obj.get("user"));
            errdefer self.allocator.free(author);
            const body = try self.duplicateJsonString(obj.get("body"));
            errdefer self.allocator.free(body);
            const timestamp = try self.duplicateOptionalJsonString(obj.get("created_at"));
            errdefer if (timestamp) |value| self.allocator.free(value);

            try events.append(self.allocator, .{
                .pr_comment = OverviewComment{
                    .author = author,
                    .body = body,
                    .timestamp = timestamp,
                },
            });
        }

        for (reviews_json.array.items) |item| {
            const obj = item.object;
            const state = parseReviewEventState(obj.get("state"));
            if (state == .pending) continue;

            const author = try self.parseAuthorField(obj.get("user"));
            errdefer self.allocator.free(author);
            const body = try self.duplicateOptionalJsonStringWithDefault(obj.get("body"), "");
            errdefer self.allocator.free(body);
            const timestamp = try self.duplicateOptionalJsonString(obj.get("submitted_at"));
            errdefer if (timestamp) |value| self.allocator.free(value);

            try events.append(self.allocator, .{
                .review_event = ReviewEvent{
                    .author = author,
                    .body = body,
                    .timestamp = timestamp,
                    .state = state,
                },
            });
        }

        std.mem.sort(OverviewEvent, events.items, {}, overviewEventLessThan);
        return try events.toOwnedSlice(self.allocator);
    }

    fn parseReviewMetadata(self: *@This(), reviews_json: std.json.Value) !std.AutoHashMap(u64, ReviewMetadata) {
        if (reviews_json != .array) return error.InvalidJson;

        var metadata = std.AutoHashMap(u64, ReviewMetadata).init(self.allocator);
        errdefer {
            var it = metadata.iterator();
            while (it.next()) |entry| {
                self.allocator.free(entry.value_ptr.author);
                self.allocator.free(entry.value_ptr.body);
                if (entry.value_ptr.timestamp) |timestamp| self.allocator.free(timestamp);
            }
            metadata.deinit();
        }

        for (reviews_json.array.items) |item| {
            const obj = item.object;
            const id = try parseU64Field(obj.get("id"));
            const state = parseReviewEventState(obj.get("state"));
            const author = try self.parseAuthorField(obj.get("user"));
            errdefer self.allocator.free(author);
            const body = try self.duplicateOptionalJsonStringWithDefault(obj.get("body"), "");
            errdefer self.allocator.free(body);
            const timestamp = try self.duplicateOptionalJsonString(obj.get("submitted_at"));
            errdefer if (timestamp) |value| self.allocator.free(value);

            try metadata.put(id, .{
                .state = state,
                .author = author,
                .body = body,
                .timestamp = timestamp,
            });
        }

        return metadata;
    }

    fn parseReviewThreads(
        self: *@This(),
        review_comments_json: std.json.Value,
        review_metadata: *const std.AutoHashMap(u64, ReviewMetadata),
    ) ![]ReviewThread {
        if (review_comments_json != .array) return error.InvalidJson;

        var raw_comments = std.ArrayList(RawReviewComment){};
        defer {
            for (raw_comments.items) |*comment| {
                comment.deinit(self.allocator);
            }
            raw_comments.deinit(self.allocator);
        }
        var comment_index_by_id = std.AutoHashMap(u64, usize).init(self.allocator);
        defer comment_index_by_id.deinit();

        for (review_comments_json.array.items) |item| {
            const raw = try self.parseRawReviewComment(item);
            try comment_index_by_id.put(raw.id, raw_comments.items.len);
            try raw_comments.append(self.allocator, raw);
        }

        var thread_by_root = std.AutoHashMap(usize, usize).init(self.allocator);
        defer thread_by_root.deinit();

        var threads = std.ArrayList(ReviewThread){};
        errdefer {
            for (threads.items) |*thread| {
                thread.deinit(self.allocator);
            }
            threads.deinit(self.allocator);
        }

        for (raw_comments.items, 0..) |raw, idx| {
            const root_idx = resolveRootIndex(raw_comments.items, &comment_index_by_id, idx);
            const thread_index = blk: {
                if (thread_by_root.get(root_idx)) |existing| break :blk existing;

                const root = raw_comments.items[root_idx];
                const context_lines = try self.parseThreadContextLines(root.diff_hunk, root.start_line orelse root.line);
                errdefer {
                    for (context_lines) |*line| {
                        line.deinit(self.allocator);
                    }
                    self.allocator.free(context_lines);
                }

                const status = if (root.review_id) |review_id|
                    if (review_metadata.get(review_id)) |metadata|
                        reviewThreadStatusFromEventState(metadata.state)
                    else
                        .comment
                else
                    .comment;

                const new_thread = ReviewThread{
                    .path = try self.allocator.dupe(u8, root.path),
                    .line_start = root.start_line orelse root.line,
                    .line_end = if (root.start_line != null and root.line != null) root.line else root.start_line orelse root.line,
                    .status = status,
                    .comment_count = 0,
                    .collapsed = true,
                    .context_mode = if (context_lines.len > 0) .diff_hunk else .none,
                    .context_lines = context_lines,
                    .comments = &.{},
                    .id = root.id,
                };

                try threads.append(self.allocator, new_thread);
                const new_index = threads.items.len - 1;
                try thread_by_root.put(root_idx, new_index);
                break :blk new_index;
            };

            _ = raw;
            threads.items[thread_index].comment_count += 1;
        }

        var comment_lists = try self.allocator.alloc(std.ArrayList(ReviewThreadComment), threads.items.len);
        defer {
            for (comment_lists) |*list| {
                list.deinit(self.allocator);
            }
            self.allocator.free(comment_lists);
        }
        for (comment_lists) |*list| {
            list.* = .{};
        }

        for (raw_comments.items, 0..) |raw, idx| {
            const root_idx = resolveRootIndex(raw_comments.items, &comment_index_by_id, idx);
            const thread_index = thread_by_root.get(root_idx).?;
            const review_state = if (raw.review_id) |review_id|
                if (review_metadata.get(review_id)) |metadata| metadata.state else null
            else
                null;

            try comment_lists[thread_index].append(self.allocator, .{
                .author = try self.allocator.dupe(u8, raw.author),
                .body = try self.allocator.dupe(u8, raw.body),
                .timestamp = if (raw.timestamp) |timestamp| try self.allocator.dupe(u8, timestamp) else null,
                .is_reply = raw.in_reply_to_id != null,
                .review_state = review_state,
            });
        }

        for (threads.items, 0..) |*thread, idx| {
            thread.comments = try comment_lists[idx].toOwnedSlice(self.allocator);
            thread.comment_count = thread.comments.len;
        }

        std.mem.sort(ReviewThread, threads.items, {}, reviewThreadLessThan);
        return try threads.toOwnedSlice(self.allocator);
    }

    fn parseRawReviewComment(self: *@This(), item: std.json.Value) !RawReviewComment {
        const obj = item.object;

        return .{
            .id = try parseU64Field(obj.get("id")),
            .in_reply_to_id = parseOptionalU64Field(obj.get("in_reply_to_id")),
            .review_id = parseOptionalU64Field(obj.get("pull_request_review_id")),
            .author = try self.parseAuthorField(obj.get("user")),
            .body = try self.duplicateOptionalJsonStringWithDefault(obj.get("body"), ""),
            .timestamp = try self.duplicateOptionalJsonString(obj.get("created_at")),
            .path = try self.duplicateJsonString(obj.get("path")),
            .line = parseOptionalU32Field(obj.get("line")),
            .start_line = parseOptionalU32Field(obj.get("start_line")),
            .diff_hunk = try self.duplicateOptionalJsonString(obj.get("diff_hunk")),
        };
    }

    fn parseThreadContextLines(self: *@This(), diff_hunk: ?[]const u8, starting_line: ?u32) ![]ThreadContextLine {
        const hunk = diff_hunk orelse return try self.allocator.alloc(ThreadContextLine, 0);

        var lines = std.ArrayList(ThreadContextLine){};
        errdefer {
            for (lines.items) |*line| {
                line.deinit(self.allocator);
            }
            lines.deinit(self.allocator);
        }

        var line_number = starting_line;
        var iter = std.mem.splitScalar(u8, hunk, '\n');
        while (iter.next()) |line| {
            const trimmed = std.mem.trimRight(u8, line, "\r");
            if (trimmed.len == 0) continue;

            const kind: ThreadContextLineKind = switch (trimmed[0]) {
                '@' => .meta,
                '+' => .added,
                '-' => .removed,
                ' ' => .context,
                else => .source,
            };

            try lines.append(self.allocator, .{
                .kind = kind,
                .line_number = if (kind == .removed or kind == .meta) null else line_number,
                .text = try self.allocator.dupe(u8, trimmed),
            });

            if (kind != .removed and kind != .meta) {
                if (line_number) |value| {
                    line_number = value + 1;
                }
            }
        }

        return try lines.toOwnedSlice(self.allocator);
    }

    fn parseAuthorField(self: *@This(), value: ?std.json.Value) ![]const u8 {
        const author_value = value orelse return try self.allocator.dupe(u8, "unknown");
        if (author_value == .null) return try self.allocator.dupe(u8, "unknown");
        if (author_value != .object) return error.MissingField;

        const obj = author_value.object;
        if (obj.get("login")) |login| return try self.allocator.dupe(u8, login.string);
        if (obj.get("name")) |name| return try self.allocator.dupe(u8, name.string);
        return try self.allocator.dupe(u8, "unknown");
    }

    fn duplicateJsonString(self: *@This(), value: ?std.json.Value) ![]const u8 {
        const field = value orelse return error.MissingField;
        if (field != .string) return error.MissingField;
        return try self.allocator.dupe(u8, field.string);
    }

    fn duplicateOptionalJsonString(self: *@This(), value: ?std.json.Value) !?[]const u8 {
        const field = value orelse return null;
        if (field == .null) return null;
        if (field != .string) return error.MissingField;
        return try self.allocator.dupe(u8, field.string);
    }

    fn duplicateOptionalJsonStringWithDefault(self: *@This(), value: ?std.json.Value, default: []const u8) ![]const u8 {
        const field = value orelse return try self.allocator.dupe(u8, default);
        if (field == .null) return try self.allocator.dupe(u8, default);
        if (field != .string) return error.MissingField;
        return try self.allocator.dupe(u8, field.string);
    }
};

fn parseReviewEventState(value: ?std.json.Value) ReviewEventState {
    const field = value orelse return .unknown;
    if (field != .string) return .unknown;

    if (std.mem.eql(u8, field.string, "APPROVED")) return .approved;
    if (std.mem.eql(u8, field.string, "CHANGES_REQUESTED")) return .changes_requested;
    if (std.mem.eql(u8, field.string, "COMMENTED")) return .commented;
    if (std.mem.eql(u8, field.string, "DISMISSED")) return .dismissed;
    if (std.mem.eql(u8, field.string, "PENDING")) return .pending;
    return .unknown;
}

fn reviewThreadStatusFromEventState(state: ReviewEventState) ReviewThreadStatus {
    return switch (state) {
        .approved => .approved,
        .changes_requested => .changes_requested,
        .commented => .commented,
        .pending => .pending,
        .dismissed, .unknown => .comment,
    };
}

fn parseU64Field(value: ?std.json.Value) !u64 {
    const field = value orelse return error.MissingField;
    return switch (field) {
        .integer => @intCast(field.integer),
        .string => try std.fmt.parseUnsigned(u64, field.string, 10),
        else => error.MissingField,
    };
}

fn parseOptionalU64Field(value: ?std.json.Value) ?u64 {
    const field = value orelse return null;
    return switch (field) {
        .null => null,
        .integer => @intCast(field.integer),
        .string => std.fmt.parseUnsigned(u64, field.string, 10) catch null,
        else => null,
    };
}

fn parseOptionalU32Field(value: ?std.json.Value) ?u32 {
    const field = value orelse return null;
    return switch (field) {
        .null => null,
        .integer => @intCast(field.integer),
        else => null,
    };
}

fn resolveRootIndex(
    comments: []const GitHubClient.RawReviewComment,
    index_by_id: *const std.AutoHashMap(u64, usize),
    comment_index: usize,
) usize {
    var current_index = comment_index;
    while (comments[current_index].in_reply_to_id) |parent_id| {
        const parent_index = index_by_id.get(parent_id) orelse break;
        current_index = parent_index;
    }
    return current_index;
}

fn overviewEventTimestamp(event: OverviewEvent) ?[]const u8 {
    return switch (event) {
        .pr_comment => |comment| comment.timestamp,
        .review_event => |review| review.timestamp,
    };
}

fn overviewEventLessThan(_: void, lhs: OverviewEvent, rhs: OverviewEvent) bool {
    const lhs_ts = overviewEventTimestamp(lhs) orelse "";
    const rhs_ts = overviewEventTimestamp(rhs) orelse "";
    return std.mem.order(u8, lhs_ts, rhs_ts) == .lt;
}

fn reviewThreadLessThan(_: void, lhs: ReviewThread, rhs: ReviewThread) bool {
    const path_order = std.mem.order(u8, lhs.path, rhs.path);
    if (path_order == .lt) return true;
    if (path_order == .gt) return false;

    const lhs_line = lhs.line_start orelse 0;
    const rhs_line = rhs.line_start orelse 0;
    if (lhs_line != rhs_line) return lhs_line < rhs_line;
    return (lhs.id orelse 0) < (rhs.id orelse 0);
}

// Test module
test "GitHubClient initialization" {
    const allocator = std.testing.allocator;
    const client = GitHubClient.init(allocator);
    try std.testing.expect(@TypeOf(client) == GitHubClient);
}

test "parse state strings" {
    const allocator = std.testing.allocator;
    const client = GitHubClient.init(allocator);

    // Test state parsing
    const test_json =
        \\{"number": 123, "title": "Test PR", "author": {"login": "testuser"}, "state": "OPEN"}
    ;

    var parsed = try std.json.parseFromSlice(std.json.Value, allocator, test_json, .{});
    defer parsed.deinit();

    const pr = try client.parsePRFromJson(parsed.value);
    defer pr.deinit(allocator);

    try std.testing.expect(pr.state == .open);
    try std.testing.expect(pr.number == 123);
    try std.testing.expectEqualStrings("Test PR", pr.title);
    try std.testing.expectEqualStrings("testuser", pr.author);
}
