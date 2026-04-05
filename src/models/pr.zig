const std = @import("std");

pub const PRState = enum {
    open,
    closed,
    merged,
};

pub const PRReviewAction = enum {
    approve,
    request_changes,
    comment,
};

pub const PRMergeAction = enum {
    merge_commit,
    squash,
    rebase,
    close,
};

pub const ReviewEventState = enum {
    approved,
    changes_requested,
    commented,
    dismissed,
    pending,
    unknown,
};

pub const OverviewEvent = union(enum) {
    pr_comment: OverviewComment,
    review_event: ReviewEvent,

    pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
        switch (self.*) {
            .pr_comment => |*comment| comment.deinit(allocator),
            .review_event => |*event| event.deinit(allocator),
        }
    }
};

pub const OverviewComment = struct {
    author: []const u8,
    body: []const u8,
    timestamp: ?[]const u8 = null,

    pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
        allocator.free(self.author);
        allocator.free(self.body);
        if (self.timestamp) |timestamp| allocator.free(timestamp);
    }
};

pub const ReviewEvent = struct {
    author: []const u8,
    body: []const u8,
    timestamp: ?[]const u8 = null,
    state: ReviewEventState,

    pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
        allocator.free(self.author);
        allocator.free(self.body);
        if (self.timestamp) |timestamp| allocator.free(timestamp);
    }
};

pub const ReviewThreadStatus = enum {
    comment,
    approved,
    changes_requested,
    commented,
    pending,
    unknown,
};

pub const ThreadContextMode = enum {
    code_context,
    diff_hunk,
    none,
};

pub const ThreadContextLineKind = enum {
    source,
    added,
    removed,
    context,
    meta,
};

pub const ThreadContextLine = struct {
    kind: ThreadContextLineKind,
    line_number: ?u32,
    text: []const u8,

    pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
        allocator.free(self.text);
    }
};

pub const ReviewThreadComment = struct {
    author: []const u8,
    body: []const u8,
    timestamp: ?[]const u8 = null,
    is_reply: bool,
    review_state: ?ReviewEventState = null,

    pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
        allocator.free(self.author);
        allocator.free(self.body);
        if (self.timestamp) |timestamp| allocator.free(timestamp);
    }
};

pub const ReviewThread = struct {
    path: []const u8,
    line_start: ?u32,
    line_end: ?u32,
    status: ReviewThreadStatus,
    comment_count: usize,
    collapsed: bool = true,
    context_mode: ThreadContextMode,
    context_lines: []ThreadContextLine,
    comments: []ReviewThreadComment,
    id: ?u64 = null,
    is_resolved: bool = false,
    is_outdated: bool = false,

    pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
        allocator.free(self.path);
        for (self.context_lines) |*line| {
            line.deinit(allocator);
        }
        allocator.free(self.context_lines);
        for (self.comments) |*comment| {
            comment.deinit(allocator);
        }
        allocator.free(self.comments);
    }
};

pub const PRDetails = struct {
    pr: PR,
    overview_events: []OverviewEvent,
    review_threads: []ReviewThread,

    pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
        self.pr.deinit(allocator);
        for (self.overview_events) |*event| {
            event.deinit(allocator);
        }
        allocator.free(self.overview_events);
        for (self.review_threads) |*thread| {
            thread.deinit(allocator);
        }
        allocator.free(self.review_threads);
    }
};

pub const PR = struct {
    number: u32,
    title: []const u8,
    author: []const u8,
    state: PRState,
    is_draft: bool,
    review_requested: bool,
    body: ?[]const u8 = null,
    files: ?std.ArrayList(FileChange) = null,

    pub fn deinit(self: *PR, allocator: std.mem.Allocator) void {
        allocator.free(self.title);
        allocator.free(self.author);

        if (self.body) |body| {
            allocator.free(body);
        }

        if (self.files) |*files| {
            for (files.items) |*file| {
                file.deinit(allocator);
            }
            files.deinit(allocator);
        }
    }
};

pub const FileChange = struct {
    path: []const u8,
    additions: u32,
    deletions: u32,
    changes: u32,

    pub fn deinit(self: *FileChange, allocator: std.mem.Allocator) void {
        allocator.free(self.path);
    }
};

// Test module
test "PR model" {
    const allocator = std.testing.allocator;

    var pr = PR{
        .number = 123,
        .title = try allocator.dupe(u8, "Test PR"),
        .author = try allocator.dupe(u8, "testuser"),
        .state = .open,
        .is_draft = false,
        .review_requested = true,
    };
    defer pr.deinit(allocator);

    try std.testing.expect(pr.number == 123);
    try std.testing.expectEqualStrings("Test PR", pr.title);
    try std.testing.expect(pr.state == .open);
    try std.testing.expect(pr.review_requested == true);
}
