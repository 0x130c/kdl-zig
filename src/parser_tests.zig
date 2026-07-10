const std = @import("std");
const Allocator = std.mem.Allocator;
const Parser = @import("Parser.zig");
const Document = @import("Document.zig");
const String = Document.String;
const ParseError = Parser.ParseError;
const parseFromSlice = Parser.parseFromSlice;
const Diagnostics = Parser.Diagnostics;
const ParseOptions = Parser.ParseOptions;

const testing = std.testing;

fn parseTest(src: []const u8) ParseError!Document {
    return parseFromSlice(testing.allocator, src, .{ .version = .v2 });
}

fn expectSyntaxError(src: []const u8, msg_part: []const u8, offset: usize) !void {
    var diag: Diagnostics = .{};
    try testing.expectError(
        error.SyntaxError,
        parseFromSlice(testing.allocator, src, .{ .version = .v2, .diagnostics = &diag }),
    );
    try testing.expect(std.mem.indexOf(u8, diag.message, msg_part) != null);
    try testing.expectEqual(offset, diag.offset);
}

test "comment: parser bảo toàn vị trí ngữ pháp trong document, node và entry" {
    const source =
        \\// document leading
        \\( /* before node type */ node-type /* after node type */ ) /* after node type */ root /* entry leading */ key /* after key */ = /* after equals */ ( /* before entry type */ entry-type /* after entry type */ ) /* after entry type */ 0x10 /* before children */ {
        \\        // children leading
        \\        child1 /* before newline terminator */
        \\        child2 /* before semicolon terminator */ ;
        \\        // children trailing
        \\    } /* before root terminator */ ;
        \\// document trailing
    ;
    var doc = try parseTest(source);
    defer doc.deinit();

    try testing.expectEqualStrings("// document leading\n", doc.comments.leading);
    try testing.expectEqualStrings("// document trailing", doc.comments.trailing);

    const root = &doc.nodes.items[0];
    try testing.expectEqualStrings(" /* before node type */ ", root.comments.extras().before_ty_name);
    try testing.expectEqualStrings(" /* after node type */ ", root.comments.extras().after_ty_name);
    try testing.expectEqualStrings(" /* after node type */ ", root.comments.extras().after_ty);
    try testing.expectEqualStrings(" /* before children */ ", root.comments.before_children);
    try testing.expectEqualStrings(" /* before root terminator */ ", root.comments.extras().before_terminator);
    try testing.expectEqualStrings(";", root.comments.terminator);

    const entry = &root.entries.items[0];
    try testing.expectEqualStrings(" /* entry leading */ ", entry.comments.leading);
    try testing.expectEqualStrings(" /* after key */ ", entry.comments.extras().after_key);
    try testing.expectEqualStrings(" /* after equals */ ", entry.comments.extras().after_eq);
    try testing.expectEqualStrings(" /* before entry type */ ", entry.comments.extras().before_ty_name);
    try testing.expectEqualStrings(" /* after entry type */ ", entry.comments.extras().after_ty_name);
    try testing.expectEqualStrings(" /* after entry type */ ", entry.comments.extras().after_ty);
    const children = &root.children.?;
    try testing.expectEqualStrings("\n        // children leading\n        ", children.comments.leading);
    try testing.expectEqualStrings("        // children trailing\n    ", children.comments.trailing);
    try testing.expectEqualStrings(" /* before newline terminator */", children.nodes.items[0].comments.extras().before_terminator);
    try testing.expectEqualStrings("\n", children.nodes.items[0].comments.terminator);
    try testing.expectEqualStrings(" /* before semicolon terminator */ ", children.nodes.items[1].comments.extras().before_terminator);
    try testing.expectEqualStrings(";", children.nodes.items[1].comments.terminator);
}

