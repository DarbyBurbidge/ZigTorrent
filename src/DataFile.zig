const std = @import("std");

const BitField = @import("BitField.zig");
const consts = @import("./consts.zig");
const MAX_FILE_SIZE = consts.MAX_FILE_SIZE;
const HASH_LEN = consts.HASH_LEN;

allocator: std.mem.Allocator,
name: []u8,
path: []u8,
bitfield: BitField,

pub fn init(io: std.Io, allocator: std.mem.Allocator, name: []u8, path: []u8, pieces: [][HASH_LEN]u8, piece_length: u64) !@This() {
    return @This(){
        .allocator = allocator,
        .name = name,
        .path = path,
        .bitfield = try build_bitfield_from_file(io, allocator, name, path, pieces, piece_length),
    };
}

pub fn build_bitfield_from_file(io: std.Io, allocator: std.mem.Allocator, name: []u8, path: []u8, pieces: [][HASH_LEN]u8, piece_length: u64) !BitField {
    var bitfield = try BitField.init(allocator, pieces.len);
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
    if (try d_file_open.length(io) == 0) {
        //return bitfield;
    }
    const read_buf = try allocator.alloc(u8, piece_length);
    defer allocator.free(read_buf);
    for (0..bitfield.field.len) |byte_idx| {
        for (0..8) |bit_idx| {
            @memset(read_buf, 0);
            const piece_idx = (8 * byte_idx + bit_idx);
            // read piece_length at piece_idx
            // if exists flip corresponding bit in bitfield
            const r_bytes = try d_file_open.readPositionalAll(io, read_buf, piece_idx * piece_length);
            if (r_bytes > 0) {
                var hash_buf: [HASH_LEN]u8 = @splat(0);
                std.crypto.hash.Sha1.hash(read_buf, &hash_buf, .{});
                if (std.mem.eql(u8, &pieces[piece_idx], &hash_buf)) {
                    bitfield.setPiece(piece_idx);
                }
            }
        }
    }
    bitfield.print();
    return bitfield;
}

pub fn deinit(self: *@This()) void {
    self.allocator.free(self.bitfield.field);
    self.* = undefined;
}

pub fn print(self: @This()) void {
    std.debug.print("Data File Details:\n\tName: {s}\n\tPath: {s}\n", .{self.name, self.path});
}

pub fn is_complete(self: @This()) bool {
    self.bitfield.is_complete();
}
