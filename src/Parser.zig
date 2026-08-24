const std = @import("std");
const Allocator = std.mem.Allocator;
const Tokenizer = @import("Tokenizer.zig");
const Token = Tokenizer.Token;
const Document = @import("Document.zig");
const Node = Document.Node;
const Entry = Document.Entry;
const Block = Document.Block;
const Value = Document.Value;
const String = Document.String;
const Trivia = Document.Trivia;
const string = @import("string.zig");
const number = @import("number.zig");
const marker = @import("marker.zig");

const Parser = @This();

gpa: Allocator,
/// Chuỗi decode được (5-6% còn lại sau khi mượn source) sống ở arena của
/// Document, không free lẻ — xem `Document.String.value`.
arena: Allocator,
source: [:0]const u8,
tokens: TokenList.Slice,
tok_i: TokenIndex,
diagnostics: ?*Diagnostics,
/// Độ sâu lồng children block hiện tại (tránh stack overflow với input rác).
depth: usize,
version: Document.Version,

pub const ByteOffset = u32;

pub const TokenList = std.MultiArrayList(struct {
    tag: Token.Tag,
    start: ByteOffset,
});

/// Index trỏ vào `tokens`.
pub const TokenIndex = u32;

const max_depth = 128;

pub const ParseOptions = struct {
    /// .auto: marker quyết định version; không có marker thì thử v2 rồi fallback về v1.
    version: enum { auto, v1, v2 } = .auto,
    /// Cho debug: để nhận vị trí và message khi có lỗi.
    diagnostics: ?*Diagnostics = null,
};

pub const Diagnostics = struct {
    /// Luôn là static string; không cần free.
    message: []const u8 = "",
    offset: usize = 0,
    line: usize = 0, // đánh số từ 1
    column: usize = 0, // đánh số từ 1, đếm theo code point
};

pub const ParseError = error{ SyntaxError, InvalidUtf8, OutOfMemory };

/// Document sở hữu bản copy của toàn bộ data; có thể bỏ `source` ngay sau khi hàm return.
pub fn parseFromSlice(gpa: Allocator, source: []const u8, options: ParseOptions) ParseError!Document {
    if (options.diagnostics) |d| d.* = .{};
    if (findInvalidUtf8(source)) |offset| {
        if (options.diagnostics) |d| setDiagForSource(d, source, "invalid UTF-8", offset);
        return error.InvalidUtf8;
    }

    const version_marker = if (marker.probe(source)) |m| m.version else null;
    const forced: ?Document.Version = switch (options.version) {
        .v1 => .v1,
        .v2 => .v2,
        .auto => version_marker,
    };
    if (forced) |version| {
        return parseVersionAttempt(gpa, source, version, version_marker, options.diagnostics);
    }

    var v2_diag: Diagnostics = .{};
    return parseVersionAttempt(gpa, source, .v2, null, &v2_diag) catch |err| switch (err) {
        error.SyntaxError => {
            var v1_diag: Diagnostics = .{};
            return parseVersionAttempt(gpa, source, .v1, null, &v1_diag) catch |v1_err| switch (v1_err) {
                error.SyntaxError => {
                    const chosen = if (v1_diag.offset > v2_diag.offset) v1_diag else v2_diag;
                    if (options.diagnostics) |d| d.* = chosen;
                    return error.SyntaxError;
                },
                else => |fatal| return fatal,
            };
        },
        else => |fatal| return fatal,
    };
}