test "document rỗng" {
    var doc = try parseTest("");
    doc.deinit();
}
test "document chỉ có comment" {
    var doc = try parseTest("// comment\n");
    defer doc.deinit();
    try testing.expectEqual(@as(usize, 0), doc.nodes.items.len);
    try testing.expectEqualStrings("// comment\n", doc.comments.leading);
}

test "single node: tên node theo từng kiểu string" {
    var doc = try parseTest(
        \\identifierString
        \\"quoted name"
        \\#"raw name"#
        \\unicốt
    );
    defer doc.deinit();
    try testing.expectEqual(@as(usize, 4), doc.nodes.items.len);
    try testing.expectEqualStrings("identifierString", doc.nodes.items[0].name.value);
    try testing.expectEqual(String.Style.identifier, doc.nodes.items[0].name.style);
    try testing.expectEqualStrings("quoted name", doc.nodes.items[1].name.value);
    try testing.expectEqual(String.Style.quoted, doc.nodes.items[1].name.style);
    try testing.expectEqualStrings("raw name", doc.nodes.items[2].name.value);
    try testing.expectEqualStrings("unicốt", doc.nodes.items[3].name.value);
}

test "Node entry: đủ kiểu giá trị" {
    var doc = try parseTest(
        \\node "str" ident 42 -0xff 3.5 #true #false #null #inf #-inf #nan
    );
    defer doc.deinit();
    const n = doc.node("node").?;
    try testing.expectEqualStrings("str", n.arg(0).?.asString().?);
    try testing.expectEqualStrings("ident", n.arg(1).?.asString().?);
    try testing.expectEqual(@as(i128, 42), n.arg(2).?.integer.value);
    try testing.expectEqual(@as(i128, -255), n.arg(3).?.integer.value);
    try testing.expectEqual(Document.Integer.Radix.hex, n.arg(3).?.integer.radix);
    try testing.expectEqual(@as(f64, 3.5), n.arg(4).?.float.value);
    try testing.expect(n.arg(5).?.boolean);
    try testing.expect(!n.arg(6).?.boolean);
    try testing.expect(n.arg(7).?.* == .null);
    try testing.expect(std.math.isPositiveInf(n.arg(8).?.float.value));
    try testing.expect(std.math.isNegativeInf(n.arg(9).?.float.value));
    try testing.expect(std.math.isNan(n.arg(10).?.float.value));
    try testing.expect(n.arg(11) == null);
}

test "property: whitespace quanh dấu '=' và key trùng thì ăn giá trị cuối cùng" {
    var doc = try parseTest("node a=1 b = 2 \"c c\"=3 a=4");
    defer doc.deinit();
    const n = doc.node("node").?;
    try testing.expectEqual(@as(u8, 4), try n.prop("a").?.asInt(u8));
    try testing.expectEqual(@as(u8, 2), try n.prop("b").?.asInt(u8));
    try testing.expectEqual(@as(u8, 3), try n.prop("c c").?.asInt(u8));
    // Cả 4 entry đều được giữ (để round-trip); chỉ prop() áp dụng "last wins".
    try testing.expectEqual(@as(usize, 4), n.entries.items.len);
    try testing.expect(n.arg(0) == null);
}

test "type annotation: trên node, argument và property" {
    var doc = try parseTest("(published)date \"1970-01-01\"\nnode ( u8 )123 key=(regex)\".*\"");
    defer doc.deinit();
    const date = doc.nodes.items[0];
    try testing.expectEqualStrings("published", date.type_annotation.?.value);
    try testing.expectEqualStrings("date", date.name.value);
    const n = doc.nodes.items[1];
    try testing.expectEqualStrings("u8", n.entries.items[0].type_annotation.?.value);
    try testing.expectEqual(@as(i128, 123), n.arg(0).?.integer.value);
    try testing.expectEqualStrings("regex", n.entries.items[1].type_annotation.?.value);
    try testing.expectEqualStrings(".*", n.prop("key").?.asString().?);
}

