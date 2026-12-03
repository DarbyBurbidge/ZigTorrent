const std = @import("std");

const TorrentFile = @import("TorrentFile.zig");
const DataFile = @import("DataFile.zig");
const BitField = @import("BitField.zig");
const Tracker = @import("tracker");
const Peer = @import("Peer.zig");

const consts = @import("consts.zig");
const utils = @import("utils.zig");
const HASH_LEN = consts.HASH_LEN;

io: std.Io,
allocator: std.mem.Allocator,

peer_id: [HASH_LEN]u8,
t_file: TorrentFile,
d_files: std.ArrayList(DataFile) = .empty,
peer_list: std.ArrayList(Peer) = .empty,
active_peer_list: std.ArrayList(Peer) = .empty,

pub fn print(self: @This()) void {
    std.debug.print("File Manager:\n", .{});
    std.debug.print("\tPeer Id: {s}\n", .{self.peer_id});
    self.t_file.print();
    for (self.d_files.items) |d_file| {
        d_file.print();
    }
}

pub fn is_complete(self: @This()) bool {
    for (self.d_files.items) |d_file| {
        if (!d_file.is_complete()) {
            return false;
        }
    }
    return true;
}

pub fn generate_peer_id(io: std.Io) ![HASH_LEN]u8 {
    var peer_id: [HASH_LEN]u8 = @splat(0);
    var seed: u64 = undefined;
    std.Io.random(io, std.mem.asBytes(&seed));
    var prng = std.Random.DefaultPrng.init(seed);
    for (0..peer_id.len) |i| {
        peer_id[i] = prng.random().uintAtMost(u8, 255);
    }
    return peer_id;
}


pub fn beginTorrent(self: *@This()) !void {
    var responses: std.ArrayList(Tracker.TrackerResponse) = .empty;

    for (self.t_file.announce.items) |u_announce| {
        const tracker_response = Tracker.contactTracker(
            self.allocator,
            self.io,
            u_announce,
            self.peer_id,
            self.t_file.info_hash,
            self.t_file.total_length
        ) catch continue;
        try responses.append(self.allocator, tracker_response);
    }
    std.debug.print("Responses:\n", .{});
    for (responses.items) |u_response| {
        if (u_response.peers.items.len > 0) {
            std.debug.print("\tInterval: {d}, Peers: {d}", .{ u_response.interval, u_response.peers.items.len });
        } else {
            std.debug.print("No Peers Found\n", .{});
        }
    }
}

pub fn get_peer_count(self: @This()) usize {
    return self.peer_list.items.len;
}
