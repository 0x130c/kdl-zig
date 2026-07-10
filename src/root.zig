//! kdl-zig: parser & formatter cho KDL Document Language (v2, fallback v1).
//! Xem PLAN.md để nắm kiến trúc tổng thể.
const std = @import("std");

pub const Tokenizer = @import("Tokenizer.zig");
pub const string = @import("string.zig");
pub const number = @import("number.zig");
pub const Parser = @import("Parser.zig");
pub const Document = @import("Document.zig");
pub const Emitter = @import("Emitter.zig");
pub const Query = @import("Query.zig");
pub const Decoder = @import("Decoder.zig");

pub const parseFromSlice = Parser.parseFromSlice;
pub const ParseOptions = Parser.ParseOptions;
pub const ParseError = Parser.ParseError;
pub const Diagnostics = Parser.Diagnostics;

pub const Version = Document.Version;
pub const FormatOptions = Document.FormatOptions;
pub const FormatError = Document.FormatError;
pub const Trivia = Document.Trivia;
pub const Node = Document.Node;
pub const Entry = Document.Entry;
pub const Block = Document.Block;
pub const ArgIterator = Document.ArgIterator;
pub const Value = Document.Value;
pub const String = Document.String;
pub const Integer = Document.Integer;
pub const Float = Document.Float;
pub const Big = Document.Big;

pub const node = Decoder.node;
pub const decodeFromDocument = Decoder.decodeFromDocument;
pub const decodeFromSlice = Decoder.decodeFromSlice;

test {
    std.testing.refAllDecls(@This());
}

const testing = std.testing;
test "basic usage" {
    const gpa = testing.allocator;
    const source =
        \\info "server config" year=2026 version="3.1" author="foo"
        \\
        \\server "web-01" port=8080
        \\server "web-02" port=9090
    ;
    var diag: Diagnostics = .{};
    var doc = try parseFromSlice(gpa, source, .{ .diagnostics = &diag });
    defer doc.deinit();
    const info = doc.node("info") orelse return error.MissingConfig;
    try testing.expectEqualStrings("server config", info.arg(0).?.string.value);
    const year = info.prop("year").?.asInt(u32);
    try std.testing.expectEqual(2026, year);

    const first_server = doc.node("server").?;
    try std.testing.expectEqual(@as(u16, 8080), try first_server.prop("port").?.asInt(u16));
    try doc.setProp(first_server, "port", .fromInt(1234));
    try std.testing.expectEqual(@as(u16, 1234), try first_server.prop("port").?.asInt(u16));

    const Config = struct {
        servers: []Server,

        pub const Server = struct {
            name: []const u8,
            port: u16,

            pub const KDL = struct {
                pub const name = node.arg(0);
                pub const port = node.prop();
            };
        };
        pub const KDL = struct {
            pub const servers = node.named("server");
        };
    };

    var decoded = try decodeFromDocument(gpa, &doc, Config, .{
        .ignore_unknown_fields = .{
            .node = true,
        },
    });
    defer decoded.deinit();

    try testing.expectEqual(2, decoded.value.servers.len);
    try testing.expectEqualStrings("web-01", decoded.value.servers[0].name);
    try testing.expectEqual(1234, decoded.value.servers[0].port);
    try testing.expectEqualStrings("web-02", decoded.value.servers[1].name);
    try testing.expectEqual(9090, decoded.value.servers[1].port);
}