test "children block: block lồng nhau, node kết thúc bằng ';' và block rỗng" {
    var doc = try parseTest(
        \\parent {
        \\    child1 1
        \\    child2 { grand; }
        \\}
        \\inline { a; b }
        \\empty { }
    );
    defer doc.deinit();
    const parent = doc.node("parent").?;
    try testing.expectEqual(@as(usize, 2), parent.children.?.nodes.items.len);
    try testing.expectEqual(@as(i128, 1), parent.child("child1").?.arg(0).?.integer.value);
    try testing.expect(parent.child("child2").?.child("grand") != null);
    const in = doc.node("inline").?;
    try testing.expectEqual(@as(usize, 2), in.children.?.nodes.items.len);
    try testing.expectEqual(@as(usize, 0), doc.node("empty").?.children.?.nodes.items.len);
}

test "node terminator: có thể dùng ';' tách nhiều node trên cùng một dòng" {
    var doc = try parseTest("a; b;c\nd");
    defer doc.deinit();
    try testing.expectEqual(@as(usize, 4), doc.nodes.items.len);
    try testing.expectEqualStrings("c", doc.nodes.items[2].name.value);
}

test "Ký tự nối dòng nối nhiều dòng thành cùng một node" {
    var doc = try parseTest("my-node 1 2 \\  // comment after escline is valid\n        3 4\n");
    defer doc.deinit();
    const n = doc.node("my-node").?;
    try testing.expectEqual(@as(i128, 3), n.arg(2).?.integer.value);
    try testing.expectEqual(@as(i128, 4), n.arg(3).?.integer.value);
    // Escline + comment được giữ nguyên văn trong leading trivia của entry thứ 3.
    try testing.expect(std.mem.indexOf(u8, n.entries.items[2].comments.leading, "\\") != null);
    try testing.expect(std.mem.indexOf(u8, n.entries.items[2].comments.leading, "// comment") != null);
}

test "Metadata: comment leading, dòng trống và comment trailing" {
    var doc = try parseTest(
        \\first
        \\
        \\
        \\// comment for second node
        \\second // same line
        \\third /* inline */ ;
    );
    defer doc.deinit();
    try testing.expectEqualStrings("", doc.nodes.items[0].comments.leading);
    const second = doc.nodes.items[1];
    try testing.expect(std.mem.indexOf(u8, second.comments.leading, "// comment for second node") != null);
    try testing.expect(second.comments.leading[0] == '\n');
    try testing.expect(std.mem.indexOf(u8, second.comments.terminator, "// same line") != null);
    try testing.expectEqualStrings(" /* inline */ ", doc.nodes.items[2].comments.extras().before_terminator);
}

test "Metadata: giữ dòng trống giữa các node nhưng bỏ newline theo spec" {
    var doc = try parseTest("a\n\nb\nc {\n\n    d\n    e\n}\nf;\ng");
    defer doc.deinit();
    // a→b có một dòng trống thật; b→c chỉ có terminator (spec).
    try testing.expectEqualStrings("\n", doc.nodes.items[1].comments.leading);
    try testing.expectEqualStrings("", doc.nodes.items[2].comments.leading);
    const blk = doc.nodes.items[2].children.?;
    try testing.expectEqualStrings("\n\n    ", blk.comments.leading);
    try testing.expectEqualStrings("", blk.nodes.items[0].comments.leading);
    try testing.expectEqualStrings("    ", blk.nodes.items[1].comments.leading);
    // Newline sau ';' là newline (spec).
    try testing.expectEqualStrings("", doc.nodes.items[4].comments.leading);
}

test "Metadata: inline comment sau ';' thuộc về node đứng trước" {
    var doc = try parseTest("a; // belongs to a\nb");
    defer doc.deinit();
    try testing.expect(std.mem.indexOf(u8, doc.nodes.items[0].comments.trailing, "// belongs to a") != null);
    try testing.expectEqualStrings("", doc.nodes.items[1].comments.leading);
}