fn parseVersionAttempt(
    gpa: Allocator,
    source: []const u8,
    version: Document.Version,
    marker_version: ?Document.Version,
    diagnostics: ?*Diagnostics,
) ParseError!Document {
    var doc: Document = .init(gpa);
    errdefer doc.deinit();
    doc.source = try gpa.dupeZ(u8, source);
    // `return doc` copy doc TRƯỚC khi defer chạy, nên state phải ghi lại tay ở
    // đường thành công. errdefer đăng ký sau nên chạy trước `errdefer doc.deinit()`.
    var arena_holder: std.heap.ArenaAllocator = undefined;
    const arena = doc.arenaAllocator(&arena_holder);
    errdefer doc.arena = arena_holder.state;
    var p: Parser = .{
        .gpa = gpa,
        .arena = arena,
        .source = doc.source.?,
        .tokens = undefined,
        .tok_i = 0,
        .diagnostics = diagnostics,
        .depth = 0,
        .version = version,
    };

    // TODO: điểu chỉnh lại cho phù hợp, đang set theo cảm tính
    const estimated_token_count = source.len / 8;

    var tokens: TokenList = try .initCapacity(gpa, estimated_token_count);
    defer tokens.deinit(gpa);

    var tokenizer: Tokenizer = .init(doc.source.?, version);
    while (true) {
        const token = tokenizer.next();
        try tokens.append(gpa, .{
            .tag = token.tag,
            .start = @intCast(token.start),
        });
        if (token.tag == .eof) break;
    }

    var tokens_slice = tokens.toOwnedSlice();
    defer tokens_slice.deinit(gpa);
    p.tokens = tokens_slice;

    _ = p.consume(.bom); // BOM hợp lệ

    const initial: Pending = .{ .start = p.tokenStart(p.tok_i) };

    doc.version = version;
    const parsed_marker = p.parseVersion() catch null;
    if (marker_version) |expected| {
        if (parsed_marker == null or parsed_marker.? != expected or expected != doc.version)
            return p.fail("version marker conflicts with forced parser version", initial.start);
    }
    try p.parseNodes(&doc.nodes, &doc.comments, .top, initial);
    doc.arena = arena_holder.state;
    return doc;
}

/// Marker probe cố tình rất hẹp: chỉ marker hoàn chỉnh ở đầu document
/// (sau BOM UTF-8 nếu có) mới chọn được attempt. Chuỗi nhìn giống marker
/// nhưng sai format vẫn là slashdash node bình thường, để parser xử lý.
// ─────────────────────────── Trivia span ───────────────────────────

const Pending = struct {
    start: usize,
};

fn triviaSpan(p: *const Parser, start: usize, end: usize) Trivia {
    return p.source[start..end];
}

fn pendRawEnd(p: *const Parser, pend: Pending, end: usize) Trivia {
    return p.triviaSpan(pend.start, end);
}

fn pendRaw(p: *const Parser, pend: Pending) Trivia {
    return p.pendRawEnd(pend, p.tokenStart(p.tok_i));
}

/// Field rỗng: trivia là slice len 0, type_annotation là optional null.
fn extraFieldSet(v: anytype) bool {
    return switch (@typeInfo(@TypeOf(v))) {
        .optional => v != null,
        else => v.len != 0,
    };
}

/// Cấp phát Extra nếu có ít nhất một field khác rỗng; toàn rỗng trả null
/// node/entry chỉ có trivia hot (đa số trong file thật) không tốn allocation.
fn createExtra(p: *Parser, comptime T: type, extra: T) Allocator.Error!?*T {
    inline for (@typeInfo(T).@"struct".fields) |f| {
        if (extraFieldSet(@field(extra, f.name))) {
            const x = try p.gpa.create(T);
            x.* = extra;
            return x;
        }
    }
    return null;
}

// ───────────────────────── Token & skip ─────────────────────────

fn tokenTag(p: *const Parser, token_index: TokenIndex) Token.Tag {
    return p.tokens.items(.tag)[token_index];
}

fn tokenStart(p: *const Parser, token_index: TokenIndex) ByteOffset {
    return p.tokens.items(.start)[token_index];
}

fn advance(p: *Parser) void {
    p.tok_i += 1;
}

fn consume(p: *Parser, token_tag: Token.Tag) ?TokenIndex {
    if (p.tokenTag(p.tok_i) == token_tag) {
        defer p.advance();
        return p.tok_i;
    }
    return null;
}

