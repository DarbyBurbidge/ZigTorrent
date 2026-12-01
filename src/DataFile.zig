const std = @import("std");

const BitField = @import("BitField.zig");
const consts = @import("./consts.zig");
const MAX_FILE_SIZE = consts.MAX_FILE_SIZE;

allocator: std.mem.Allocator,
name: []u8,
path: []u8,
buffer: []u8,
bitfield: BitField,

pub fn init(io: std.Io, allocator: std.mem.Allocator, name: []u8, path: []u8) !@This() {
    var data_file_dir: std.Io.Dir = try std.Io.Dir.cwd().openDir(
        io,
        path,
        .{ .iterate = true }
    );
    var d_file_open = try data_file_dir.createFile(
        io,
        name,
        .{
            .read = true,
            .truncate = false
        }
    );
    defer d_file_open.close(io);
    
    const buffer = try allocator.alloc(u8, MAX_FILE_SIZE);
    @memset(buffer, 0);
    return @This(){
        .allocator = allocator,
        .name = name,
        .path = path,
        .buffer = buffer,
        .bitfield = try BitField.init(allocator, 64),
    };
}

pub fn deinit(self: *@This()) void {
    self.allocator.free(self.buffer);
    self.allocator.free(self.bitfield.field);
    self.* = undefined;
}

pub fn print(self: @This()) void {
    std.debug.print("Data File Details:\n\tName: {s}\n\tPath: {s}\n", .{self.name, self.path});
    std.debug.print("\tBitfield: ", .{});
    self.bitfield.print();
}

pub fn is_complete(self: @This()) bool {
    self.bitfield.is_complete();
}
