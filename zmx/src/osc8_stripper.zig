//! Claude Mortise's local change, in its own file so a zmx upgrade stays a plain copy:
//! hyperlinks are dropped from the daemon's own terminal state, never from client output.
const std = @import("std");

pub const Osc8Stripper = struct {
    state: State = .ground,
    pending: std.ArrayList(u8) = .empty,
    output: std.ArrayList(u8) = .empty,

    const State = enum {
        ground,
        esc,
        osc,
        osc_8,
        skip_osc_8,
        skip_osc_8_esc,
    };

    pub fn deinit(self: *Osc8Stripper, alloc: std.mem.Allocator) void {
        self.pending.deinit(alloc);
        self.output.deinit(alloc);
    }

    pub fn strip(self: *Osc8Stripper, alloc: std.mem.Allocator, input: []const u8) ![]const u8 {
        // Only 7-bit escapes count: in UTF-8 output, 0x9C and 0x9D are bytes inside characters such as 本 or ”.
        if (self.state == .ground and std.mem.indexOfScalar(u8, input, 0x1b) == null) return input;

        self.output.clearRetainingCapacity();
        for (input) |byte| {
            switch (self.state) {
                .ground => switch (byte) {
                    0x1b => {
                        self.pending.clearRetainingCapacity();
                        try self.pending.append(alloc, byte);
                        self.state = .esc;
                    },
                    else => try self.output.append(alloc, byte),
                },
                .esc => {
                    try self.pending.append(alloc, byte);
                    if (byte == ']') {
                        self.state = .osc;
                    } else {
                        try self.flushPending(alloc);
                    }
                },
                .osc => {
                    try self.pending.append(alloc, byte);
                    if (byte == '8') {
                        self.state = .osc_8;
                    } else {
                        try self.flushPending(alloc);
                    }
                },
                .osc_8 => {
                    try self.pending.append(alloc, byte);
                    if (byte == ';') {
                        self.pending.clearRetainingCapacity();
                        self.state = .skip_osc_8;
                    } else {
                        try self.flushPending(alloc);
                    }
                },
                .skip_osc_8 => switch (byte) {
                    0x07 => self.state = .ground,
                    0x1b => self.state = .skip_osc_8_esc,
                    else => {},
                },
                .skip_osc_8_esc => switch (byte) {
                    '\\' => self.state = .ground,
                    0x1b => {},
                    else => self.state = .skip_osc_8,
                },
            }
        }
        return self.output.items;
    }

    fn flushPending(self: *Osc8Stripper, alloc: std.mem.Allocator) !void {
        try self.output.appendSlice(alloc, self.pending.items);
        self.pending.clearRetainingCapacity();
        self.state = .ground;
    }
};

test "Osc8Stripper strips split hyperlinks" {
    const chunks = [_][]const u8{
        "\x1b]8;;file:///tmp/very-long-path\x1b\\hel",
        "lo\x1b]8;;\x1b\\!",
    };
    try expectStripped(&chunks, "hello!");
}

test "Osc8Stripper preserves non-hyperlink escape sequences" {
    const chunks = [_][]const u8{
        "\x1b]0;title\x1b\\",
        "\x1b[31mred\x1b[0m",
    };
    try expectStripped(&chunks, "\x1b]0;title\x1b\\\x1b[31mred\x1b[0m");
}

test "Osc8Stripper reads UTF-8 bytes that look like 8-bit controls as text" {
    const chunks = [_][]const u8{
        "\x1b]8;;file:///tmp/\xe6\x9c\xac.txt\x1b\\book\x1b]8;;\x1b\\",
        " said \xe2\x80\x9d8;ok",
    };
    try expectStripped(&chunks, "book said \xe2\x80\x9d8;ok");
}

fn expectStripped(chunks: []const []const u8, expected: []const u8) !void {
    var stripper = Osc8Stripper{};
    defer stripper.deinit(std.testing.allocator);
    var actual = std.ArrayList(u8).empty;
    defer actual.deinit(std.testing.allocator);
    for (chunks) |chunk| {
        try actual.appendSlice(std.testing.allocator, try stripper.strip(std.testing.allocator, chunk));
    }
    try std.testing.expectEqualStrings(expected, actual.items);
}
