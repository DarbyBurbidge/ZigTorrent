    var keep_alive = std.time.timestamp();
    while (peer.conn_stream) |conn| {
        const new_time = std.time.timestamp();
        if (new_time - keep_alive > 90) {
            if (peer.sendKeepAlive()) |response| {
                print("{any}\n", .{response});
            } else |err| {
                print("ka_error: {}\n", .{err});
            }
            keep_alive = new_time;
        }
        var buf = [_]u8{0} ** MAX_BUF_SIZE; // 32KB
        const bytes_r = conn.read(&buf) catch 0;
        if (bytes_r > 0) {
            const p_msg = messageParse(&buf);
            print("Message Received: {any}\n", .{p_msg});
            if (peer.sendUnchoke()) |response| {
                print("{any}\n", .{response});
            } else |err| {
                print("uc_error: {}\n", .{err});
            }
            if (peer.sendInterested()) |response| {
                print("{any}\n", .{response});
            } else |err| {
                print("int_error: {}\n", .{err});
            }
        }
    }
