const std = @import("std");
const print = std.debug.print;
const readInt = std.mem.readInt;

const BitField = @import("./BitField.zig");
const PieceWork = @import("./File.zig").PieceWork;
const consts = @import("./consts.zig");
const tcpConnectToAddress = @import("./utils.zig").tcpConnectToAddress;
const HASH_LEN = consts.HASH_LEN;
const MAX_BUF_SIZE = consts.MAX_BUF_SIZE;
const ID_IDX = 4;
const HOST_SIZE = 4;
const PREFIX_SIZE = 5;
const LEN_SIZE = 4;
const SEG_SIZE = 16 * 1024; // 16KB

pub const PeerState = struct {
    choked: bool,
    interested: bool,
    am_choking: bool,
    am_interested: bool,
    peer_choking: bool,
    peer_interested: bool,
    b_field: ?BitField,
    // all data is u32 Big-Endian
};

pub const PeerMessage = struct {
    type: MessageType,
    piece_idx: ?u32,
    b_field: ?BitField,
    index: ?u32,
    begin: ?u32,
    length: ?u32,
    block: ?[]u8,
};

const MessageType = union(enum) {
    keep_alive,
    choke,
    unchoke,
    interested,
    not_interested,
    have,
    bitfield,
    request,
    piece,
    cancel,
};

