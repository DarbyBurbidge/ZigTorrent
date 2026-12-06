const std = @import("std");

allocator: std.mem.Allocator,
field: []u8,

pub fn init(allocator: std.mem.Allocator, num_pieces: u64) !@This() {
    const b_field = try allocator.alloc(u8, @divCeil(num_pieces, 8));
    @memset(b_field, 0);
    return @This(){
        .allocator = allocator,
        .field = b_field,
    };
}

pub fn deinit(self: *@This()) void {
    self.allocator.free(self.field);
    self.* = undefined;
}

pub fn hasPiece(self: *@This(), index: u64) bool {
    const byte_index = index / 8;
    const offset = index % 8;
    if (byte_index < 0 or byte_index >= self.field.len) {
        return false;
    }
    return self.field[byte_index] >> @as(u32, @intCast(7 - offset)) & 1 != 0;
}

pub fn setPiece(self: *@This(), index: u64) void {
    const byte_index = index / 8;
    const offset = index % 8;
    if (byte_index < 0 or byte_index >= self.field.len) {
        return;
    }
    self.field[byte_index] |= @as(u8, @intCast(1)) << @intCast(7 - offset);
}

pub fn format(self: @This(), writer: *std.Io.Writer) !void {
    try writer.print("0x{x}", .{self.field});
}

pub fn is_complete(self: @This()) bool {
    for (self.field) |u_byte| {
        if (u_byte != 255) {
            return false;
        }
    }
    return true;
}