test "Trailing comment trong block và trong document" {
    var doc = try parseTest("node {\n    child\n    // end of block\n}\n// end of file\n");
    defer doc.deinit();
    const block = doc.node("node").?.children.?;
    try testing.expect(std.mem.indexOf(u8, block.comments.trailing, "// end of block") != null);
    try testing.expect(std.mem.indexOf(u8, doc.comments.trailing, "// end of file") != null);
}

test "Slashdash: node bị bỏ nằm trong leading comment của node kế tiếp" {
    var doc = try parseTest("/- skipped 1 2 { x }\nkept\n");
    defer doc.deinit();
    try testing.expectEqual(@as(usize, 1), doc.nodes.items.len);
    const kept = doc.nodes.items[0];
    try testing.expectEqualStrings("kept", kept.name.value);
    try testing.expect(std.mem.indexOf(u8, doc.comments.leading, "/- skipped 1 2 { x }") != null);
}

test "Slashdash: entry và sub-block" {
    var doc = try parseTest("node 1 /- 2 3 /-key=9 real=8 /- { no } { yes } /- { after }");
    defer doc.deinit();
    const n = doc.node("node").?;
    try testing.expectEqual(@as(i128, 1), n.arg(0).?.integer.value);
    try testing.expectEqual(@as(i128, 3), n.arg(1).?.integer.value);
    try testing.expect(n.arg(2) == null);
    try testing.expect(n.prop("key") == null);
    try testing.expectEqual(@as(u8, 8), try n.prop("real").?.asInt(u8));
    try testing.expectEqual(@as(usize, 1), n.children.?.nodes.items.len);
    try testing.expectEqualStrings("yes", n.children.?.nodes.items[0].name.value);
    // Entry slashdash được giữ nguyên văn trong leading trivia của entry kế tiếp.
    try testing.expect(std.mem.indexOf(u8, n.entries.items[1].comments.leading, "/- 2") != null);
}

test "Slashdash: newline và comment giữa /- và node" {
    var doc = try parseTest("/- // comment\nnode-bị-skip\nkept");
    defer doc.deinit();
    try testing.expectEqual(@as(usize, 1), doc.nodes.items.len);
    try testing.expectEqualStrings("kept", doc.nodes.items[0].name.value);
}

test "Slashdash: entry đứng sau child-block là lỗi" {
    try expectSyntaxError("node { c } after=1", "children", 11);
    try expectSyntaxError("node /- { c } after=1", "children", 14);
    try expectSyntaxError("node { a } { b }", "already has", 11);
}

test "multiline string parse đúng là giá trị" {
    var doc = try parseTest("node \"\"\"\n    foo\n    bar\n    \"\"\"");
    defer doc.deinit();
    const v = doc.node("node").?.arg(0).?;
    try testing.expectEqualStrings("foo\nbar", v.asString().?);
    try testing.expectEqual(String.Style.multiline, v.string.style);
}

test "raw string giữ nguyên escape và style nhớ số dấu hash" {
    var doc = try parseTest("node ##\"a\\n\"#b\"## key=#\"x\"#");
    defer doc.deinit();
    const n = doc.node("node").?;
    try testing.expectEqualStrings("a\\n\"#b", n.arg(0).?.asString().?);
    try testing.expectEqual(2, n.arg(0).?.string.style.raw);
    try testing.expectEqualStrings("x", n.prop("key").?.asString().?);
}

test "số vượt range được lưu thành big number" {
    var doc = try parseTest("node 170141183460469231731687303715884105728 1e400");
    defer doc.deinit();
    const n = doc.node("node").?;
    try testing.expectEqualStrings("170141183460469231731687303715884105728", n.arg(0).?.big.text);
    try testing.expectEqual(Document.Big.Kind.int, n.arg(0).?.big.kind);
    try testing.expectEqual(Document.Big.Kind.decimal, n.arg(1).?.big.kind);
}

