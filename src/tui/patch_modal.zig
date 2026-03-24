const std = @import("std");
const vaxis = @import("vaxis");
const theme = @import("theme.zig");

pub fn render(
    window: vaxis.Window,
    patch_text: []const u8,
    scroll_offset: usize,
    error_message: ?[]const u8,
) !void {
    const modal_width: u16 = @min(window.width -| 4, 120);
    const modal_height: u16 = @min(window.height -| 2, 30);
    const x = if (window.width > modal_width) (window.width - modal_width) / 2 else 0;
    const y = if (window.height > modal_height) (window.height - modal_height) / 2 else 0;

    var modal = window.child(.{
        .x_off = x,
        .y_off = y,
        .width = modal_width,
        .height = modal_height,
        .border = .{ .where = .all },
    });
    modal.clear();

    _ = modal.print(&.{
        .{ .text = "Patch Preview", .style = theme.header_style },
        .{ .text = "\nReview local git diff. Press shift-enter to submit as a comment review.\n", .style = theme.muted_style },
    }, .{});

    var body = modal.child(.{
        .x_off = 1,
        .y_off = 3,
        .width = modal_width -| 2,
        .height = modal_height -| 6,
    });
    body.clear();

    var segments = std.ArrayList(vaxis.Segment){};
    defer segments.deinit(std.heap.page_allocator);

    var lines = std.mem.splitScalar(u8, patch_text, '\n');
    var line_idx: usize = 0;
    var visible_line: usize = 0;
    const visible_area = body.height;

    while (lines.next()) |line| : (line_idx += 1) {
        if (line_idx < scroll_offset) continue;
        if (visible_line >= visible_area) break;

        try segments.append(std.heap.page_allocator, .{
            .text = line,
            .style = lineStyle(line),
        });

        if (visible_line < visible_area - 1) {
            try segments.append(std.heap.page_allocator, .{
                .text = "\n",
                .style = theme.normal_style,
            });
        }

        visible_line += 1;
    }

    _ = body.print(segments.items, .{});

    const footer_style = if (error_message != null) theme.error_style else theme.muted_style;
    const footer_text = error_message orelse "j/k scroll  q close  shift-enter submit patch as comment";

    var footer = modal.child(.{
        .x_off = 1,
        .y_off = modal_height -| 2,
        .width = modal_width -| 2,
        .height = 1,
    });
    footer.clear();
    _ = footer.print(&.{.{ .text = footer_text, .style = footer_style }}, .{});
}

fn lineStyle(line: []const u8) vaxis.Style {
    const diff_styles = theme.diff_line_styles{};

    if (std.mem.startsWith(u8, line, "diff --git")) return diff_styles.file;
    if (std.mem.startsWith(u8, line, "@@")) return diff_styles.hunk;
    if (std.mem.startsWith(u8, line, "+") and !std.mem.startsWith(u8, line, "+++")) return diff_styles.add;
    if (std.mem.startsWith(u8, line, "-") and !std.mem.startsWith(u8, line, "---")) return diff_styles.remove;
    if (std.mem.startsWith(u8, line, "index") or
        std.mem.startsWith(u8, line, "---") or
        std.mem.startsWith(u8, line, "+++") or
        std.mem.startsWith(u8, line, "new file mode") or
        std.mem.startsWith(u8, line, "deleted file mode") or
        std.mem.startsWith(u8, line, "rename from") or
        std.mem.startsWith(u8, line, "rename to") or
        std.mem.startsWith(u8, line, "similarity index") or
        std.mem.startsWith(u8, line, "Binary files")) return diff_styles.meta;
    return theme.normal_style;
}
