const std = @import("std");
const net = std.net;
const os = std.os.linux;
const StreamServer = net.StreamServer;
const Address = net.Address;

const utils = @import("utils.zig");
const consts = @import("consts.zig");
const structs = @import("structs.zig");
pub const udp = @import("UDP.zig");
pub const http = @import("HTTP.zig");
const containsHTTP = utils.containsHTTP;
const containsUDP = utils.containsUDP;
const containsWSS = utils.containsWSS;
const isValid = utils.is_valid_uri_char;
const arr_len = utils.arr_len;
const includes = utils.includes;
const resolve_addr_from_uri = utils.resolve_addr_from_uri;
const TRACKER_PORT = consts.TRACKER_PORT;
const MAX_BUF_SIZE = consts.MAX_BUF_SIZE;
const HASH_LEN = consts.HASH_LEN;
pub const TrackerResponse = structs.TrackerResponse;

const stdout = std.io.getStdOut();


pub fn contactTracker(allocator: std.mem.Allocator, io: std.Io, tracker_uri: []const u8, peer_id: [HASH_LEN]u8, info_hash: [HASH_LEN]u8, length: u64) !TrackerResponse {
    const timeout_s: u32 = 15 * std.math.pow(u32, 2, 8);
    const timeout: std.Io.Timeout = .{
        .duration = .{
            .clock = .awake,
            .raw = .fromSeconds(timeout_s),
        },
    };
    if (containsHTTP(tracker_uri)) {
        std.log.info("Contacting Tracker via HTTP", .{});
        return contactTrackerHTTP(
            allocator,
            io,
            tracker_uri,
            peer_id,
            info_hash,
            length
        ) catch |err| {
            std.log.err("{}", .{err});
            try timeout.sleep(io);
            return error.Unreachable;
        };
    }
    if (containsUDP(tracker_uri)) {
        std.log.info("Contacting Tracker via UDP", .{});
        return contactTrackerUDP(
            allocator,
            io,
            tracker_uri,
            peer_id,
            info_hash,
            0,
            length,
            0,
            6881
        ) catch |err| {
            std.log.err("{}", .{err});
            try timeout.sleep(io);
            return error.Unreachable;
        };
    }
    if (containsWSS(tracker_uri)) {
        std.log.info("Contacting Tracker via WSS", .{});
        return contactTrackerWSS(
            allocator,
            io,
            tracker_uri,
            peer_id,
            info_hash,
            length
        ) catch |err| {
            std.log.err("{}", .{err});
            try timeout.sleep(io);
            return error.Unreachable;
        };
    }
    return error.Unreachable;
}

pub fn contactTrackerHTTP(allocator: std.mem.Allocator, io: std.Io, url: []const u8, peer_id: [HASH_LEN]u8, info_hash: [HASH_LEN]u8, length: u64) !TrackerResponse {
    var encoded_hash: [100]u8 = @splat(0);
    var hash_writer = std.Io.Writer.fixed(&encoded_hash);
    std.Uri.Component.percentEncode(&hash_writer, &info_hash, isValid) catch |err| {
        std.log.err("{}", .{err});
    };
    const h_encode_s: u64 = arr_len(&encoded_hash);
    var encoded_id: [100]u8 = @splat(0);
    var id_writer = std.Io.Writer.fixed(&encoded_id);
    std.Uri.Component.percentEncode(&id_writer, &peer_id, isValid) catch |err| {
        std.log.err("{}", .{err});
    };
    const id_encode_s: u64 = arr_len(&encoded_id);
    const port: u64 = 6881;
    const request = try http.createRequestSlice(allocator, url, .{ .info_hash = encoded_hash[0..h_encode_s], .peer_id = encoded_id[0..id_encode_s], .port = port, .uploaded = 0, .downloaded = 0, .compact = 1, .left = length });
    defer allocator.free(request);
    std.log.debug("Contacting Url: {s}", .{request});

    _ = try std.Uri.parse(request);
    var client = std.http.Client{ .allocator = allocator, .io = io };
    var response_body = std.Io.Writer.Allocating.init(allocator);

    // send request to tracker
    var response = try client.fetch(.{
        .location = .{ .url = request },
        .response_writer = &response_body.writer,
    });
    if (response.status.class() == .success) {
        const written = response_body.written();
        var peers = "5:peers".*;
        const peer_idx = includes(written, &peers);
        if (peer_idx > 0) {
            return try http.buildResponseStruct(allocator, written);
        }
        std.log.debug("{s}", .{written});
    } else {
        std.log.err("Request failed: {?s}", .{response.status.phrase()});
        return error.CouldNotContactTracker;
    }
    return error.TrackerResponseContainedNoPeers;
}