fn expect(p: *Parser, token_tag: Token.Tag, msg: []const u8) !void {
    if (p.tokenTag(p.tok_i) == token_tag) {
        return p.advance();
    }
    return p.fail(msg, p.tokenStart(p.tok_i));
}

fn expectString(p: *Parser, comptime msg: []const u8) ParseError!String {
    switch (p.tokenTag(p.tok_i)) {
        .identifier, .quoted_string, .raw_string, .multiline_string, .raw_multiline_string => {
            const s = try p.decodeStringToken(p.tok_i);
            p.advance();
            return s;
        },
        else => return p.failExpected(msg),
    }
}

fn tokText(p: *const Parser, tok_i: TokenIndex) []const u8 {
    return p.source[p.tokenStart(tok_i)..p.tokenStart(tok_i + 1)];
}

/// Token `\` đã được consume; phần còn lại của escline: ws* (single-line-comment |
/// newline | eof).
fn finishEscline(p: *Parser) ParseError!void {
    while (p.tokenTag(p.tok_i) == .whitespace or p.tokenTag(p.tok_i) == .multi_line_comment) p.advance();
    switch (p.tokenTag(p.tok_i)) {
        .newline => p.advance(),
        .single_line_comment => {
            p.advance();
            if (p.tokenTag(p.tok_i) == .newline) p.advance();
        },
        .eof => switch (p.version) {
            .v1 => return p.failExpected("expected newline after '\\' line continuation"),
            .v2 => {},
        },
        else => return p.failExpected("expected newline after '\\' line continuation"),
    }
}

/// node-space*: whitespace bên trong node; newline phải đi qua escline.
/// Trả về true nếu consume được ít nhất một token.
fn skipNodeSpace(p: *Parser) ParseError!bool {
    var any = false;
    while (true) {
        switch (p.tokenTag(p.tok_i)) {
            .whitespace => p.advance(),
            .multi_line_comment => {
                p.advance();
            },
            .escline => {
                p.advance();
                try p.finishEscline();
            },
            else => return any,
        }
        any = true;
    }
}

/// line-space*: whitespace giữa các node; bao gồm cả newline, line comment và escline.
fn skipLineSpace(p: *Parser) ParseError!void {
    while (true) {
        switch (p.tokenTag(p.tok_i)) {
            .whitespace,
            .newline,
            .single_line_comment,
            .multi_line_comment,
            => {
                p.advance();
            },
            .escline => {
                p.advance();
                try p.finishEscline();
            },
            else => return,
        }
    }
}

// ─────────────────────────── Grammar ───────────────────────────

/// `version := '/-' unicode-space* 'kdl-version' unicode-space+ ('1'|'2')
/// unicode-space* newline`
/// chỉ ở đầu document (sau BOM), chỗ khác thì lỗi
/// Không match chính xác thì backtrack: `/- kdl-version 3` vẫn là slashdash node bình thường.
fn parseVersion(p: *Parser) !Document.Version {
    const saved = p.tok_i;
    errdefer p.tok_i = saved;
    _ = p.consume(.slashdash) orelse return error.MissingVersion;
    _ = p.consume(.whitespace);
    const ident_token = p.consume(.identifier) orelse return error.UnknownVersion;
    if (!std.mem.eql(u8, p.tokText(ident_token), "kdl-version")) {
        return error.MissingVersion;
    }
    _ = p.consume(.whitespace) orelse return error.UnknownVersion;
    const number_token = p.consume(.number) orelse return error.UnknownVersion;
    const text = p.tokText(number_token);
    const version: Document.Version = if (std.mem.eql(u8, text, "2"))
        .v2
    else if (std.mem.eql(u8, text, "1"))
        .v1
    else
        return error.UnknownVersion;
    _ = p.consume(.whitespace);
    _ = p.consume(.newline) orelse return error.MissingVersion;
    return version;
}

const NodesCtx = enum { top, block };

