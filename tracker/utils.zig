const std = @import("std");

// util for checking if string [read: url] contains 'http'
// specific version of sub_str
pub fn containsHTTP(url: []const u8) bool {
    const http = "http://";
    if (url.len < http.len) {
        return false;
    }
    for (0..http.len) |i| {
        if (http[i] != url[i]) {
            return false;
        }
    }
    return true;
}

pub fn containsUDP(url: []const u8) bool {
    const udp = "udp://";
    if (url.len < udp.len) {
        return false;
    }
    for (0..udp.len) |i| {
        if (udp[i] != url[i]) {
            return false;
        }
    }
    return true;
}

pub fn containsWSS(url: []const u8) bool {
    const wss = "wss://";
    if (url.len < wss.len) {
        return false;
    }
    for (0..wss.len) |i| {
        if (wss[i] != url[i]) {
            return false;
        }
    }
    return true;
}

pub fn resolve_addr_from_uri(io: std.Io, uri: std.Uri) !std.Io.net.IpAddress {
    const host_comp = uri.host orelse return error.MissingHost;
    var host_buf: [std.Io.net.HostName.max_len]u8 = undefined;
    const host_str = try host_comp.toRaw(&host_buf);
    const hostname = try std.Io.net.HostName.init(host_str);
    const port = uri.port orelse 80; // default to http
    std.debug.print("Host: {s}, Port: {d}\n", .{ hostname.bytes, port });
    var results_buf: [16]std.Io.net.HostName.LookupResult = undefined;
    var resolved: std.Io.Queue(std.Io.net.HostName.LookupResult) = .init(&results_buf);
    try std.Io.net.HostName.lookup(hostname, io, &resolved, .{ .port = port });

    while (true) {
        const item = resolved.getOne(io) catch |err| switch (err) {
            error.Closed => {
                std.debug.print("{}\n", .{err});
                break;
            },
            else => return err
        };
        switch(item) {
            .address => |addr| {
                if (addr.eql(&(try std.Io.net.IpAddress.parse("127.0.0.1", port)))) {
                    continue;
                }
                std.debug.print("Resolved IP Address: {f}\n", .{addr});
                return addr;
            },
            else => {},
        }
    }
    return error.AddressNotFound;
}

pub fn is_valid_uri_char(c: u8) bool {
    // smaller than 0, and not . or -
    if (((c != 45) or (c != 46)) and c < 48) {
        return false;
    }
    // above 9 and below A
    if (c > 57 and c < 65) {
        return false;
    }
    // above Z and below _ or it's `
    if ((c > 90 and c < 95) or (c == 96)) {
        return false;
    }
    // above z but ~ is ok
    if (c > 122 and c != 126) {
        return false;
    }
    return true;
}

pub fn arr_len(slice: []u8) u64 {
    var len: u64 = 0;
    for (0..slice.len) |i| {
        if (slice[i] != 0) {
            len += 1;
            continue;
        }
        break;
    }
    return len;
}

// scans buffer for substring, if entire substring is found,
// return the index where the substring starts
pub fn includes(buf: []u8, substr: []u8) i64 {
    if (buf.len < substr.len) return -1;
    const end_idx = buf.len - substr.len;
    for (0..end_idx) |i| {
        for (substr, 0..) |c2, j| {
            if (buf[i + j] != c2) {
                break;
            } else if (j == substr.len - 1) {
                return @intCast(i);
            }
        }
    }
    return -1;
}