test "version marker" {
    var doc = try parseTest("/- kdl-version 2\nnode");
    defer doc.deinit();
    try testing.expectEqual(.v2, doc.version);
    try testing.expectEqual(1, doc.nodes.items.len);
    try testing.expect(std.mem.indexOf(u8, doc.comments.leading, "/- kdl-version 2") != null);
}

test "version marker: mode ép version parse lỗi khi conflict" {
    var doc = try parseFromSlice(testing.allocator, "/- kdl-version 1\nnode", .{});
    defer doc.deinit();
    try testing.expectEqual(.v1, doc.version);
    try testing.expectError(error.SyntaxError, parseFromSlice(
        testing.allocator,
        "/- kdl-version 1\nnode",
        .{ .version = .v2 },
    ));
    try testing.expectError(error.SyntaxError, parseFromSlice(
        testing.allocator,
        "/- kdl-version 2\nnode",
        .{ .version = .v1 },
    ));
}

test "syntax khi parse phụ thuộc version của document" {
    var doc = try parseFromSlice(
        testing.allocator,
        "node true false null r\"raw\" \"line 1\nline 2\"",
        .{ .version = .v1 },
    );
    defer doc.deinit();
    try testing.expectEqual(.v1, doc.version);
    const node = doc.node("node").?;
    try testing.expect(node.arg(0).?.boolean);
    try testing.expect(!node.arg(1).?.boolean);
    try testing.expect(node.arg(2).?.* == .null);
    try testing.expectEqualStrings("raw", node.arg(3).?.string.value);
    try testing.expectEqualStrings("line 1\nline 2", node.arg(4).?.string.value);

    try testing.expectError(error.SyntaxError, parseFromSlice(
        testing.allocator,
        "node true",
        .{ .version = .v2 },
    ));
    try testing.expectError(error.SyntaxError, parseFromSlice(
        testing.allocator,
        "node #true",
        .{ .version = .v1 },
    ));
}

test "v1: grammar strict về khoảng cách kề nhau và node terminator" {
    const invalid = [_][]const u8{
        "node key =1",
        "node key= 1",
        "node ( type)1",
        "node (type )1",
        "node (type) 1",
        "(type) node",
        "node { child }",
        "node \\",
    };
    for (invalid) |source| try testing.expectError(error.SyntaxError, parseFromSlice(
        testing.allocator,
        source,
        .{ .version = .v1 },
    ));

    var doc = try parseFromSlice(
        testing.allocator,
        "node key=(type)1 { child; }",
        .{ .version = .v1 },
    );
    doc.deinit();
}

test "Auto ưu tiên v2, fallback về v1 và tôn trọng version marker" {
    var ambiguous = try parseFromSlice(testing.allocator, "node \"value\"", .{});
    defer ambiguous.deinit();
    try testing.expectEqual(.v2, ambiguous.version);

    var fallback = try parseFromSlice(testing.allocator, "node true", .{});
    defer fallback.deinit();
    try testing.expectEqual(.v1, fallback.version);

    var marked = try parseFromSlice(testing.allocator, "/- kdl-version 1\nnode true", .{});
    defer marked.deinit();
    try testing.expectEqual(.v1, marked.version);

    try testing.expectError(error.SyntaxError, parseFromSlice(
        testing.allocator,
        "/- kdl-version 1\nnode #true",
        .{},
    ));
}

test "mode auto nhận diện version marker có Unicode whitespace" {
    var marked = try parseFromSlice(testing.allocator, "/-\u{a0}kdl-version\u{a0}1\nnode \"value\"", .{});
    defer marked.deinit();
    try testing.expectEqual(.v1, marked.version);
    try testing.expectError(error.SyntaxError, parseFromSlice(
        testing.allocator,
        "/-\u{a0}kdl-version\u{a0}2\nnode true",
        .{},
    ));
}