/// List đã parse xong thì không append nữa, trả lại phần capacity mà ArrayList
/// cấp dư lúc grow. Trên config thật khoản dư này chiếm 20-30% DOM.
/// Dùng bản Precise để OOM nổi lên thành lỗi thay vì bị nuốt.
fn trimCapacity(p: *Parser, comptime T: type, list: *std.ArrayList(T)) Allocator.Error!void {
    if (list.capacity > list.items.len) try list.shrinkAndFreePrecise(p.gpa, list.items.len);
}

/// `nodes := (line-space* node)* line-space*`. Dừng ở EOF (cho top node) hoặc `}`
/// (block, không consume nó). Trivia sau node cuối được đưa vào `close`.
fn parseNodes(
    p: *Parser,
    list: *std.ArrayList(Node),
    doc_comments: *Document.Comment,
    comptime ctx: NodesCtx,
    initial: Pending,
) ParseError!void {
    var pend = initial;
    while (true) {
        try p.skipLineSpace();
        switch (p.tokenTag(p.tok_i)) {
            .eof => {
                if (ctx == .block)
                    return p.fail("expected '}' to close children block", p.tokenStart(p.tok_i));
                if (list.items.len == 0 and doc_comments.leading.len == 0)
                    doc_comments.leading = p.pendRaw(pend)
                else
                    doc_comments.trailing = p.pendRaw(pend);
                try p.trimCapacity(Node, list);
                return;
            },
            .r_brace => {
                if (ctx == .top)
                    return p.fail("unexpected '}' outside children block", p.tokenStart(p.tok_i));
                if (list.items.len == 0 and doc_comments.leading.len == 0)
                    doc_comments.leading = p.pendRaw(pend)
                else
                    doc_comments.trailing = p.pendRaw(pend);
                try p.trimCapacity(Node, list);
                return;
            },
            .slashdash => {
                // Node slashdash được parse đầy đủ rồi bỏ đi; text gốc vẫn
                // nằm trong trivia span đang mở (phần đuôi bị bỏ cũng nằm
                // trong span, không tính marker).
                p.advance();
                try p.skipLineSpace();
                var discarded = try p.parseNode("");
                discarded.deinit(p.gpa);
            },
            else => {
                const leading: Trivia = if (list.items.len == 0 and doc_comments.leading.len == 0) blk: {
                    doc_comments.leading = p.pendRaw(pend);
                    break :blk "";
                } else p.pendRaw(pend);
                var n = try p.parseNode(leading); // parseNode sở hữu `leading`, kể cả khi lỗi
                errdefer n.deinit(p.gpa);
                try list.append(p.gpa, n);
                pend = .{ .start = p.tokenStart(p.tok_i) };
            },
        }
    }
}

