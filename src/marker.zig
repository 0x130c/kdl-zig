const std = @import("std");
const Document = @import("Document.zig");

pub const Probe = struct {
    version: Document.Version,
    /// Byte ngay sau newline kết thúc marker.
    end: usize,
};

/// Grammar chính xác của version marker ở đầu document, sau BOM UTF-8 (nếu có):
/// `/- unicode-space* kdl-version unicode-space+ (1|2) unicode-space* newline`.
pub fn probe(source: []const u8) ?Probe {
    var i: usize = 0;
    if (std.mem.startsWith(u8, source, "\xEF\xBB\xBF")) i = 3;
    if (!std.mem.startsWith(u8, source[i..], "/-")) return null;
    i += 2;
    while (spaceLen(source, i)) |len| i += len;
    const name = "kdl-version";
    if (i + name.len > source.len or !std.mem.eql(u8, source[i .. i + name.len], name)) return null;
    i += name.len;
    i += spaceLen(source, i) orelse return null;
    while (spaceLen(source, i)) |len| i += len;
    if (i >= source.len) return null;
    const version: Document.Version = switch (source[i]) {
        '1' => .v1,
        '2' => .v2,
        else => return null,
    };
    i += 1;
    while (spaceLen(source, i)) |len| i += len;
    i += newlineLen(source, i) orelse return null;
    return .{ .version = version, .end = i };
}

fn spaceLen(source: []const u8, i: usize) ?usize {
    if (i >= source.len) return null;
    if (source[i] == ' ' or source[i] == '\t') return 1;
    const len = std.unicode.utf8ByteSequenceLength(source[i]) catch return null;
    if (i + len > source.len) return null;
    const cp = std.unicode.utf8Decode(source[i..][0..len]) catch return null;
    return switch (cp) {
        0x00A0, 0x1680, 0x2000...0x200A, 0x202F, 0x205F, 0x3000 => len,
        else => null,
    };
}

fn newlineLen(source: []const u8, i: usize) ?usize {
    if (i >= source.len) return null;
    if (source[i] == '\r') return if (i + 1 < source.len and source[i + 1] == '\n') 2 else 1;
    if (source[i] == '\n' or source[i] == 0x0B or source[i] == 0x0C) return 1;
    const len = std.unicode.utf8ByteSequenceLength(source[i]) catch return null;
    if (i + len > source.len) return null;
    const cp = std.unicode.utf8Decode(source[i..][0..len]) catch return null;
    return switch (cp) {
        0x85, 0x2028, 0x2029 => len,
        else => null,
    };
}
