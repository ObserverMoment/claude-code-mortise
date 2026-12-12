//! Claude Mortise's local change, in its own file so a zmx upgrade stays a plain copy.
const std = @import("std");

/// Holds the OSC 3008 sequences a session emits while no tail client is connected.
/// Broadcast output reaches only connected clients and the reattach snapshot
/// carries screen state alone, so without this a signal written while the app
/// that reads them is closed (an agent hook's presence event or message) is gone for good.
pub const HeldSignals = struct {
    /// Longest sequence kept; a terminal discards anything near this size anyway.
    pub const max_sequence_len = 4096;
    /// Cap on what is held for the next tail client; the oldest sequences go first.
    /// Half of the Swift frame decoder's 1 MiB limit, so the replay plus a title always fits one frame.
    pub const max_pending_len = 512 * 1024;

    const prefix = "\x1b]3008;";

    pending: std.ArrayList(u8) = .empty,
    partial: std.ArrayList(u8) = .empty,

    pub fn deinit(self: *HeldSignals, alloc: std.mem.Allocator) void {
        self.pending.deinit(alloc);
        self.partial.deinit(alloc);
    }

    /// Scans PTY output for complete OSC 3008 sequences and keeps them
    /// verbatim. A sequence may span calls.
    pub fn feed(self: *HeldSignals, alloc: std.mem.Allocator, data: []const u8) !void {
        for (data) |byte| {
            if (self.partial.items.len == 0) {
                if (byte == 0x1b) try self.partial.append(alloc, byte);
                continue;
            }
            const previous = self.partial.items[self.partial.items.len - 1];
            const in_body = self.partial.items.len >= prefix.len;
            try self.partial.append(alloc, byte);
            if (!in_body) {
                if (byte != prefix[self.partial.items.len - 1]) self.restart(byte);
            } else if (byte == 0x07 or (previous == 0x1b and byte == '\\')) {
                try self.keep(alloc);
            } else if (previous == 0x1b) {
                // The escape that broke this sequence may open the next one.
                self.restart(previous);
                if (byte == prefix[1]) self.partial.appendAssumeCapacity(byte) else self.restart(byte);
            } else if (self.partial.items.len > max_sequence_len) {
                self.restart(byte);
            }
        }
    }

    /// Forgets a sequence left half-read, so the next unread stretch starts clean.
    pub fn dropPartial(self: *HeldSignals) void {
        self.partial.clearRetainingCapacity();
    }

    pub fn clear(self: *HeldSignals) void {
        self.pending.clearRetainingCapacity();
        self.partial.clearRetainingCapacity();
    }

    fn restart(self: *HeldSignals, byte: u8) void {
        self.partial.clearRetainingCapacity();
        if (byte == 0x1b) self.partial.appendAssumeCapacity(byte);
    }

    fn keep(self: *HeldSignals, alloc: std.mem.Allocator) !void {
        defer self.partial.clearRetainingCapacity();
        try self.pending.appendSlice(alloc, self.partial.items);
        while (self.pending.items.len > max_pending_len) {
            const next = std.mem.indexOfPos(u8, self.pending.items, 1, prefix) orelse self.pending.items.len;
            self.pending.replaceRangeAssumeCapacity(0, next, &.{});
        }
    }
};

test "HeldSignals: keeps OSC 3008 sequences and drops other output" {
    var signals: HeldSignals = .{};
    defer signals.deinit(std.testing.allocator);
    try signals.feed(
        std.testing.allocator,
        "text\x1b[2J\x1b]3008;start=claude;event=idle\x1b\\\x1b]0;title\x07more" ++
            "\x1b]3008;start=claude;kind=mail;id=1;seq=1;total=1;body=QQ==\x07",
    );
    try std.testing.expectEqualStrings(
        "\x1b]3008;start=claude;event=idle\x1b\\" ++
            "\x1b]3008;start=claude;kind=mail;id=1;seq=1;total=1;body=QQ==\x07",
        signals.pending.items,
    );
}

test "HeldSignals: joins a sequence split across reads" {
    var signals: HeldSignals = .{};
    defer signals.deinit(std.testing.allocator);
    const sequence = "\x1b]3008;start=claude;kind=mail;id=1;seq=2;total=4;body=QUJD\x1b\\";
    for (sequence) |byte| try signals.feed(std.testing.allocator, &.{byte});
    try std.testing.expectEqualStrings(sequence, signals.pending.items);
}

test "HeldSignals: a broken sequence does not swallow the next one" {
    var signals: HeldSignals = .{};
    defer signals.deinit(std.testing.allocator);
    try signals.feed(std.testing.allocator, "\x1b]3008;start=claude;event=bu\x1b]3008;start=claude;event=idle\x1b\\");
    try std.testing.expectEqualStrings("\x1b]3008;start=claude;event=idle\x1b\\", signals.pending.items);
}

test "HeldSignals: drops a sequence past the length cap" {
    var signals: HeldSignals = .{};
    defer signals.deinit(std.testing.allocator);
    try signals.feed(std.testing.allocator, "\x1b]3008;");
    const oversized: [HeldSignals.max_sequence_len]u8 = @splat('x');
    try signals.feed(std.testing.allocator, &oversized);
    try signals.feed(std.testing.allocator, "\x07\x1b]3008;start=claude;event=idle\x07");
    try std.testing.expectEqualStrings("\x1b]3008;start=claude;event=idle\x07", signals.pending.items);
}

test "HeldSignals: dropPartial forgets a half-read sequence" {
    var signals: HeldSignals = .{};
    defer signals.deinit(std.testing.allocator);
    try signals.feed(std.testing.allocator, "\x1b]3008;start=claude;event=");
    signals.dropPartial();
    try signals.feed(std.testing.allocator, "idle\x07");
    try std.testing.expectEqualStrings("", signals.pending.items);
}

test "HeldSignals: evicts the oldest sequences past the pending cap" {
    var signals: HeldSignals = .{};
    defer signals.deinit(std.testing.allocator);
    const body: [4000]u8 = @splat('x');
    const filler = "\x1b]3008;" ++ body ++ "\x07";
    const count = HeldSignals.max_pending_len / filler.len + 1;
    for (0..count) |_| try signals.feed(std.testing.allocator, filler);
    const last = "\x1b]3008;start=claude;event=idle\x07";
    try signals.feed(std.testing.allocator, last);
    try std.testing.expect(signals.pending.items.len <= HeldSignals.max_pending_len);
    try std.testing.expect(std.mem.startsWith(u8, signals.pending.items, "\x1b]3008;"));
    try std.testing.expect(std.mem.endsWith(u8, signals.pending.items, last));
}
