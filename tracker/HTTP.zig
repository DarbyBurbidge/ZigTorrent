const std = @import("std");
const bencode = @import("bencode");

const structs = @import("structs.zig");
const consts = @import("consts.zig");
const utils = @import("utils.zig");
const HASH_LEN = consts.HASH_LEN;
const TrackerResponse = structs.TrackerResponse;

pub fn buildResponseStruct(allocator: std.mem.Allocator, buf: []u8) !TrackerResponse {
    var peers: std.ArrayList(std.Io.net.IpAddress) = .empty;
    var interval: u32 = 0;
    const tree = try bencode.ValueTree.parse(buf, allocator);
    if (bencode.mapLookup(tree.root.Map, "interval")) |t_interval| {
        interval = @intCast(t_interval.Integer);
        std.log.debug("Interval", .{});
    }
    if (bencode.mapLookup(tree.root.Map, "peers")) |t_peers| {
        const num_peers = t_peers.String.len / 6;
        std.log.debug("Peers: {}\n", .{num_peers});
        for (0..num_peers) |i| {
            const peer_idx = i * 6;
            const ip = t_peers.String[peer_idx..(peer_idx + 4)];
            const port = t_peers.String[(peer_idx + 4)..(peer_idx + 6)];
            const peer: std.Io.net.Ip4Address = .{
                .bytes = @bitCast(std.mem.readInt(u32, ip[0..4], .big)),
                .port = std.mem.readInt(u16, port[0..2], .big),
            };
            std.log.debug("\tIp: {d}.{d}.{d}.{d:<4}\tPort: {d}\n", .{peer.bytes[0], peer.bytes[1], peer.bytes[2], peer.bytes[3], peer.port});
            try peers.append(allocator, std.Io.net.IpAddress{ .ip4 = peer });
        }
    }
    return TrackerResponse{ .interval = interval, .peers = peers };
}

fn freeResponse(allocator: std.mem.Allocator, t_response: TrackerResponse) void {
    allocator.free(t_response.peers);
}

// TODO: use std.Uri and format to produce corrent string
pub fn createRequestSlice(allocator: std.mem.Allocator, host: []const u8, params: TrackerQuery) ![]u8 {
    const query = try std.fmt.allocPrint(allocator, "?info_hash={s}&peer_id={s}&port={}&uploaded={}&downloaded={}&compact={}&left={}", .{ params.info_hash, params.peer_id, params.port, params.uploaded, params.downloaded, params.compact, params.left });
    defer allocator.free(query);
    const request = try std.fmt.allocPrint(allocator, "{s}{s}", .{ host, query });
    return request;
}

const TrackerQuery = struct { info_hash: []u8, peer_id: []u8, port: u64, uploaded: u32, downloaded: u32, compact: u32, left: u64 };
