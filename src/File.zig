const std = @import("std");
const tracker = @import("tracker");
const print = std.debug.print;
const RGen = std.Random.DefaultPrng;

const Torrent = @import("./Torrent.zig");
const BitField = @import("./BitField.zig").BitField;
const TrackerResponse = tracker.TrackerResponse;
const Peer = @import("./Peer.zig").Peer;
const initConn = @import("./Peer.zig").initConn;
const contactTracker = tracker.contactTracker;
const consts = @import("./consts.zig");
const containsHttp = @import("./utils.zig").containsHttp;
const MAX_FILE_SIZE = consts.MAX_FILE_SIZE;
const MAX_PATH = consts.MAX_PATH;
const HASH_LEN = consts.HASH_LEN;
const FILE_DIR = consts.FILE_DIR;
const TOR_DIR = consts.TOR_DIR;

pub const FileManager = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    peer_id: [HASH_LEN]u8,
    t_file: Torrent.TorrentFile,
    f_file: std.Io.File.Stat,
    f_buf: []u8,
    b_field: BitField,
    t_mtx: std.Io.Mutex,
    peers: std.ArrayList(Peer),
    p_threads: std.ArrayList(std.Thread),

    pub fn init(allocator: std.mem.Allocator, io: std.Io, t_dir: std.Io.Dir, t_file: std.Io.Dir.Entry) !FileManager {
        var t_buf = [_]u8{0}**(MAX_FILE_SIZE);
        var ot_file = try t_dir.openFile(io, t_file.name, .{ .mode = .read_only });
        defer ot_file.close(io);
        var f_reader: std.Io.File.Reader = ot_file.reader(io, &t_buf);
        const reader = &f_reader.interface;
        const bytes_r = try reader.readSliceShort(&t_buf);
        const t_obj = try Torrent.parseTorrentFile(t_buf[0..bytes_r], allocator);
        const f_stat = try setDestFile(io, t_obj.name);
        const peer_id = try setPeerId(io);
        return FileManager{
            .allocator = allocator,
            .io = io,
            .peer_id = peer_id,
            .t_file = t_obj,
            .f_file = f_stat,
            .f_buf = try allocator.alloc(u8, t_obj.length),
            .b_field = BitField{
                .field = try allocator.alloc(u8, t_obj.length),
            },
            .t_mtx = .init,
            .peers = .empty,
            .p_threads = .empty,
        };
    }

    // get stat of file, if it doesn't exist, create it
    fn setDestFile(io: std.Io, name: []u8) !std.Io.File.Stat {
        var path_buf = [_]u8{0}**MAX_PATH;
        const path_slice = try std.fmt.bufPrint(
            &path_buf,
            "./files/{s}",
            .{name},
        );
        std.debug.print("path: {s}\n", .{path_slice});
        const o_file = std.Io.Dir.cwd().createFile(
            io,
            path_slice,
            .{ .exclusive = true },
        );
        if (o_file) |u_o_file| {
            u_o_file.close(io);
        } else |err| {
            err catch {};
        }
        const f_stat = try std.Io.Dir.cwd().statFile(io, path_slice, .{});
        return f_stat;
    }

    fn setPeerId(io: std.Io) ![HASH_LEN]u8 {
        var peer_id = [_]u8{0}**HASH_LEN;
        var seed: u64 = undefined;
        std.Io.random(io, std.mem.asBytes(&seed));
        var prng = std.Random.DefaultPrng.init(seed);
        for (0..peer_id.len) |i| {
            peer_id[i] = prng.random().uintAtMost(u8, 255);
        }
        return peer_id;
    }

    const TrackerThread = struct { thread: std.Thread, response: *TrackerResponse };

    // initiate torrenting by contacting tracker
    // if it returns peers, add them to the list of peers and
    // stop looking if we have more than 30 peers
    pub fn beginTorrent(self: *@This()) !void {
        var t_threads: std.ArrayList(TrackerThread) = .empty;
        defer t_threads.deinit(self.allocator);
        var r_mtx: std.Io.Mutex = .init;
        var responses: []TrackerResponse = try self.allocator.alloc(TrackerResponse, self.t_file.announce.items.len);
        defer self.allocator.free(responses);

        for (self.t_file.announce.items, 0..) |u_announce, i| {
            responses[i] = TrackerResponse{
                .interval = 0,
                .peers = undefined,
            };
            if (containsHttp(u_announce)) {
                print("Contacting Tracker\n", .{});
                const maybe_thread: ?std.Thread = std.Thread.spawn(
                    .{},
                    contactTracker,
                    .{
                        self.allocator,
                        self.io,
                        u_announce,
                        &self.peer_id,
                        self.t_file.info_hash,
                        self.t_file.length,
                        &responses[i],
                        &r_mtx,
                    },
                ) catch undefined;
                if (maybe_thread) |thread| {
                    try t_threads.append(self.allocator, TrackerThread{
                        .thread = thread,
                        .response = &responses[i],
                    });
                }
            }
        }
        for (t_threads.items) |tracker_t| {
            tracker_t.thread.join();
            if (tracker_t.response.peers) |t_peers| {
                print("Tracker Responded\n", .{});
                // for each new peer, scan existing peers and only include if unique
                for (t_peers) |t_peer| {
                    var exists = true;
                    for (self.peers.items) |s_peer| {
                        for (0..t_peer.ip.len) |i| {
                            if (t_peer.ip[i] != s_peer.ip[i]) {
                                exists = false;
                            }
                        }
                    }
                    if (!exists or self.peers.items.len == 0) {
                        try self.peers.append(self.allocator, t_peer);
                    }
                }
            }
        }
        print("Gathered {} Peers\n", .{self.peers.items.len});
        try self.contactPeers();
    }

    // Spawn Peer Threads and start Peer Management
    fn contactPeers(self: *@This()) !void {
        //var threads = std.ArrayList(std.Thread).init(self.allocator);
        for (0..4) |i| {
            print("Initiating Peer Connection Manager: {x}, {}\n", .{ self.peers.items[i].ip, i });
            //const new_manager = try std.Thread.spawn(.{}, initConn, .{ &self.peers.items[i], self.peer_id, self.t_file.info_hash });
            initConn(&self.peers.items[i], self.peer_id, self.t_file.info_hash);
            //try threads.append(new_manager);
        }
        //for (threads.items) |thread| {
        //    thread.detach();
        //}

        //print("Threads Done\n", .{});
        try self.startDownload();
    }

    fn startDownload(self: *@This()) !void {
        var queue: std.ArrayList(PieceWork) = .empty;
        for (self.t_file.pieces, 0..) |piece, i| {
            try queue.append(self.allocator, PieceWork{
                .index = @intCast(i),
                .piece = null,
                .hash = piece,
                .length = @intCast(self.t_file.piece_length),
                .mtx = .init,
            });
        }
        for (0..self.peers.items.len) |_| {
            const len = self.peers.items.len - 1;
            if (self.peers.items[len].conn_stream) |_| {} else {
                _ = self.peers.orderedRemove(len);
            }
        }

        var work_done = false;
        //var best_peers = std.ArrayList(Peer).init(self.allocator);
        while (!work_done) {
            var p_threads: std.ArrayList(std.Thread) = .empty;
            for (0..4) |i| {
                if (self.peers.items[i].conn_stream) |_| {
                    print("still alive", .{});
                }
                if (i < queue.items.len) {
                    const work = &queue.items[i];
                    if (std.Thread.spawn(.{}, Peer.fetchPiece, .{ &self.peers.items[i], self.io, work })) |thread| {
                        try p_threads.append(self.allocator, thread);
                    } else |err| {
                        print("{}\n", .{err});
                    }
                }
            }
            for (p_threads.items) |thread| {
                thread.join();
            }
            for (queue.items, 0..) |item, i| {
                try queue.items[i].mtx.lock(self.io);
                if (item.piece) |piece| {
                    if (piece.len > 0) {
                        print("len: {}", .{piece.len});
                        var work = queue.orderedRemove(i);
                        try self.finishWork(&work);
                    }
                }
                queue.items[i].mtx.unlock(self.io);
            }
            if (queue.items.len == 0) {
                work_done = true;
            }
        }
        if (self.checkIntegrity()) {
            if (self.outPutFile()) {
                print("File Finished Downloading\n", .{});
            } else |err| {
                print("{}", .{err});
            }
        } else {
            print("Integrity Check Failed\n", .{});
        }
    }

    fn finishWork(self: *@This(), work: *PieceWork) !void {
        print("Finishing up\n", .{});
        try self.t_mtx.lock(self.io);
        print("Locking up\n", .{});
        const buf_idx = (work.index * work.length);
        if (work.piece) |piece| {
            if (buf_idx + piece.len < self.f_buf.len) {
                std.mem.copyForwards(u8, self.f_buf[buf_idx..(buf_idx + piece.len)], piece);
            } else {
                const clamp = self.f_buf.len - buf_idx;
                std.mem.copyForwards(u8, self.f_buf[buf_idx..(buf_idx + clamp)], piece[0..clamp]);
            }
        } else {
            // piece missing
        }
        self.b_field.setPiece(work.index);
        self.t_mtx.unlock(self.io);
        print("Unlocked\n", .{});
    }

    fn checkIntegrity(self: *@This()) bool {
        for (self.t_file.pieces, 0..) |piece_hash, i| {
            const piece_length = self.t_file.piece_length;
            const piece_idx = piece_length * i;
            var buf_hash = [_]u8{0}**HASH_LEN;
            std.crypto.hash.Sha1.hash(self.f_buf[piece_idx..(piece_idx + piece_length)], &buf_hash, .{});
            if (!std.mem.eql(u8, &buf_hash, &piece_hash)) {
                return false;
            }
        }
        return true;
    }

    fn outPutFile(self: *@This()) !void {
        _ = self;
        return;
    }
};

pub const PieceWork = struct {
    index: u32,
    piece: ?[]u8,
    hash: [HASH_LEN]u8,
    length: u32,
    mtx: std.Io.Mutex,
};
