const std = @import("std");
const vaxis = @import("vaxis");
const Section = @import("section.zig").Section;
const HelpContent = @import("section.zig").HelpContent;
const theme = @import("theme.zig");
const ReviewThread = @import("../models/pr.zig").ReviewThread;
const ReviewThreadComment = @import("../models/pr.zig").ReviewThreadComment;
const ReviewThreadStatus = @import("../models/pr.zig").ReviewThreadStatus;
const ThreadContextLine = @import("../models/pr.zig").ThreadContextLine;
const ThreadContextLineKind = @import("../models/pr.zig").ThreadContextLineKind;

pub const ReviewThreadsSection = struct {
    const RowKind = enum {
        file_header,
        thread_header,
        context_line,
        comment_line,
        spacer,
    };

    const Row = struct {
        kind: RowKind,
        thread_index: ?usize = null,
        text: []const u8,
        style: vaxis.Style,
    };

    base: Section,
    allocator: std.mem.Allocator,
    threads: []ReviewThread,
    rows: std.ArrayList(Row),
    selected_thread_index: usize = 0,
    scroll_offset: usize = 0,

    pub fn create(allocator: std.mem.Allocator, threads: []ReviewThread) !*Section {
        const self = try allocator.create(@This());
        self.* = .{
            .base = .{ .vtable = &vtable, .data = self },
            .allocator = allocator,
            .threads = threads,
            .rows = .{},
        };
        try self.rebuildRows();
        return &self.base;
    }

    fn handleInput(data: *anyopaque, key: vaxis.Key) void {
        const self: *@This() = @ptrCast(@alignCast(data));
        self.clampSelection();

        switch (key.codepoint) {
            'j' => {
                if (self.selected_thread_index + 1 < self.threads.len) self.selected_thread_index += 1;
            },
            'k' => {
                if (self.selected_thread_index > 0) self.selected_thread_index -= 1;
            },
            '[' => self.jumpToPreviousFile(),
            ']' => self.jumpToNextFile(),
            else => {},
        }

        if (key.matches(vaxis.Key.enter, .{}) and self.threads.len > 0) {
            self.threads[self.selected_thread_index].collapsed = !self.threads[self.selected_thread_index].collapsed;
            self.rebuildRows() catch {};
        }
    }

    fn update(data: *anyopaque) !void {
        const self: *@This() = @ptrCast(@alignCast(data));
        self.clampSelection();
        self.clampScroll(0);
    }

    fn render(data: *anyopaque, window: vaxis.Window) !void {
        const self: *@This() = @ptrCast(@alignCast(data));
        self.clampSelection();

        if (self.threads.len == 0 or self.rows.items.len == 0) {
            _ = window.print(&.{.{ .text = "No review threads to display", .style = theme.muted_style }}, .{});
            return;
        }

        const selected_row = findSelectedRowIndex(self.rows.items, self.selected_thread_index);
        self.adjustScrollOffset(self.rows.items.len, selected_row, window.height);

        const start = @min(self.scroll_offset, self.rows.items.len);
        const end = @min(start + window.height, self.rows.items.len);

        var segments = std.ArrayList(vaxis.Segment){};
        defer segments.deinit(self.allocator);

        for (self.rows.items[start..end], 0..) |row, idx| {
            const is_selected = row.kind == .thread_header and row.thread_index != null and row.thread_index.? == self.selected_thread_index;
            try segments.append(self.allocator, .{
                .text = row.text,
                .style = if (is_selected) theme.selected_row_style else row.style,
            });
            if (idx + 1 < end - start) {
                try segments.append(self.allocator, .{
                    .text = "\n",
                    .style = theme.normal_style,
                });
            }
        }

        _ = window.print(segments.items, .{});
    }

    fn rebuildRows(self: *@This()) !void {
        self.freeRows();

        var current_path: ?[]const u8 = null;
        for (self.threads, 0..) |thread, idx| {
            if (current_path == null or !std.mem.eql(u8, current_path.?, thread.path)) {
                current_path = thread.path;
                try self.rows.append(self.allocator, .{
                    .kind = .file_header,
                    .text = try self.allocator.dupe(u8, thread.path),
                    .style = theme.header_style,
                });
            }

            try self.rows.append(self.allocator, .{
                .kind = .thread_header,
                .thread_index = idx,
                .text = try allocThreadHeader(self.allocator, thread),
                .style = statusStyle(thread.status),
            });

            if (thread.collapsed) {
                try self.rows.append(self.allocator, .{
                    .kind = .context_line,
                    .text = try allocCollapsedContext(self.allocator, thread),
                    .style = theme.muted_style,
                });
                if (thread.comments.len > 0) {
                    try self.rows.append(self.allocator, .{
                        .kind = .comment_line,
                        .text = try allocCommentPreview(self.allocator, thread.comments[0], false),
                        .style = theme.normal_style,
                    });
                }
            } else {
                for (thread.context_lines) |context_line| {
                    try self.rows.append(self.allocator, .{
                        .kind = .context_line,
                        .text = try allocContextLine(self.allocator, context_line),
                        .style = contextStyle(context_line.kind),
                    });
                }

                for (thread.comments) |comment| {
                    try self.rows.append(self.allocator, .{
                        .kind = .comment_line,
                        .text = try allocCommentPreview(self.allocator, comment, true),
                        .style = if (comment.is_reply) theme.muted_style else theme.normal_style,
                    });
                }
            }

            try self.rows.append(self.allocator, .{
                .kind = .spacer,
                .text = try self.allocator.dupe(u8, ""),
                .style = theme.normal_style,
            });
        }

        self.clampSelection();
    }

    fn freeRows(self: *@This()) void {
        for (self.rows.items) |row| {
            self.allocator.free(row.text);
        }
        self.rows.clearRetainingCapacity();
    }

    fn clampSelection(self: *@This()) void {
        if (self.threads.len == 0) {
            self.selected_thread_index = 0;
            return;
        }
        if (self.selected_thread_index >= self.threads.len) {
            self.selected_thread_index = self.threads.len - 1;
        }
    }

    fn clampScroll(self: *@This(), visible_area: usize) void {
        if (self.rows.items.len == 0) {
            self.scroll_offset = 0;
            return;
        }
        const max_offset = if (visible_area == 0 or self.rows.items.len <= visible_area) 0 else self.rows.items.len - visible_area;
        if (self.scroll_offset > max_offset) self.scroll_offset = max_offset;
    }

    fn adjustScrollOffset(self: *@This(), total_rows: usize, selected_row: usize, visible_area: usize) void {
        if (visible_area == 0 or total_rows == 0) {
            self.scroll_offset = 0;
            return;
        }

        self.clampScroll(visible_area);

        if (selected_row < self.scroll_offset) {
            self.scroll_offset = selected_row;
        } else if (selected_row >= self.scroll_offset + visible_area) {
            self.scroll_offset = selected_row - visible_area + 1;
        }

        self.clampScroll(visible_area);
    }

    fn jumpToPreviousFile(self: *@This()) void {
        if (self.threads.len == 0) return;
        self.clampSelection();

        const current_path = self.threads[self.selected_thread_index].path;
        var idx = self.selected_thread_index;
        while (idx > 0) : (idx -= 1) {
            if (!std.mem.eql(u8, self.threads[idx - 1].path, current_path)) {
                const target_path = self.threads[idx - 1].path;
                while (idx > 0 and std.mem.eql(u8, self.threads[idx - 1].path, target_path)) : (idx -= 1) {}
                self.selected_thread_index = idx;
                return;
            }
        }
    }

    fn jumpToNextFile(self: *@This()) void {
        if (self.threads.len == 0) return;
        self.clampSelection();

        const current_path = self.threads[self.selected_thread_index].path;
        var idx = self.selected_thread_index + 1;
        while (idx < self.threads.len) : (idx += 1) {
            if (!std.mem.eql(u8, self.threads[idx].path, current_path)) {
                self.selected_thread_index = idx;
                return;
            }
        }
    }

    fn deinit(data: *anyopaque) void {
        const self: *@This() = @ptrCast(@alignCast(data));
        self.freeRows();
        self.rows.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    fn helpContent(data: *anyopaque) HelpContent {
        _ = data;
        return .{
            .title = "Threads Help",
            .entries = &.{
                .{ .key = "j", .description = "Move to the next thread" },
                .{ .key = "k", .description = "Move to the previous thread" },
                .{ .key = "enter", .description = "Expand or collapse the selected thread" },
                .{ .key = "[", .description = "Jump to the previous file group" },
                .{ .key = "]", .description = "Jump to the next file group" },
            },
        };
    }

    const vtable = Section.VTable{
        .handleInput = handleInput,
        .update = update,
        .render = render,
        .helpContent = helpContent,
        .deinit = deinit,
    };
};

fn findSelectedRowIndex(rows: []const ReviewThreadsSection.Row, selected_thread_index: usize) usize {
    for (rows, 0..) |row, idx| {
        if (row.kind == .thread_header and row.thread_index != null and row.thread_index.? == selected_thread_index) {
            return idx;
        }
    }
    return 0;
}

fn allocThreadHeader(allocator: std.mem.Allocator, thread: ReviewThread) ![]const u8 {
    const line_text = if (thread.line_start) |line_start|
        if (thread.line_end) |line_end|
            if (line_end != line_start)
                try std.fmt.allocPrint(allocator, "L{}-{}", .{ line_start, line_end })
            else
                try std.fmt.allocPrint(allocator, "L{}", .{line_start})
        else
            try std.fmt.allocPrint(allocator, "L{}", .{line_start})
    else
        try allocator.dupe(u8, "line ?");
    defer allocator.free(line_text);

    const count_label = if (thread.comment_count == 1)
        try allocator.dupe(u8, "1 comment")
    else
        try std.fmt.allocPrint(allocator, "{} comments", .{thread.comment_count});
    defer allocator.free(count_label);

    return try std.fmt.allocPrint(allocator, "{s}  [{s}]  {s}", .{
        line_text,
        statusText(thread.status),
        count_label,
    });
}

fn allocCollapsedContext(allocator: std.mem.Allocator, thread: ReviewThread) ![]const u8 {
    if (thread.context_lines.len == 0) return try allocator.dupe(u8, "    no context available");

    for (thread.context_lines) |line| {
        if (line.kind == .added or line.kind == .context or line.kind == .source) {
            return try allocContextLine(allocator, line);
        }
    }

    return try allocContextLine(allocator, thread.context_lines[0]);
}

fn allocContextLine(allocator: std.mem.Allocator, line: ThreadContextLine) ![]const u8 {
    if (line.line_number) |line_number| {
        return try std.fmt.allocPrint(allocator, "    {d: >4} | {s}", .{ line_number, line.text });
    }
    return try std.fmt.allocPrint(allocator, "         {s}", .{line.text});
}

fn allocCommentPreview(allocator: std.mem.Allocator, comment: ReviewThreadComment, include_author: bool) ![]const u8 {
    const prefix = if (!include_author)
        "    "
    else if (comment.is_reply)
        "      "
    else
        "    ";

    if (include_author) {
        return try std.fmt.allocPrint(allocator, "{s}@{s}: {s}", .{
            prefix,
            comment.author,
            previewText(comment.body),
        });
    }

    return try std.fmt.allocPrint(allocator, "{s}{s}", .{
        prefix,
        previewText(comment.body),
    });
}

fn previewText(body: []const u8) []const u8 {
    const trimmed = std.mem.trim(u8, body, " \t\r\n");
    if (trimmed.len == 0) return "";
    if (std.mem.indexOfScalar(u8, trimmed, '\n')) |idx| return trimmed[0..idx];
    return trimmed;
}

fn statusText(status: ReviewThreadStatus) []const u8 {
    return switch (status) {
        .approved => "approved",
        .changes_requested => "changes requested",
        .commented, .comment => "comment",
        .pending => "pending",
        .unknown => "thread",
    };
}

fn statusStyle(status: ReviewThreadStatus) vaxis.Style {
    return switch (status) {
        .approved => theme.success_style,
        .changes_requested => theme.danger_style,
        .commented, .comment, .pending, .unknown => theme.pr_author_style,
    };
}

fn contextStyle(kind: ThreadContextLineKind) vaxis.Style {
    return switch (kind) {
        .added => theme.success_style,
        .removed => theme.danger_style,
        .meta => theme.muted_style,
        .source, .context => theme.normal_style,
    };
}
