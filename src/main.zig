const std = @import("std");
const TorrentFile = @import("TorrentFile.zig");
const DataFile = @import("DataFile.zig");
const FileManager = @import("FileManager.zig");
const consts = @import("consts.zig");
const MAX_PATH = consts.MAX_PATH;
const MAX_FILE_SIZE = consts.MAX_FILE_SIZE;

const os = std.os;

var filename: ?[]const u8 = undefined;
pub fn main(init: std.process.Init) !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    const allocator = gpa.allocator();
    const io = init.io;
    var managed_files: std.ArrayList(FileManager) = .empty;

    var cwd: [MAX_PATH]u8 = @splat(0);
    var t_dir: [MAX_PATH]u8 = @splat(0);
    var f_dir: [MAX_PATH]u8 = @splat(0);
    var t_dirname = "./torrents".*;
    var f_dirname = "./files".*;
    const count = os.linux.getcwd(&cwd, cwd.len);
    std.mem.copyForwards(u8, t_dir[0..count], cwd[0..count]);
    std.mem.copyForwards(u8, f_dir[0..count], cwd[0..count]);
    std.mem.copyForwards(u8, t_dir[count..], t_dirname[0..]);
    std.mem.copyForwards(u8, f_dir[count..], f_dirname[0..]);

    // open directory and list contents
    var dir = try std.Io.Dir.cwd().openDir(io, ".", .{ .iterate = true });
    defer dir.close(io);
    var dir_iter = dir.iterate();
    var i: usize = 1;
    while (try dir_iter.next(io)) |contents| {
        std.log.info("cwd contents: {s}", .{ contents.name });
    }

    var torrents_dir: std.Io.Dir = try std.Io.Dir.cwd().openDir(io, t_dirname[0..], .{ .iterate = true });
    var t_iter = torrents_dir.iterate();
    std.log.info("Contents of '/torrents':", .{});
    while (try t_iter.next(io)) |u_entry| : (i += 1) {
        if (u_entry.kind == .file and std.mem.endsWith(u8, u_entry.name, ".torrent")) {
            std.log.info("{d}.\t{s}", .{ i, u_entry.name });
            // create TorrentFile
            const t_buf = try torrents_dir.readFileAlloc(
                io,
                u_entry.name,
                allocator,
                std.Io.Limit.limited(MAX_FILE_SIZE)
            );
            const t_file = try TorrentFile.init(allocator, t_buf[0..]);

            // create DataFiles
            var d_files: std.ArrayList(DataFile) = .empty;
            for (t_file.files.items) |u_file| {
                const d_file = try DataFile.init(io, allocator, f_dirname[0..], u_file, t_file.pieces, t_file.piece_length); 
                try d_files.append(allocator, d_file);
            }

            // create FileManager
            const f_mgr = FileManager{
                .io = io,
                .allocator = allocator,
                .peer_id = try FileManager.generate_peer_id(io),
                .t_file = t_file,
                .d_files = d_files,
            };
            std.log.debug("\n{f}", .{f_mgr});
            try managed_files.append(allocator, f_mgr);
        }
    }
    std.log.info("Loaded Torrent Files: {d}", .{managed_files.items.len});
    var index: u32 = 0;
    // while (true)
    {
        // iterate through all f_mgrs and process connections (dl/ul files)
        const slots: []ConnectOutcome = try allocator.alloc(ConnectOutcome, managed_files.items.len);
        defer allocator.free(slots);
        var select: std.Io.Select(ConnectOutcome) = .init(io, slots);
        for (managed_files.items) |*f_mgr| {
            if (f_mgr.get_peer_count() == 0) {
                select.async(.complete, FileManager.beginTorrent, .{f_mgr});
            }


            if (index < managed_files.items.len - 1) {
                index += 1;
            } else {
                index = 0;
            }
        }
        const connect_outcome = select.await() catch |err| ConnectOutcome{
           .complete = err, 
        };
        std.log.err("{!}", .{connect_outcome.complete});
    }
}

const ConnectOutcome = union(enum) {
    complete: anyerror!void
};