/// `base-node node-terminator`. Nhận ownership của `leading`.
fn parseNode(p: *Parser, leading: Trivia) ParseError!Node {
    var n: Node = .{ .comments = .{ .leading = leading }, .name = .{ .value = "" } };
    // Field trivia hiếm gom trên stack; chỉ cấp phát khi có field khác rỗng.
    var extra: Node.Extra = .{};
    errdefer n.deinit(p.gpa);

    if (p.tokenTag(p.tok_i) == .l_paren) {
        extra.type_annotation = try p.parseTypeAnnotation(
            &extra.before_ty_name,
            &extra.after_ty_name,
        );
        switch (p.version) {
            .v1 => {},
            .v2 => {
                const pend: Pending = .{ .start = p.tokenStart(p.tok_i) };
                _ = try p.skipNodeSpace();
                extra.after_ty = p.pendRaw(pend);
            },
        }
    }
    n.name = try p.expectString("expected node name");

    var had_sep = false;
    var seen_sd_children = false;
    var pend: Pending = .{ .start = p.tokenStart(p.tok_i) };

    while (true) {
        if (try p.skipNodeSpace()) had_sep = true;
        switch (p.tokenTag(p.tok_i)) {
            .slashdash => {
                p.advance();
                try p.skipLineSpace(); // sau /- cho phép newline/comment
                if (p.tokenTag(p.tok_i) == .l_brace) {
                    var blk = try p.parseChildren();
                    blk.deinit(p.gpa);
                    seen_sd_children = true;
                } else {
                    if (n.children != null or seen_sd_children)
                        return p.fail("only children blocks may follow a children block", p.tokenStart(p.tok_i));
                    var e = try p.parseEntry("");
                    e.deinit(p.gpa);
                }
                had_sep = false;
            },
            .l_brace => {
                if (n.children != null)
                    return p.fail("node already has a children block", p.tokenStart(p.tok_i));
                n.comments.before_children = p.pendRaw(pend);
                n.children = try p.parseChildren();
                pend = .{ .start = p.tokenStart(p.tok_i) };
                had_sep = false;
            },
            .identifier,
            .quoted_string,
            .raw_string,
            .multiline_string,
            .raw_multiline_string,
            .number,
            .kw_true,
            .kw_false,
            .kw_null,
            .kw_inf,
            .kw_neg_inf,
            .kw_nan,
            .l_paren,
            => {
                if (n.children != null or seen_sd_children)
                    return p.fail("entries must come before any children block", p.tokenStart(p.tok_i));
                if (!had_sep)
                    return p.fail("expected whitespace before entry", p.tokenStart(p.tok_i));
                const el = p.pendRaw(pend);
                var e = try p.parseEntry(el); // parseEntry sở hữu `el`
                {
                    errdefer e.deinit(p.gpa);
                    try n.entries.append(p.gpa, e);
                }
                pend = .{ .start = p.tokenStart(p.tok_i) };
                had_sep = false;
            },
            else => break,
        }
    }

    // node-terminator := single-line-comment | newline | ';' | eof;
    // `}` kết thúc node nhưng thuộc về block cha (không consume).
    switch (p.tokenTag(p.tok_i)) {
        .newline => {
            extra.before_terminator = p.pendRaw(pend);
            n.comments.terminator = p.triviaSpan(p.tokenStart(p.tok_i), p.tokenStart(p.tok_i + 1));
            p.advance();
        },
        .single_line_comment => {
            extra.before_terminator = p.pendRaw(pend);
            const start = p.tokenStart(p.tok_i);
            p.advance();
            if (p.tokenTag(p.tok_i) == .newline) p.advance();
            n.comments.terminator = p.triviaSpan(start, p.tokenStart(p.tok_i));
        },
        .semicolon => {
            extra.before_terminator = p.pendRaw(pend);
            n.comments.terminator = p.triviaSpan(p.tokenStart(p.tok_i), p.tokenStart(p.tok_i + 1));
            p.advance();
            const trailing_start = p.tokenStart(p.tok_i);
            while (p.tokenTag(p.tok_i) == .whitespace) p.advance();
            if (p.tokenTag(p.tok_i) == .single_line_comment) {
                p.advance();
            }
            if (p.tokenTag(p.tok_i) == .newline) p.advance();
            n.comments.trailing = p.triviaSpan(trailing_start, p.tokenStart(p.tok_i));
        },
        .eof => {
            extra.before_terminator = p.pendRaw(pend);
        },
        .r_brace => {
            switch (p.version) {
                .v1 => return p.failExpected("expected ';' or newline before '}'"),
                .v2 => {},
            }
            extra.before_terminator = p.pendRaw(pend);
        },
        else => return p.failExpected("expected ';', newline, or end of block after node"),
    }
    n.extra = try p.createExtra(Node.Extra, extra);
    try p.trimCapacity(Entry, &n.entries);
    return n;
}

