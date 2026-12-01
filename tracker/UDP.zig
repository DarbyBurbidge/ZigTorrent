const std = @import("std");

const structs = @import("structs.zig");
const consts = @import("consts.zig");
const utils = @import("utils.zig");
const TrackerResponse = structs.TrackerResponse;
const HASH_LEN = consts.HASH_LEN;
const resolve_addr_from_uri = utils.resolve_addr_from_uri;

// magic constants as per bep_0015 @ https://www.bittorrent.org/beps/bep_0015.html
const PROTOCOL_ID = std.mem.nativeToBig(u64, 0x41727101980);
const CONNECT_ACTION = std.mem.nativeToBig(u32, 0);
const ANNOUNCE_ACTION = std.mem.nativeToBig(u32, 1);

pub fn create_connect_request(io: std.Io) ConnectRequest {
    return ConnectRequest{
        .transaction_id = std.mem.nativeToBig(u32, generate_transaction_id(io)),
    };
}

pub fn parse_connect_response(msg: std.Io.net.IncomingMessage) ConnectResponse {
    for (msg.data[8..16]) |byte| {
        std.debug.print("{b:0>8} ", .{byte});
    }
    std.debug.print("\n", .{});
    return ConnectResponse{
        .action = std.mem.readInt(u32, msg.data[0..4], .big),
        .transaction_id = std.mem.readInt(u32, msg.data[4..8], .big),
        .connection_id = std.mem.readInt(u64, msg.data[8..16], .big),
    };
}

pub fn create_announce_request(io: std.Io, connection_id: u64, info_hash: [HASH_LEN]u8, peer_id: [HASH_LEN]u8, downloaded: u64, left: u64, uploaded: u64, listen_port: u16) AnnounceRequest {
    return AnnounceRequest{
        .connection_id = std.mem.nativeToBig(u64, connection_id),
        .transaction_id = std.mem.nativeToBig(u32, generate_transaction_id(io)),
        .info_hash = info_hash,
        .peer_id = peer_id,
        .downloaded = std.mem.nativeToBig(u64, downloaded),
        .left = std.mem.nativeToBig(u64, left),
        .uploaded = std.mem.nativeToBig(u64, uploaded),
        .port = std.mem.nativeToBig(u16, listen_port),
    };
}

pub fn parse_announce_response(allocator: std.mem.Allocator, msg: std.Io.net.IncomingMessage) !AnnounceResponse {
    var peers: std.ArrayList(std.Io.net.IpAddress) = .empty;
    const start: i32 = 20;
    const num_peers = (msg.data.len - start) / 6; // assuming ipv4
    for (0..num_peers) |i| {
        const idx = i * 6;
        const ip = std.mem.readInt(u32, msg.data[idx..][0..4], .big);
        const port = std.mem.readInt(u16, msg.data[(idx + 4)..][0..2], .big);
        const peer = std.Io.net.Ip4Address{
            .bytes = @bitCast(ip),
            .port = port,
        };
        std.debug.print("Peer:\n\tIp: {s}, Port: {d}\n", .{peer.bytes, peer.port});
        try peers.append(allocator, std.Io.net.IpAddress{
            .ip4 = peer,
        });
    }
    
    return AnnounceResponse{
        .action = std.mem.readInt(u32, msg.data[0..4], .big),
        .transaction_id = std.mem.readInt(u32, msg.data[4..8], .big),
        .interval = std.mem.readInt(u32, msg.data[8..12], .big),
        .leechers = std.mem.readInt(u32, msg.data[12..16], .big),
        .seeders = std.mem.readInt(u32, msg.data[16..20], .big),
        .peers = peers,
    };
}

pub fn generate_transaction_id(io: std.Io) u32 {
    var seed: u64 = undefined;
    std.Io.random(io, std.mem.asBytes(&seed));
    var prng = std.Random.DefaultPrng.init(seed);
    return prng.random().int(u32);
}

const ConnectRequest = struct {
    protocol_id: u64 = PROTOCOL_ID,
    action: u32 = CONNECT_ACTION,
    transaction_id: u32,
};

pub const ConnectResponse = struct {
    action: u32,
    transaction_id: u32,
    connection_id: u64,
};

const AnnounceRequest = struct {
    connection_id: u64,
    action: u32 = ANNOUNCE_ACTION, // big endian in definition
    transaction_id: u32,
    info_hash: [HASH_LEN]u8,
    peer_id: [HASH_LEN]u8,
    downloaded: u64,
    left: u64,
    uploaded: u64,
    event: u32 = 0, // 0: none, 1: completed, 2: started, 3: stopped
    ip_address: u32 = 0, // 0 
    key: u32 = 0,
    num_want: i32 = std.mem.nativeToBig(i32, -1), // -1
    port: u16,
};

const AnnounceResponse = struct {
    action: u32, // 1
    transaction_id: u32,
    interval: u32,
    leechers: u32,
    seeders: u32,
    peers: std.ArrayList(std.Io.net.IpAddress),
};

pub const ConnectionState = enum {
    connect,
    announce,
};