// maintains Peer state, and handles connection and messaging logic for Peer
pub const Peer = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    ip: [HOST_SIZE]u8,
    port: u16,
    conn_stream: ?std.Io.net.Stream,
    write_buf: []u8,
    read_buf: []u8,
    state: PeerState,

    pub fn init(allocator: std.mem.Allocator, io: std.Io, ip: [HOST_SIZE]u8, port: u16) !Peer {
        return Peer{
            .allocator = allocator,
            .io = io,
            .ip = ip,
            .port = port,
            .conn_stream = undefined,
            .write_buf = try allocator.alloc(u8, MAX_BUF_SIZE),
            .read_buf = try allocator.alloc(u8, MAX_BUF_SIZE),
            .state = PeerState{
                .choked = true,
                .interested = false,
                .am_choking = true,
                .am_interested = false,
                .peer_choking = true,
                .peer_interested = false,
                .b_field = undefined,
            },
        };
    }

    fn writeLenPrefix(self: *@This(), len: u32) ![]u8 {
        var length = [_]u8{0}**LEN_SIZE;
        const message_prefix = try self.allocator.alloc(u8, LEN_SIZE);
        std.mem.writeInt(u32, &length, len, .big);
        std.mem.copyForwards(u8, message_prefix, length[0..]);
        return message_prefix;
    }

    fn writeIDPrefix(self: *@This(), message_prefix: []u8, id: u8) ![]u8 {
        const new_prefix = try self.allocator.realloc(message_prefix, message_prefix.len + 1);
        new_prefix[ID_IDX] = id;
        return new_prefix;
    }

    // generates <length><id> portion of peer message, len necessary for things like bitfield and piece
    fn genMsgPfx(self: *@This(), msg_t: MessageType, len: u32) ![]u8 {
        var msg_pfx: []u8 = undefined;
        switch (msg_t) {
            .keep_alive => {
                msg_pfx = try self.writeLenPrefix(0);
            },
            .choke => {
                const id = 0;
                msg_pfx = try self.writeLenPrefix(1);
                msg_pfx = try self.writeIDPrefix(msg_pfx, id);
            },
            .unchoke => {
                const id = 1;
                msg_pfx = try self.writeLenPrefix(1);
                msg_pfx = try self.writeIDPrefix(msg_pfx, id);
            },
            .interested => {
                const id = 2;
                msg_pfx = try self.writeLenPrefix(1);
                msg_pfx = try self.writeIDPrefix(msg_pfx, id);
            },
            .not_interested => {
                const id = 3;
                msg_pfx = try self.writeLenPrefix(1);
                msg_pfx = try self.writeIDPrefix(msg_pfx, id);
            },
            .have => {
                const id = 4;
                msg_pfx = try self.writeLenPrefix(5);
                msg_pfx = try self.writeIDPrefix(msg_pfx, id);
            },
            .bitfield => {
                const id: u8 = 5;
                msg_pfx = try self.writeLenPrefix(1 + len);
                msg_pfx = try self.writeIDPrefix(msg_pfx, id);
            },
            .request => {
                const id: u8 = 6;
                msg_pfx = try self.writeLenPrefix(13);
                msg_pfx = try self.writeIDPrefix(msg_pfx, id);
            },
            .piece => {
                const id: u8 = 7;
                msg_pfx = try self.writeLenPrefix(9 + len);
                msg_pfx = try self.writeIDPrefix(msg_pfx, id);
            },
            .cancel => {
                const id: u8 = 8;
                msg_pfx = try self.writeLenPrefix(13);
                msg_pfx = try self.writeIDPrefix(msg_pfx, id);
            },
        }
        return msg_pfx;
    }

    // generates initial handshake message to be sent to this peer
    fn genHandshake(self: *@This(), peer_id: [HASH_LEN]u8, info_hash: [HASH_LEN]u8) ![]u8 {
        var handshake: []u8 = try self.allocator.alloc(u8, 68); // magic number 49 + 19
        handshake[0] = 19;
        std.mem.copyForwards(u8, handshake[1..], "BitTorrent protocol"[0..19]);
        std.mem.copyForwards(u8, handshake[28..], &info_hash);
        std.mem.copyForwards(u8, handshake[48..], &peer_id);
        return handshake;
    }

    // initializes the connection to this peer
    // If there's an issue writing or reading the handshake, connection is closed and made null
    pub fn connect(self: *@This(), self_id: [HASH_LEN]u8, info_hash: [HASH_LEN]u8) !void {
        const handshake = try self.genHandshake(self_id, info_hash);
        //var buf = [_]u8{0} ** MAX_BUF_SIZE;
        const address = try std.Io.net.IpAddress.parse(&self.ip, self.port);
        //print("connect ip: {}.{}.{}.{}\n", .{ self.ip[0], self.ip[1], self.ip[2], self.ip[3] });
        self.conn_stream = try tcpConnectToAddress(self.io, address);
        if (self.conn_stream) |conn| {
            print("Peer Connection Established: {}.{}.{}.{}\n", .{ self.ip[0], self.ip[1], self.ip[2], self.ip[3] });
            const num_w = conn.write(handshake) catch 0;
            if (num_w < handshake.len) {
                self.conn_stream.?.close();
                self.conn_stream = null;
                return error.WriteHandshakeFailed;
            }
            //while (conn.readAll(&buf) catch 0 != 0) {}
            // since we received a compact peer, we can't confirm the id
        }
    }

    pub fn fetchPiece(self: *@This(), io: std.Io, work: *PieceWork) void {
        const segment_length = MAX_BUF_SIZE - 13;
        const num_segments = work.length / segment_length;
        var hash = [_]u8{0}**HASH_LEN;
        var old_time = std.Io.Clock.now(.awake, io);
        print("Fetching Piece\n", .{});
        if (self.sendUnchoke()) |_| {} else |err| {
            print("{}", .{err});
        }
        if (self.sendInterested()) |_| {} else |err| {
            print("{}", .{err});
        }
        for (0..num_segments) |i| {
            const new_time = std.Io.Clock.now(.awake, io);
            if (new_time.durationTo(old_time).toMilliseconds() > 90) {
                if (self.sendKeepAlive()) |_| {} else |_| {
                    //print("{}\n", .{err});
                }
                old_time = new_time;
            }
            print("Sending request\n", .{});
            // fetch piece
            if (self.sendRequest(
                work.index,
                @intCast(segment_length * i),
                MAX_BUF_SIZE,
            )) |msg| {
                print("Request sent\n", .{});
                work.mtx.lock();
                if (msg.type == .piece and msg.index == work.index and msg.begin == @as(u32, @intCast(segment_length * i))) {
                    std.crypto.hash.Sha1.hash(msg.block.?, &hash, .{});
                    if (std.mem.eql(u8, &hash, &work.hash)) {
                        //work.piece = self.allocator.alloc(u8, work.length) catch undefined;
                        if (work.piece) |p_buf| {
                            std.mem.copyForwards(u8, p_buf[(segment_length * i)..], msg.block.?);
                            print("Segment Added\n", .{});
                        }
                    }
                }
                work.mtx.unlock();
            } else |_| {
                //print("fetch error: {}\n", .{err});
            }
        }
    }

    pub fn sendKeepAlive(self: *@This()) !PeerMessage {
        if (self.conn_stream) |conn| {
            const prefix = try self.genMsgPfx(.keep_alive, 0);
            while (conn.write(prefix) catch 0 != 0) {}
        }
        return error.NoConnection;
    }

    pub fn sendUnchoke(self: *@This()) !PeerMessage {
        var buf = [_]u8{0}**MAX_BUF_SIZE;
        if (self.conn_stream) |conn| {
            self.state.am_choking = false;
            const prefix = try self.genMsgPfx(.unchoke, 0);
            while (conn.writer(self.io, self.write_buf).write(prefix) catch 0 != 0) {}
            const bytes_r = conn.readAll(&buf) catch 0;
            if (bytes_r > 3) {
                return messageParse(buf[0..bytes_r]);
            } else {
                return error.NoMessage;
            }
        }
        return error.NoConnection;
    }

    pub fn sendChoke(self: *@This()) !PeerMessage {
        var buf = [_]u8{0}**MAX_BUF_SIZE;
        if (self.conn_stream) |conn| {
            self.state.am_choking = true;
            const prefix = try self.genMsgPfx(.choke, 0);
            while (conn.write(prefix) catch 0 != 0) {}
            const bytes_r = conn.readAll(&buf) catch 0;
            if (bytes_r > 3) {
                return messageParse(buf[0..bytes_r]);
            } else {
                return error.NoMessage;
            }
        }
        return error.NoConnection;
    }

    pub fn sendInterested(self: *@This()) !PeerMessage {
        var buf = [_]u8{0}**MAX_BUF_SIZE;
        if (self.conn_stream) |conn| {
            self.state.am_interested = true;
            const prefix = try self.genMsgPfx(.interested, 0);
            while (conn.write(prefix) catch 0 != 0) {}
            const bytes_r = conn.readAll(&buf) catch 0;
            if (bytes_r > 3) {
                return messageParse(buf[0..bytes_r]);
            } else {
                return error.NoMessage;
            }
        }
        return error.NoConnection;
    }

    pub fn sendNotInterested(self: *@This()) !PeerMessage {
        var buf = [_]u8{0}**MAX_BUF_SIZE;
        if (self.conn_stream) |conn| {
            self.state.am_interested = false;
            const prefix = try self.genMsgPfx(.not_interested, 0);
            while (conn.write(prefix) catch 0 != 0) {}
            const bytes_r = conn.readAll(&buf) catch 0;
            if (bytes_r > 3) {
                return messageParse(buf[0..bytes_r]);
            } else {
                return error.NoMessage;
            }
        }
        return error.NoConnection;
    }

    pub fn sendHave(self: *@This(), p_idx: u32) !PeerMessage {
        var buf = [_]u8{0}**MAX_BUF_SIZE;
        if (self.conn_stream) |conn| {
            const prefix = try self.genMsgPfx(.have, 0);
            var msg = [_]u8{0}**9;
            std.mem.copyForwards(u8, &msg, prefix);
            std.mem.writeInt(u32, msg[5..9], p_idx, .big);
            while (conn.write(prefix) catch 0 != 0) {}
            const bytes_r = conn.readAll(&buf) catch 0;
            if (bytes_r > 3) {
                return messageParse(buf[0..bytes_r]);
            } else {
                return error.NoMessage;
            }
        }
        return error.NoConnection;
    }

    pub fn sendBitField(self: *@This(), b_field: BitField) !PeerMessage {
        var buf = [_]u8{0}**MAX_BUF_SIZE;
        if (self.conn_stream) |conn| {
            const prefix = try self.genMsgPfx(.bitfield, b_field.field.len);
            const msg = try self.allocator.alloc(u8, b_field.field.len);
            std.mem.copyForwards(u8, msg, prefix);
            std.mem.copyForwards(u8, msg[5..], b_field.field);
            while (conn.write(prefix) catch 0 != 0) {}
            const bytes_r = conn.readAll(&buf) catch 0;
            if (bytes_r > 3) {
                return messageParse(buf[0..bytes_r]);
            } else {
                return error.NoMessage;
            }
        }
        return error.NoConnection;
    }

    pub fn sendRequest(self: *@This(), idx: u32, begin: u32, length: u32) !PeerMessage {
        var buf = [_]u8{0}**MAX_BUF_SIZE;
        if (self.conn_stream) |conn| {
            const prefix = try self.genMsgPfx(.request, 0);
            var msg = [_]u8{0}**17;
            std.mem.copyForwards(u8, &msg, prefix);
            std.mem.writeInt(u32, msg[5..9], idx, .big);
            std.mem.writeInt(u32, msg[9..13], begin, .big);
            std.mem.writeInt(u32, msg[13..17], length, .big);
            while (conn.write(prefix) catch 0 != 0) {}
            const bytes_r = conn.readAll(&buf) catch 0;
            if (bytes_r > 3) {
                return messageParse(buf[0..bytes_r]);
            } else {
                return error.NoMessage;
            }
        }
        return error.NoConnection;
    }

    pub fn sendPiece(self: *@This(), idx: u32, begin: u32, block: []u8) !PeerMessage {
        var buf = [_]u8{0}**MAX_BUF_SIZE;
        if (self.conn_stream) |conn| {
            const prefix = try self.genMsgPfx(.not_interested, block.len);
            const msg = try self.allocator.alloc(u8, 13 + block.len);
            std.mem.copyForwards(u8, msg, prefix);
            std.mem.writeInt(u32, msg[5..9], idx, .big);
            std.mem.writeInt(u32, msg[9..13], begin, .big);
            std.mem.copyForwards(u8, msg[13..], block);
            while (conn.write(prefix) catch 0 != 0) {}
            const bytes_r = conn.readAll(&buf) catch 0;
            if (bytes_r > 3) {
                return messageParse(buf[0..bytes_r]);
            } else {
                return error.NoMessage;
            }
        }
        return error.NoConnection;
    }

    pub fn sendCancel(self: *@This(), idx: u32, begin: u32, length: u32) !PeerMessage {
        var buf = [_]u8{0}**MAX_BUF_SIZE;
        if (self.conn_stream) |conn| {
            const prefix = try self.genMsgPfx(.not_interested, 0);
            const msg = [_]u8{0}**17;
            std.mem.copyForwards(u8, msg, prefix);
            std.mem.writeInt(u32, msg[5..9], idx, .big);
            std.mem.writeInt(u32, msg[9..13], begin, .big);
            std.mem.writeInt(u32, msg[13..17], length, .big);
            while (conn.write(prefix) catch 0 != 0) {}
            const bytes_r = conn.readAll(&buf) catch 0;
            if (bytes_r > 3) {
                return messageParse(buf[0..bytes_r]);
            } else {
                return error.NoMessage;
            }
        }
        return error.NoConnection;
    }

    pub fn sendPort(self: *@This(), port: u32) !PeerMessage {
        var buf = [_]u8{0}**MAX_BUF_SIZE;
        if (self.conn_stream) |conn| {
            const prefix = try self.genMsgPfx(.bitfield, 0);
            const msg = [_]u8{0}**7;
            std.mem.copyForwards(u8, msg, prefix);
            std.mem.copyForwards(u8, msg[5..], @bitCast(port));
            while (conn.write(prefix) catch 0 != 0) {}
            const bytes_r = conn.readAll(&buf) catch 0;
            if (bytes_r > 3) {
                return messageParse(buf[0..bytes_r]);
            } else {
                return error.NoMessage;
            }
        }
        return error.NoConnection;
    }
};