/// `node-children := '{' nodes final-node? '}'`. Nhận ownership của `leading`.
fn parseChildren(p: *Parser) ParseError!Block {
    var blk: Block = .{};
    errdefer blk.deinit(p.gpa);
    if (p.depth >= max_depth)
        return p.fail("children blocks nested too deeply", p.tokenStart(p.tok_i));
    p.depth += 1;
    defer p.depth -= 1;
    try p.expect(.l_brace, "expected '{'");
    try p.parseNodes(&blk.nodes, &blk.comments, .block, .{ .start = p.tokenStart(p.tok_i) });
    p.advance(); // parseNodes(.block) chỉ return khi đang đứng ở '}'.
    return blk;
}

/// `node-prop-or-arg := prop | value`. Nhận ownership của `leading`.
fn parseEntry(p: *Parser, leading: Trivia) ParseError!Entry {
    var e: Entry = .{ .comments = .{ .leading = leading }, .value = .null };
    var extra: Entry.Extra = .{};
    errdefer e.deinit(p.gpa);

    switch (p.tokenTag(p.tok_i)) {
        // Bắt đầu bằng type annotation thì chắc chắn là typed argument.
        .l_paren => {
            extra.type_annotation = try p.parseTypeAnnotation(
                &extra.before_ty_name,
                &extra.after_ty_name,
            );
            switch (p.version) {
                .v1 => {},
                .v2 => {
                    const pend: Pending = .{ .start = p.tokenStart(p.tok_i) };
                    _ = try p.skipNodeSpace();
                    extra.after_ty = p.pendRaw(pend);
                },
            }
            e.value = try p.parseValueToken();
        },
        // String có thể là property key hoặc argument, lookahead tìm '='.
        .identifier, .quoted_string, .raw_string, .multiline_string, .raw_multiline_string => {
            const key_tok_i = p.tok_i;
            p.advance();
            const saved = p.tok_i;
            const pend: Pending = .{ .start = p.tokenStart(p.tok_i) };
            switch (p.version) {
                .v1 => {},
                .v2 => _ = try p.skipNodeSpace(),
            }
            if (p.tokenTag(p.tok_i) == .equal) {
                const eq_at = p.tokenStart(p.tok_i);
                p.advance();
                e.key = try p.decodeStringToken(key_tok_i);
                extra.after_key = p.pendRawEnd(pend, eq_at);
                const pend2: Pending = .{ .start = p.tokenStart(p.tok_i) };
                switch (p.version) {
                    .v1 => {},
                    .v2 => _ = try p.skipNodeSpace(),
                }
                extra.after_eq = p.pendRaw(pend2);
                if (p.tokenTag(p.tok_i) == .l_paren) {
                    extra.type_annotation = try p.parseTypeAnnotation(
                        &extra.before_ty_name,
                        &extra.after_ty_name,
                    );
                    const pend3: Pending = .{ .start = p.tokenStart(p.tok_i) };
                    switch (p.version) {
                        .v1 => {},
                        .v2 => {
                            _ = try p.skipNodeSpace();
                            extra.after_ty = p.pendRaw(pend3);
                        },
                    }
                }
                e.value = try p.parseValueToken();
            } else {
                p.tok_i = saved;
                // Phải dùng biến tạm: `e.value = .{ .string = try ... }` ghi tag
                // .string vào e.value TRƯỚC khi decode xong (result location)
                // decode lỗi sẽ khiến errdefer free một pointer undefined.
                switch (p.version) {
                    .v1 => if (p.tokenTag(key_tok_i) == .identifier)
                        return p.fail("bare identifiers are not KDL v1 string values", p.tokenStart(key_tok_i)),
                    .v2 => {},
                }
                const s = try p.decodeStringToken(key_tok_i);
                e.value = .{ .string = s };
            }
        },
        else => {
            e.value = try p.parseValueToken();
        },
    }
    e.extra = try p.createExtra(Entry.Extra, extra);
    return e;
}

