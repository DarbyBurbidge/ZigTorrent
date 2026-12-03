const std = @import("std");

pub const FileInfo = struct {
    path: std.ArrayList([]u8),
    byte_segment: ByteSegment,
};

pub const ByteSegment = struct {
    start_index: u64,
    end_index: u64,
};