test "mode auto trả về diagnostic của lần parse đi được xa hơn" {
    var diag: Diagnostics = .{};
    const v2_farther = "node #true key=";
    try testing.expectError(error.SyntaxError, parseFromSlice(
        testing.allocator,
        v2_farther,
        .{ .diagnostics = &diag },
    ));
    try testing.expectEqual(v2_farther.len, diag.offset);

    const v1_farther = "node true key=";
    try testing.expectError(error.SyntaxError, parseFromSlice(
        testing.allocator,
        v1_farther,
        .{ .diagnostics = &diag },
    ));
    try testing.expectEqual(v1_farther.len, diag.offset);
}

test "v1: quoted string chấp nhận escape slash và reject escape chỉ có ở v2" {
    var doc = try parseFromSlice(testing.allocator, "node \"a\\/b\"", .{ .version = .v1 });
    defer doc.deinit();
    try testing.expectEqualStrings("a/b", doc.node("node").?.arg(0).?.string.value);
    try testing.expectError(error.SyntaxError, parseFromSlice(
        testing.allocator,
        "node \"a\\sb\"",
        .{ .version = .v1 },
    ));
}

test "mode ép version áp dụng rule identifier và newline VT" {
    for ([_][]const u8{ "<node", "node foo,bar" }) |source| {
        try testing.expectError(error.SyntaxError, parseFromSlice(
            testing.allocator,
            source,
            .{ .version = .v1 },
        ));
    }
    var v2 = try parseFromSlice(testing.allocator, "<node", .{ .version = .v2 });
    v2.deinit();

    const comments = "// comment\x0bstill comment\nnode";
    var v1_comments = try parseFromSlice(testing.allocator, comments, .{ .version = .v1 });
    defer v1_comments.deinit();
    try testing.expectEqual(@as(usize, 1), v1_comments.nodes.items.len);
    var v2_comments = try parseFromSlice(testing.allocator, comments, .{ .version = .v2 });
    defer v2_comments.deinit();
    try testing.expectEqual(@as(usize, 2), v2_comments.nodes.items.len);
}

test "version marker sai grammar trở thành slashdash, node bình thường" {
    var doc = try parseTest("/- kdl-version 3\nnode");
    defer doc.deinit();
    try testing.expectEqual(.v2, doc.version);
    try testing.expectEqual(@as(usize, 1), doc.nodes.items.len);
}

test "BOM chỉ hợp lệ ở đầu file" {
    var doc = try parseTest("\u{FEFF}node");
    defer doc.deinit();
    try testing.expectEqualStrings("node", doc.nodes.items[0].name.value);
}

test "lỗi: thiếu whitespace trước entry" {
    try expectSyntaxError("foo\"bar\"", "whitespace", 3);
    try expectSyntaxError("foo(u8)1", "whitespace", 3);
}

test "lỗi: keyword thiếu '#' ở đầu" {
    try expectSyntaxError("node true", "leading '#'", 5);
    try expectSyntaxError("inf", "leading '#'", 0);
}

test "lỗi syntax" {
    try expectSyntaxError("node \"un-closed", "string", 5);
    try expectSyntaxError("/* un-closed", "block comment", 0);
    try expectSyntaxError("}", "unexpected '}'", 0);
    try expectSyntaxError("node {", "expected '}'", 6);
}

test "lỗi: có nội dung thừa sau ký tự nối dòng" {
    try expectSyntaxError("node \\ 1", "line continuation", 7);
}

test "lỗi: thiếu value sau '=' hoặc type annotation" {
    try expectSyntaxError("node key=", "expected a value", 9);
    try expectSyntaxError("node (u8)", "expected a value", 9);
}

