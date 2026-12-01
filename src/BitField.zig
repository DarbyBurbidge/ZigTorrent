const std = @import("std");

allocator: std.mem.Allocator,
field: []u8,

pub fn init(allocator: std.mem.Allocator, file_size: u32) !@This() {
    const b_field = try allocator.alloc(u8, file_size / 8);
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

pub fn print(self: @This()) void {
    for (self.field) |u_byte| {
        var bit_count: u8 = 0;
        for (0..8) |i| {
            if (u_byte >> @intCast(i) & 1 == 1) {
                bit_count += 1;
            }
        }
        std.debug.print("{}", .{ bit_count });
    }
    std.debug.print("\n", .{});
}

pub fn is_complete(self: @This()) bool {
    for (self.field) |u_byte| {
        if (u_byte != 255) {
            return false;
        }
    }
    return true;
}