// returns void because it's intended to be multithreaded
// errors must be caught here
pub fn initConn(peer: *Peer, peer_id: [HASH_LEN]u8, info_hash: [HASH_LEN]u8) void {
    print("Starting Handshake: {}.{}.{}.{}\n", .{ peer.ip[0], peer.ip[1], peer.ip[2], peer.ip[3] });
    peer.connect(peer_id, info_hash) catch |err| {
        print("initError: {}\n", .{err});
        return;
    };
    print("Completed Handshake: {}.{}.{}.{}\n", .{ peer.ip[0], peer.ip[1], peer.ip[2], peer.ip[3] });
    if (peer.conn_stream) |_| {
        print("peer conn alive\n", .{});
        //var buf = [_]u8{0} ** MAX_BUF_SIZE; // 16KB

        //const bytes_r = conn.readAtLeast(&buf, 1) catch 0;
        //if (bytes_r >= 0) {
        //    const msg = messageParse(&buf);
        //    if (msg.type == .bitfield) {
        //        if (msg.b_field) |b_field| {
        //            print("Received Bitfield\n", .{});
        //            peer.state.b_field = b_field;
        //       }
        //    }
        //}
    } else {}
}

fn messageParse(m_buf: []u8) PeerMessage {
    var message = PeerMessage{
        .type = .keep_alive,
        .piece_idx = undefined,
        .b_field = undefined,
        .index = undefined,
        .begin = undefined,
        .block = undefined,
        .length = undefined,
        //        .port = undefined,
    };
    if (0 == readInt(i32, m_buf[0..4], .big)) {
        return message;
    }
    switch (m_buf[4]) {
        0 => {
            message.type = .choke;
        },
        1 => {
            message.type = .unchoke;
        },
        2 => {
            message.type = .interested;
        },
        3 => {
            message.type = .not_interested;
        },
        4 => {
            message.type = .have;
            message.piece_idx = readInt(u32, m_buf[5..9], .big);
        },
        5 => {
            const length = readInt(u32, m_buf[0..4], .big);
            message.type = .bitfield;
            message.b_field = BitField{
                .field = m_buf[5..length],
            };
        },
        6 => {
            message.type = .request;
            message.index = readInt(u32, m_buf[5..9], .big);
            message.begin = readInt(u32, m_buf[9..13], .big);
            message.length = readInt(u32, m_buf[13..17], .big);
        },
        7 => {
            const length = readInt(u32, m_buf[0..4], .big);
            message.type = .piece;
            message.index = readInt(u32, m_buf[5..9], .big);
            message.begin = readInt(u32, m_buf[9..13], .big);
            message.block = m_buf[13..length];
        },
        8 => {
            message.type = .cancel;
            message.index = readInt(u32, m_buf[5..9], .big);
            message.begin = readInt(u32, m_buf[9..13], .big);
            message.length = readInt(u32, m_buf[13..17], .big);
        },
        else => {
            //print("Error: ErroneousMessage\n", .{});
        },
    }
    return message;
}
