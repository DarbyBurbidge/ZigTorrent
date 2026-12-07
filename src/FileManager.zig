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

pub fn format(self: @This(), writer: *std.Io.Writer) !void {
    try writer.print("File Manager:\n", .{});
    try writer.print("\tPeer Id: {x}\n", .{self.peer_id});
    try writer.print("{f}", .{self.t_file}); 
    for (self.d_files.items) |d_file| {
        try writer.print("{f}", .{d_file});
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


const TrackerOutcome = union(enum) {
    complete: anyerror!Tracker.TrackerResponse,
};


pub fn beginTorrent(self: *@This()) !void {
    var responses: std.ArrayList(Tracker.TrackerResponse) = .empty;

    // contact trackers
    const slots: []TrackerOutcome = try self.allocator.alloc(TrackerOutcome, self.t_file.announce.items.len);
    defer self.allocator.free(slots);
    var select: std.Io.Select(TrackerOutcome) = .init(self.io, slots);
    for (self.t_file.announce.items) |u_announce| {
        select.async(.complete, Tracker.contactTracker, .{
            self.allocator,
            self.io,
            u_announce,
            self.peer_id,
            self.t_file.info_hash,
            self.t_file.total_length
        });
    }
    const outcome = select.await() catch |err| TrackerOutcome{
        .complete = err,
    };
    if (outcome.complete) |tracker_response| {
        try responses.append(self.allocator, tracker_response);
    } else |err| {
        std.log.err("Error Contacting Tracker: {}", .{err});
    }
    select.cancelDiscard();
    std.log.debug("Responses:", .{});
    for (responses.items) |u_response| {
        std.log.debug("\tInterval: {d}, Peers: {d}", .{ u_response.interval, u_response.peers.items.len });
    } else {
        std.log.warn("No Peers Found\n", .{});
    } 
}

pub fn get_peer_count(self: @This()) usize {
    return self.peer_list.items.len;
}
