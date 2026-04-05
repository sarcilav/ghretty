const std = @import("std");
const vaxis = @import("vaxis");
const Section = @import("section.zig").Section;
const HelpContent = @import("section.zig").HelpContent;
const theme = @import("theme.zig");
const OverviewEvent = @import("../models/pr.zig").OverviewEvent;
const ReviewEventState = @import("../models/pr.zig").ReviewEventState;

pub const OverviewSection = struct {
    const Row = struct {
        text: []const u8,
        style: vaxis.Style,
        owned: bool = false,
    };

    base: Section,
    allocator: std.mem.Allocator,
    body: ?[]const u8,
    events: []OverviewEvent,
    scroll_offset: usize = 0,

    pub fn create(allocator: std.mem.Allocator, body: ?[]const u8, events: []OverviewEvent) !*Section {
        const self = try allocator.create(@This());
        self.* = .{
            .base = .{ .vtable = &vtable, .data = self },
            .allocator = allocator,
            .body = body,
            .events = events,
        };
        return &self.base;
    }

    fn handleInput(data: *anyopaque, key: vaxis.Key) void {
        const self: *@This() = @ptrCast(@alignCast(data));
        switch (key.codepoint) {
            'j' => self.scroll_offset += 1,
            'k' => {
                if (self.scroll_offset > 0) self.scroll_offset -= 1;
            },
            else => {},
        }
    }

    fn update(data: *anyopaque) !void {
        _ = data;
    }

    fn render(data: *anyopaque, window: vaxis.Window) !void {
        const self: *@This() = @ptrCast(@alignCast(data));

        var rows = std.ArrayList(Row){};
        defer {
            for (rows.items) |row| {
                if (row.owned) self.allocator.free(row.text);
            }
            rows.deinit(self.allocator);
        }
        try self.buildRows(&rows);

        var segments = std.ArrayList(vaxis.Segment){};
        defer segments.deinit(self.allocator);

        const visible_area = window.height;
        const start = @min(self.scroll_offset, rows.items.len);
        const end = @min(start + visible_area, rows.items.len);

        for (rows.items[start..end], 0..) |row, idx| {
            try segments.append(self.allocator, .{
                .text = row.text,
                .style = row.style,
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

    fn buildRows(self: *@This(), rows: *std.ArrayList(Row)) !void {
        try rows.append(self.allocator, .{ .text = "Description", .style = theme.header_style });
        try rows.append(self.allocator, .{ .text = "", .style = theme.normal_style });

        if (self.body) |body| {
            var lines = std.mem.splitScalar(u8, body, '\n');
            while (lines.next()) |line| {
                try rows.append(self.allocator, .{
                    .text = line,
                    .style = theme.normal_style,
                });
            }
        } else {
            try rows.append(self.allocator, .{
                .text = "No description provided",
                .style = theme.muted_style,
            });
        }

        try rows.append(self.allocator, .{ .text = "", .style = theme.normal_style });
        try rows.append(self.allocator, .{ .text = "Conversation", .style = theme.header_style });
        try rows.append(self.allocator, .{ .text = "", .style = theme.normal_style });

        if (self.events.len == 0) {
            try rows.append(self.allocator, .{
                .text = "No PR-level discussion yet",
                .style = theme.muted_style,
            });
            return;
        }

        for (self.events, 0..) |event, idx| {
            switch (event) {
                .pr_comment => |comment| {
                    try rows.append(self.allocator, .{
                        .text = try std.fmt.allocPrint(self.allocator, "@{s}  commented  {s}", .{
                            comment.author,
                            formatTimestamp(comment.timestamp),
                        }),
                        .style = theme.pr_author_style,
                        .owned = true,
                    });
                    try appendBodyRows(self.allocator, rows, comment.body, theme.normal_style);
                },
                .review_event => |review| {
                    try rows.append(self.allocator, .{
                        .text = try std.fmt.allocPrint(self.allocator, "@{s}  {s}  {s}", .{
                            review.author,
                            reviewStateText(review.state),
                            formatTimestamp(review.timestamp),
                        }),
                        .style = reviewStateStyle(review.state),
                        .owned = true,
                    });

                    if (std.mem.trim(u8, review.body, " \t\r\n").len > 0) {
                        try appendBodyRows(self.allocator, rows, review.body, theme.normal_style);
                    }
                },
            }

            if (idx + 1 < self.events.len) {
                try rows.append(self.allocator, .{ .text = "", .style = theme.normal_style });
            }
        }
    }

    fn deinit(data: *anyopaque) void {
        const self: *@This() = @ptrCast(@alignCast(data));
        self.allocator.destroy(self);
    }

    fn helpContent(data: *anyopaque) HelpContent {
        _ = data;
        return .{
            .title = "Overview Help",
            .entries = &.{
                .{ .key = "j", .description = "Scroll down" },
                .{ .key = "k", .description = "Scroll up" },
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

fn appendBodyRows(
    allocator: std.mem.Allocator,
    rows: *std.ArrayList(OverviewSection.Row),
    body: []const u8,
    style: vaxis.Style,
) !void {
    var lines = std.mem.splitScalar(u8, body, '\n');
    while (lines.next()) |line| {
        try rows.append(allocator, .{
            .text = line,
            .style = style,
        });
    }
}

fn reviewStateText(state: ReviewEventState) []const u8 {
    return switch (state) {
        .approved => "approved",
        .changes_requested => "requested changes",
        .commented => "commented",
        .dismissed => "dismissed review",
        .pending => "left a pending review",
        .unknown => "reviewed",
    };
}

fn reviewStateStyle(state: ReviewEventState) vaxis.Style {
    return switch (state) {
        .approved => theme.success_style,
        .changes_requested => theme.danger_style,
        .commented, .pending, .unknown => theme.pr_author_style,
        .dismissed => theme.muted_style,
    };
}

fn formatTimestamp(timestamp: ?[]const u8) []const u8 {
    const value = timestamp orelse return "";
    return if (value.len >= 10) value[0..10] else value;
}
