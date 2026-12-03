const std = @import("std");
const assert = std.debug.assert;

const bencode = @import("bencode");
const utils = @import("./utils.zig");
const consts = @import("./consts.zig");
const includes = utils.includes_substr;
const array_len = utils.arr_len;
const MAX_FILE_SIZE = consts.MAX_FILE_SIZE;
const HASH_LEN = consts.HASH_LEN;

allocator: std.mem.Allocator,

announce: std.ArrayList([]const u8),
comment: []u8,
creation_date: u64,
info_hash: [HASH_LEN]u8,
files: std.ArrayList(InfoFile),
length: u64,
name: []u8,
piece_length: u64,
pieces: [][HASH_LEN]u8,

const InfoFile = struct {
    path: []u8,
    length: u64,
};

pub fn init(allocator: std.mem.Allocator, f_buf: []u8) !@This() {
    var announce: std.ArrayList([]const u8) = .empty;
    var comment: []u8 = undefined;
    var creation_date: u64 = undefined;
    var info_hash: [HASH_LEN]u8 = @splat(0);
    var files: std.ArrayList(InfoFile) = .empty;
    var length: u64 = 0;
    var name: []u8 = undefined;
    var piece_length: u64 = undefined;
    var pieces: [][HASH_LEN]u8 = undefined;
    // allocation
    // begin parse
    var tree = try bencode.ValueTree.parse(f_buf, allocator);
    defer tree.deinit();
    if (bencode.mapLookup(tree.root.Map, "announce")) |t_announce| {
        try announce.append(allocator, try allocator.dupe(u8, t_announce.String[0..]));
        //std.debug.print("Announce: {s}\n", .{t_announce.String});
        if (bencode.mapLookup(tree.root.Map, "announce-list")) |t_announce_list| {
            for (t_announce_list.Array.items) |item| {
                for (item.Array.items) |entry| {
                    //std.debug.print("Announce: {s}\n", .{entry.String[0..]});
                    try announce.append(allocator, try allocator.dupe(u8, entry.String[0..]));
                    //std.debug.print("Announce: {any}\n", .{announce});
                }
            }
        }
    }
    if (bencode.mapLookup(tree.root.Map, "comment")) |t_comment| {
        //std.debug.print("comment: {s}\n", .{t_comment.String});
        comment = try allocator.dupe(u8, t_comment.String[0..]);
    }
    if (bencode.mapLookup(tree.root.Map, "creation date")) |t_date| {
        creation_date = @intCast(t_date.Integer);
    }
    if (bencode.mapLookup(tree.root.Map, "info")) |t_info| {
        var t_info_str: [MAX_FILE_SIZE]u8 =  @splat(0);
        var stream = std.Io.Writer.fixed(&t_info_str);
        var s_substr = "4:info".*;
        var e_substr = "8:url-list".*;
        const s_idx = includes(f_buf, &s_substr) + s_substr.len;
        var e_idx = includes(f_buf, &e_substr);
        if (e_idx < 0) {
            e_idx = @as(i64, @intCast(f_buf.len)) - 1;
        }
        if (s_idx > 0 and e_idx > 0) {
            const write_len = try stream.write(f_buf[@intCast(s_idx)..@intCast(e_idx)]);
            std.crypto.hash.Sha1.hash(t_info_str[0..write_len], &info_hash, .{});
        }
        if (bencode.mapLookup(t_info.Map, "files")) |info_files| {
            for (info_files.Array.items) |file| {
                var ifile = InfoFile{
                    .path = undefined,
                    .length = 0,
                };
                if (bencode.mapLookup(file.Map, "path")) |file_path| {
                    ifile.path = try allocator.alloc(u8, consts.MAX_PATH);
                    @memset(ifile.path, 0);
                    var path_idx: u32 = 0;
                    for (file_path.Array.items) |path_segment| {
                        std.mem.copyForwards(u8, ifile.path[path_idx..], path_segment.String);
                        path_idx += @intCast(path_segment.String.len);
                    }
                }
                if (bencode.mapLookup(file.Map, "length")) |file_length| {
                    //std.debug.print("{d}\n", .{file_length.Integer});
                    ifile.length = @intCast(file_length.Integer);
                    length += @intCast(file_length.Integer);
                }
                if (!std.mem.allEqual(u8, ifile.path, 0) and ifile.length != 0) {
                    try files.append(allocator, ifile);
                }
            }
        } else if (bencode.mapLookup(t_info.Map, "length")) |info_length| {
            length = @intCast(info_length.Integer);
        }
        if (bencode.mapLookup(t_info.Map, "name")) |info_name| {
            name = try allocator.dupe(u8, info_name.String[0..]);
        }
        if (bencode.mapLookup(t_info.Map, "piece length")) |info_p_length| {
            piece_length = @intCast(info_p_length.Integer);
        }
        if (bencode.mapLookup(t_info.Map, "pieces")) |info_pieces| {
            const num_pieces = info_pieces.String.len / HASH_LEN;
            assert(info_pieces.String.len == num_pieces * HASH_LEN);
            pieces = try allocator.alloc([HASH_LEN]u8, num_pieces);
            for (0..num_pieces) |hash_idx| {
                for (0..HASH_LEN) |byte_idx| {
                    pieces[hash_idx][byte_idx] = info_pieces.String[hash_idx * HASH_LEN + byte_idx];
                }
            }
        }
    }
    return @This(){
        .allocator = allocator, 
        .announce = announce,
        .comment = comment[0..],
        .creation_date = creation_date,
        .info_hash = info_hash,
        .files = files,
        .length = length,
        .name = name[0..],
        .piece_length = piece_length,
        .pieces = pieces[0..][0..],
    };
}

pub fn deinit(self: *@This()) void {
    self.announce.deinit(self.allocator);
    self.* = undefined;
}

pub fn print(self: *const @This()) void {
    std.debug.print("Torrent File Details:\n\tAnnounce:", .{});
    for (self.announce.items) |u_announce| {
        if (self.announce.items.len > 1) {
            std.debug.print("\n\t\t", .{}); 
        } else {
            std.debug.print(" ", .{}); 
        }
        std.debug.print("{s}", .{u_announce});
    }
    std.debug.print("\n\tCreation Date: {d}\n\tInfo Hash: {x}\n\tFiles:\n", .{self.creation_date, self.info_hash});
    for (self.files.items) |u_file| {
        std.debug.print("\t\tPath: {s}, Length: {d}\n", .{u_file.path, u_file.length});
    }

    std.debug.print("\tLength: {d}\n\tName: {s}\n\tPiece Length: {d}\n", .{ self.length, self.name, self.piece_length}); 
}