pub fn contactTrackerUDP(allocator: std.mem.Allocator, io: std.Io, url: []const u8, peer_id: [HASH_LEN]u8, info_hash: [HASH_LEN]u8, downloaded: u64, left: u64, uploaded: u64, listen_port: u16) !TrackerResponse {
    std.log.debug("UDP Uri: {s}", .{url});
    const uri = try std.Uri.parse(url);
    const addr = try utils.resolve_addr_from_uri(io, uri);
    const local_addr = try std.Io.net.IpAddress.parse("0.0.0.0", 0);
    var socket = try local_addr.bind(io, .{ .mode = .dgram });
    defer socket.close(io);
    std.log.info("Socket Bound for DGRAM", .{});

    // connect
    std.log.debug("Connecting to Address: {}", .{addr});
    var k: u32 = 0;
    var connection_state: udp.ConnectionState = .connect;
    var connection_id: u64 = 0;
    const connect_s: u32 = 120;
    const connect_timeout: std.Io.Timeout = .{
        .duration = .{
            .clock = .awake,
            .raw = .fromSeconds(connect_s),
        },
    };
    var connection_start: ?std.Io.Timestamp = null;
    while (k < 8) {
        if (connection_start) |start_time| {
            if (std.Io.Clock.now(.awake, io).toNanoseconds() > start_time.addDuration(connect_timeout.duration.raw).toNanoseconds()) {
                connection_state = .connect;
                connection_start = null;
            }
        }
        if (k > 0) {
            const backoff_s: u32 = 15 * std.math.pow(u32, 2, k);
            const backoff_timeout: std.Io.Timeout = .{
                .duration = .{
                    .clock = .awake,
                    .raw = .fromSeconds(backoff_s),
                },
            };
            try backoff_timeout.sleep(io);
        }
        const response_s: u32 = 15;
        const response_timeout: std.Io.Timeout = .{
            .duration = .{
                .clock = .awake,
                .raw = .fromSeconds(response_s),
            },
        };

        var response_buf: [MAX_BUF_SIZE]u8 = undefined;
        switch (connection_state) {
            .connect => {
                const connect_struct = udp.create_connect_request(io);
                socket.sendTimeout(io, &addr, &std.mem.toBytes(connect_struct), response_timeout) catch |err| {
                    std.log.err("Error Sending Connect Request: {}", .{err});
                    k += 1;
                    continue;
                };
                std.log.info("Connection Message Sent", .{});
                const connect_response_msg = socket.receiveTimeout(io, &response_buf, response_timeout) catch |err| {
                    std.log.err("Error Receiving Connect Response: {}", .{err});
                    k += 1;
                    continue;
                };
                std.log.info("Connection Response Received", .{});
                const connect_response = udp.parse_connect_response(connect_response_msg);
                std.log.debug("got {d} bytes:\n\tAction: {d}\n\tTransaction ID: {d}\n\tConnection ID: {d}\n", .{ connect_response_msg.data.len, connect_response.action, connect_response.transaction_id, connect_response.connection_id });
                connection_id = connect_response.connection_id;
                connection_start = std.Io.Clock.now(.awake, io);
                connection_state = .announce;
                continue;
            },
            .announce => {
                const announce_request = udp.create_announce_request(
                    io,
                    connection_id,
                    info_hash,
                    peer_id,
                    downloaded,
                    left,
                    uploaded,
                    listen_port
                );
                std.log.debug("Announce: {any}", .{announce_request});
                socket.sendTimeout(io, &addr, &std.mem.toBytes(announce_request), response_timeout) catch |err| {
                    std.log.err("Error Sending Announce Request: {}", .{err});
                    k += 1;
                    continue;
                };
                std.log.info("Announce Message Sent", .{});
                const announce_response_msg = socket.receiveTimeout(io, &response_buf, response_timeout) catch |err| {
                    std.log.err("Error Receiving Announce Response: {}", .{err});
                    k += 1;
                    continue;
                };
                std.log.debug("Announce Response Received", .{});
                const announce_response = udp.parse_announce_response(allocator, announce_response_msg) catch |err| {
                    std.log.err("Error Parsing Announce Response: {}", .{err});
                    k += 1;
                    continue;
                };
                std.log.info("got {d} bytes:\n\tAction: {d}\n\tTransaction ID: {d}\n\tConnection ID: {d}\n\tLeechers: {d}\n\tSeeders: {d}\n", .{
                    announce_response_msg.data.len,
                    announce_response.action,
                    announce_response.transaction_id,
                    announce_response.interval,
                    announce_response.leechers,
                    announce_response.seeders
                });
                return TrackerResponse{
                    .interval = announce_response.interval,
                    .peers = announce_response.peers,
                };
            },
        }
        return error.TimeoutLimitExceeded;
    }
    
    return TrackerResponse{
        .interval = 0,
        .peers = .empty,
    };
}

pub fn contactTrackerWSS(allocator: std.mem.Allocator, io: std.Io, url: []const u8, peer_id: [HASH_LEN]u8, info_hash: [HASH_LEN]u8, length: u64) !TrackerResponse {

    _ = allocator;
    _ = io;
    _ = url;
    _ = peer_id;
    _ = info_hash;
    _ = length;
    return TrackerResponse{
        .interval = 0,
        .peers = .empty,
    };
}