/// `type := '(' node-space* string node-space* ')'`. Comment bên trong cặp
/// ngoặc được gom vào `lead` (vị trí giữ trivia gần nhất).
fn parseTypeAnnotation(
    p: *Parser,
    before_ty_name: *Trivia,
    after_ty_name: *Trivia,
) ParseError!String {
    try p.expect(.l_paren, "expected '(' to open type annotation");
    const pend: Pending = .{ .start = p.tokenStart(p.tok_i) };
    switch (p.version) {
        .v1 => {},
        .v2 => {
            _ = try p.skipNodeSpace();
            before_ty_name.* = p.pendRaw(pend);
        },
    }
    const s = try p.expectString("expected type annotation string");
    const pend2: Pending = .{ .start = p.tokenStart(p.tok_i) };
    switch (p.version) {
        .v1 => {},
        .v2 => {
            _ = try p.skipNodeSpace();
            after_ty_name.* = p.pendRaw(pend2);
        },
    }
    try p.expect(.r_paren, "expected ')' to close type annotation");
    return s;
}

/// Decode một string token (KHÔNG consume, caller tự advance sau khi chắc chắn
/// token được dùng, tránh khoảng hở gây leak khi lookahead prop/arg).
fn decodeStringToken(p: *Parser, tok_i: TokenIndex) ParseError!String {
    const text = p.source[p.tokenStart(tok_i)..p.tokenStart(tok_i + 1)];
    const tag = p.tokenTag(tok_i);
    switch (tag) {
        // Identifier và raw string là subslice nguyên văn của source: mượn thẳng.
        .identifier => return .{
            .value = text,
            .style = .identifier,
        },
        .raw_string => return .{
            .value = switch (p.version) {
                .v1 => string.decodeRawV1(text),
                .v2 => string.decodeRaw(text),
            },
            .style = .{ .raw = hashStyle(text) },
        },
        .quoted_string, .multiline_string, .raw_multiline_string => {
            // Quoted không chứa '\\' thì nội dung cũng nguyên văn. Multi-line
            // luôn phải dedent nên không mượn được.
            if (tag == .quoted_string and std.mem.indexOfScalar(u8, text, '\\') == null)
                return .{ .value = text[1 .. text.len - 1], .style = .quoted };

            const kind: string.Kind = switch (tag) {
                .quoted_string => .quoted,
                .multiline_string => .multiline,
                .raw_multiline_string => .raw_multiline,
                else => unreachable,
            };
            var aw: std.Io.Writer.Allocating = .init(p.gpa);
            defer aw.deinit();
            const result = (switch (p.version) {
                .v1 => string.decodeQuotedV1Write(&aw.writer, text),
                .v2 => string.decodeWrite(p.gpa, &aw.writer, kind, text),
            }) catch |e| switch (e) {
                error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
                else => unreachable,
            };
            switch (result) {
                .success => {},
                .failure => |e| return p.fail(e.message(), p.tokenStart(tok_i) + e.offset()),
            }
            const style: String.Style = switch (tag) {
                .quoted_string => .quoted,
                .multiline_string => .multiline,
                .raw_multiline_string => .{ .multiline_raw = hashStyle(text) },
                else => unreachable,
            };
            return .{ .value = try p.arena.dupe(u8, aw.written()), .style = style };
        },
        else => unreachable, // caller đã check tag từ trước
    }
}

/// Số dấu hash của raw string là style hint để emitter giữ nguyên delimiter gốc.
fn hashStyle(text: []const u8) u32 {
    var n: usize = 0;
    if (text[0] == 'r') n = 1;
    while (text[n] == '#') n += 1;
    return @intCast(n - @intFromBool(text[0] == 'r'));
}

