const std = @import("std");

const BitField = @import("BitField.zig");
const consts = @import("./consts.zig");
const structs = @import("./structs.zig");
const FileInfo = structs.FileInfo;
const MAX_FILE_SIZE = consts.MAX_FILE_SIZE;
const HASH_LEN = consts.HASH_LEN;

allocator: std.mem.Allocator,
file_info: FileInfo,
//byte_segment: ByteSegment,
bitfield: BitField,

pub fn init(io: std.Io, allocator: std.mem.Allocator, path_root: []u8, file_info: FileInfo, pieces: [][HASH_LEN]u8, piece_length: u64) !@This() {
    return @This(){
        .allocator = allocator,
        .file_info = file_info,
        .bitfield = try build_bitfield_from_file(io, allocator, path_root, file_info, pieces, piece_length),
    };
}

pub fn build_bitfield_from_file(io: std.Io, allocator: std.mem.Allocator, path_root: []u8, file_info: FileInfo, pieces: [][HASH_LEN]u8, piece_length: u64) !BitField {
    var bitfield = try BitField.init(allocator, pieces.len);
    var dir_path: std.ArrayList(u8) = .empty;
    try dir_path.appendSlice(allocator, path_root);
    for (0..file_info.path.items.len - 1) |i| {
        try dir_path.appendSlice(allocator, std.fs.path.sep_str);
        try dir_path.appendSlice(allocator, file_info.path.items[i]);
    }
    defer dir_path.deinit(allocator);
    var data_file_dir: std.Io.Dir = try std.Io.Dir.cwd().createDirPathOpen(
        io,
        dir_path.items,
        .{}
    );
    std.debug.print("Path Created", .{});
    var d_file_open = try data_file_dir.createFile(
        io,
        file_info.path.items[file_info.path.items.len - 1],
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
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const allocator = fba.allocator();

    const path = std.fs.path.join(allocator, self.file_info.path.items) catch |err| {
        std.debug.print("{}\n", .{err});
        return;
    };
    std.debug.print("Data File Details:\n\tName: {s}\n\tPath: {s}\n", .{self.file_info.path.items[self.file_info.path.items.len - 1], path});
}

pub fn is_complete(self: @This()) bool {
    self.bitfield.is_complete();
}