test "diagnostic: line và column đánh số từ 1" {
    var diag: Diagnostics = .{};
    try testing.expectError(error.SyntaxError, parseFromSlice(
        testing.allocator,
        "node\nbád .5\n",
        .{ .diagnostics = &diag },
    ));
    // "bád" = 3 code point (4 byte) + 1 space → `.5` nằm ở cột 5, dòng 2.
    try testing.expectEqual(@as(usize, 10), diag.offset);
    try testing.expectEqual(@as(usize, 2), diag.line);
    try testing.expectEqual(@as(usize, 5), diag.column);

    try testing.expectError(error.SyntaxError, parseFromSlice(
        testing.allocator,
        "a\r\nb\r\nnode .5",
        .{ .diagnostics = &diag },
    ));
    try testing.expectEqual(@as(usize, 3), diag.line);
    try testing.expectEqual(@as(usize, 6), diag.column);
}

test "UTF-8 sai format trả về error.InvalidUtf8" {
    var diag: Diagnostics = .{};
    try testing.expectError(error.InvalidUtf8, parseFromSlice(
        testing.allocator,
        "node \xff\xfe",
        .{ .diagnostics = &diag },
    ));
    try testing.expectEqual(@as(usize, 5), diag.offset);
}

fn allocationFailureParse(gpa: Allocator, source: []const u8, options: ParseOptions) !void {
    var doc = try parseFromSlice(gpa, source, options);
    doc.deinit();
}

test "allocator fail vẫn cleanup sạch khi ép v1 và khi auto-fallback" {
    try testing.checkAllAllocationFailures(
        testing.allocator,
        allocationFailureParse,
        .{ "node true r#\"value\"#", ParseOptions{ .version = .v1 } },
    );
    try testing.checkAllAllocationFailures(
        testing.allocator,
        allocationFailureParse,
        .{ "node true r#\"value\"#", ParseOptions{} },
    );
}

test "identifier bắt đầu bằng '_' là string, không phải number" {
    var doc = try parseTest("node _12");
    defer doc.deinit();
    try testing.expectEqualStrings("_12", doc.node("node").?.arg(0).?.asString().?);
}

test "lồng sâu quá max_depth không bị crash" {
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(testing.allocator);
    for (0..200) |_| try buf.appendSlice(testing.allocator, "n {");
    for (0..200) |_| try buf.appendSlice(testing.allocator, "}");
    try testing.expectError(error.SyntaxError, parseTest(buf.items));
}

test "ví dụ tổng hợp từ spec.md" {
    var doc = try parseTest(
        \\foo {
        \\    bar
        \\}
        \\baz
        \\foo2 1 key=val 3 {
        \\    bar
        \\    (role)baz 1 2
        \\}
        \\my-node 1 2 \  // comments are ok after \
        \\        3 4    // This is the actual end of the Node.
        \\node1 a=1 a=2
        \\parent { child1; child2 }
        \\node2 (u8)123
        \\node3 prop=(regex).*
        \\(published)date "1970-01-01"
        \\(contributor)person name="Foo McBar"
        \\bool-node #true value=#false
        \\null-node #null key=#null
    );
    defer doc.deinit();
    try testing.expectEqual(@as(usize, 12), doc.nodes.items.len);

    const foo2 = doc.node("foo2").?;
    try testing.expectEqualStrings("val", foo2.prop("key").?.asString().?);
    try testing.expectEqual(@as(i128, 3), foo2.arg(1).?.integer.value);
    try testing.expectEqualStrings("role", foo2.child("baz").?.type_annotation.?.value);

    try testing.expectEqual(@as(i128, 4), doc.node("my-node").?.arg(3).?.integer.value);
    try testing.expectEqual(@as(u8, 2), try doc.node("node1").?.prop("a").?.asInt(u8));
    try testing.expectEqualStrings(".*", doc.node("node3").?.prop("prop").?.asString().?);
    try testing.expectEqualStrings("Foo McBar", doc.node("person").?.prop("name").?.asString().?);
    try testing.expect(doc.node("null-node").?.prop("key").?.* == .null);
}

test "escape whitespace trong quoted string được parse đúng" {
    var doc = try parseTest("node \"Hello \\\n    World\"");
    defer doc.deinit();
    try testing.expectEqualStrings("Hello World", doc.node("node").?.arg(0).?.asString().?);
}