/// `value := type? node-space* (string | number | keyword)` (phần sau type anon).
fn parseValueToken(p: *Parser) ParseError!Value {
    const i = p.tok_i;
    switch (p.tokenTag(i)) {
        .identifier,
        .quoted_string,
        .raw_string,
        .multiline_string,
        .raw_multiline_string,
        => {
            switch (p.version) {
                .v1 => if (p.tokenTag(i) == .identifier)
                    return p.fail("bare identifiers are not KDL v1 string values", p.tokenStart(i)),
                .v2 => {},
            }
            const s = try p.decodeStringToken(i);
            p.advance();
            return .{ .string = s };
        },
        .number => {
            const value = try number.decode(p.arena, p.source[p.tokenStart(p.tok_i)..p.tokenStart(p.tok_i + 1)]);
            p.advance();
            return value;
        },
        .kw_true => {
            p.advance();
            return .fromBool(true);
        },
        .kw_false => {
            p.advance();
            return .fromBool(false);
        },
        .kw_null => {
            p.advance();
            return .null;
        },
        .kw_inf => {
            p.advance();
            return .fromFloat(std.math.inf(f64));
        },
        .kw_neg_inf => {
            p.advance();
            return .fromFloat(-std.math.inf(f64));
        },
        .kw_nan => {
            p.advance();
            return .fromFloat(std.math.nan(f64));
        },
        else => return p.failExpected("expected a value"),
    }
}

fn fail(p: *Parser, msg: []const u8, offset: usize) error{SyntaxError} {
    p.setDiag(msg, offset);
    return error.SyntaxError;
}

fn failExpected(p: *Parser, comptime msg: []const u8) error{SyntaxError} {
    if (p.tokenTag(p.tok_i) == .invalid) return p.fail(p.invalidMessage(), p.tokenStart(p.tok_i));
    return p.fail(msg, p.tokenStart(p.tok_i));
}

fn invalidMessage(p: *Parser) []const u8 {
    const text = p.tokText(p.tok_i);
    if (Tokenizer.keywords.get(text) != null)
        return "keywords must be written with a leading '#' (e.g. #true)";
    if (std.mem.startsWith(u8, text, "/*"))
        return "unterminated block comment";
    if (text.len > 0 and (text[0] == '"' or (text[0] == '#' and std.mem.indexOfScalar(u8, text, '"') != null)))
        return "unterminated or malformed string";
    return "invalid token (malformed syntax or disallowed code point)";
}

fn setDiag(p: *Parser, msg: []const u8, offset: usize) void {
    const d = p.diagnostics orelse return;
    setDiagForSource(d, p.source, msg, offset);
}

fn setDiagForSource(d: *Diagnostics, source: []const u8, msg: []const u8, offset: usize) void {
    var line: usize = 1;
    var column: usize = 1;
    var i: usize = 0;
    while (i < offset) {
        const b = source[i];
        if (b == '\r') {
            line += 1;
            column = 1;
            // Sentinel đảm bảo đọc source[i+1] an toàn; CRLF tính là MỘT newline.
            i += if (i + 1 < source.len and source[i + 1] == '\n') @as(usize, 2) else 1;
            continue;
        }
        if (b == '\n' or b == 0x0B or b == 0x0C) {
            line += 1;
            column = 1;
            i += 1;
            continue;
        }
        if (b < 0x80) {
            column += 1;
            i += 1;
            continue;
        }
        const len = std.unicode.utf8ByteSequenceLength(b) catch {
            column += 1;
            i += 1;
            continue;
        };
        if (i + len > source.len) {
            column += 1;
            i += 1;
            continue;
        }
        const cp = std.unicode.utf8Decode(source[i..][0..len]) catch {
            column += 1;
            i += 1;
            continue;
        };
        switch (cp) {
            0x85, 0x2028, 0x2029 => {
                line += 1;
                column = 1;
            },
            else => column += 1,
        }
        i += len;
    }
    d.* = .{ .message = msg, .offset = offset, .line = line, .column = column };
}

fn findInvalidUtf8(src: []const u8) ?usize {
    var i: usize = 0;
    while (i < src.len) {
        const b = src[i];
        if (b < 0x80) {
            i += 1;
            continue;
        }
        const len = std.unicode.utf8ByteSequenceLength(b) catch return i;
        if (i + len > src.len) return i;
        _ = std.unicode.utf8Decode(src[i..][0..len]) catch return i;
        i += len;
    }
    return null;
}

test {
    _ = @import("parser_tests.zig");
}
