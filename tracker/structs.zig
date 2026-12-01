const std = @import("std");

pub const TrackerResponse = struct {
    interval: u32,
    peers: std.ArrayList(std.Io.net.IpAddress),
};
