//! KDL v1/v2 emitter: Document → text (called by Document.format).
//!
//! Two modes (PLAN.md section 2):
//!
//! - `.preserve` preserve trivia (comments/blank lines/esclines/slashdash
//!   already stored in trivia text), re-indent to the current depth, limit to
//!   one consecutive blank line; render values according to style hints, falling
//!   back to the nearest valid style when a hint is invalid for the content.
//! - `.canonical` discard all trivia and render purely from values according to
//!   "Translation Rules" of the kdl-org test suite (tests/upstream/README.md):
//!   `name <args> <props sorted alphabetically, last duplicate key wins> <children
//!   if non-empty>`, strings as identifier-if-possible-otherwise-quoted, numbers
//!   in the simplest decimal form, and large-|exp| floats in E-notation.
//!
//! The emitter does not allocate: canonical property sorting uses selection
//! scanning O(n²) over entries (n is small), and floats render through a stack buffer.
const std = @import("std");
const Writer = std.Io.Writer;
const Document = @import("Document.zig");
const Node = Document.Node;
const Entry = Document.Entry;
const Value = Document.Value;
const String = Document.String;
const FormatOptions = Document.FormatOptions;
const string = @import("string.zig");
const marker = @import("marker.zig");
const Query = @import("Query.zig");

const Emitter = @This();

w: *Writer,
options: FormatOptions,
version: Document.Version,
selection: ?*const Query.Result = null,
with_ancestors: bool = false,

pub const Error = Writer.Error || error{UnrepresentableValue};

pub fn emit(doc: *const Document, w: *Writer, options: FormatOptions) Error!void {
    switch (doc.version) {
        .v1 => if (hasNonFinite(doc.nodes.items)) return error.UnrepresentableValue,
        .v2 => {},
    }
    var e: Emitter = .{ .w = w, .options = options, .version = doc.version };
    switch (options.mode) {
        .preserve => {
            try e.documentLeadingTrivia(doc.comments.leading);
            try e.preserveNodes(doc.nodes.items, 0);
            try e.lineTrivia(doc.comments.trailing, 0, .at_eof);
        },
        .canonical => {
            // Empty Document: the kdl-org suite expects exactly one newline.
            if (doc.nodes.items.len == 0) return w.writeByte('\n');
            try e.canonicalNodes(doc.nodes.items, 0);
        },
    }
}

/// Emit only selected nodes. A direct match keeps its complete subtree;
/// `with_ancestors` additionally emits pruned paths from document roots.
pub fn emitSelection(doc: *const Document, w: *Writer, options: FormatOptions, result: *const Query.Result, with_ancestors: bool) Error!void {
    if (doc.version == .v1 and hasNonFiniteSelection(doc.nodes.items, result, with_ancestors))
        return error.UnrepresentableValue;
    var e: Emitter = .{
        .w = w,
        .options = options,
        .version = doc.version,
        .selection = result,
        .with_ancestors = with_ancestors,
    };
    if (!with_ancestors) {
        for (result.matches) |node| switch (options.mode) {
            .preserve => {
                try e.lineTrivia(node.comments.leading, 0, .between);
                try e.preserveNodeMode(node, 0, true);
            },
            .canonical => {
                try e.canonicalNodeMode(node, 0, true);
                try w.writeByte('\n');
            },
        };
        return;
    }
    switch (options.mode) {
        .preserve => try e.preserveNodesMode(doc.nodes.items, 0, false),
        .canonical => try e.canonicalNodesMode(doc.nodes.items, 0, false),
    }
}

fn selectedSubtree(e: *const Emitter, node: *const Node) bool {
    const selection = e.selection orelse return true;
    return selection.includes(node);
}

fn hasNonFiniteNode(node: *const Node) bool {
    for (node.entries.items) |entry| switch (entry.value) {
        .float => |f| if (!std.math.isFinite(f.value)) return true,
        else => {},
    };
    if (node.children) |children|
        for (children.nodes.items) |*child| if (hasNonFiniteNode(child)) return true;
    return false;
}

fn hasNonFiniteSelection(nodes: []const Node, result: *const Query.Result, with_ancestors: bool) bool {
    if (!with_ancestors) {
        for (result.matches) |node| if (hasNonFiniteNode(node)) return true;
        return false;
    }
    for (nodes) |*node| {
        if (!result.includes(node)) continue;
        if (result.contains(node)) {
            if (hasNonFiniteNode(node)) return true;
        } else {
            for (node.entries.items) |entry| switch (entry.value) {
                .float => |f| if (!std.math.isFinite(f.value)) return true,
                else => {},
            };
            if (node.children) |children|
                if (hasNonFiniteSelection(children.nodes.items, result, true)) return true;
        }
    }
    return false;
}

fn documentLeadingTrivia(e: *Emitter, text: []const u8) Writer.Error!void {
    const version_marker = marker.probe(text) orelse return e.lineTrivia(text, 0, .between);
    if (version_marker.version == e.version) return e.lineTrivia(text, 0, .between);
    try e.w.writeAll(switch (e.version) {
        .v1 => "/- kdl-version 1\n",
        .v2 => "/- kdl-version 2\n",
    });
    try e.lineTrivia(text[version_marker.end..], 0, .between);
}

fn hasNonFinite(nodes: []const Node) bool {
    for (nodes) |*node| {
        for (node.entries.items) |entry| switch (entry.value) {
            .float => |f| if (!std.math.isFinite(f.value)) return true,
            else => {},
        };
        if (node.children) |*children| if (hasNonFinite(children.nodes.items)) return true;
    }
    return false;
}

fn writeIndent(e: *Emitter, depth: usize) Writer.Error!void {
    switch (e.options.indent) {
        .spaces => |n| try e.w.splatByteAll(' ', @as(usize, n) * depth),
        .tab => try e.w.splatByteAll('\t', depth),
    }
}

// ─────────────────────────── Trivia (preserve) ───────────────────────────

/// Split lines on `\n` / `\r\n` / `\r` (other Unicode newlines remain in the
/// line, they are valid only inside comments or at line-space positions, where
/// re-emitting them verbatim is grammatically correct).
const LineIterator = struct {
    text: []const u8,
    i: usize = 0,
    done: bool = false,

    fn next(it: *LineIterator) ?[]const u8 {
        if (it.done) return null;
        const start = it.i;
        while (it.i < it.text.len) : (it.i += 1) {
            const b = it.text[it.i];
            if (b == '\n' or b == '\r') {
                const line = it.text[start..it.i];
                const crlf = b == '\r' and it.i + 1 < it.text.len and it.text[it.i + 1] == '\n';
                it.i += if (crlf) @as(usize, 2) else 1;
                return line;
            }
        }
        it.done = true;
        return it.text[start..];
    }
};

const LineCtx = enum { between, at_eof };

/// Trivia at a line-space position (before a node, before `}`, or at EOF): trim
/// and re-indent each line to the current depth, limiting consecutive blank lines
/// to one. Keep the final blank line only when content follows (`.between`); drop it at EOF.
fn lineTrivia(e: *Emitter, text: []const u8, depth: usize, ctx: LineCtx) Writer.Error!void {
    var it: LineIterator = .{ .text = text };
    var blank_pending = false;
    while (it.next()) |line| {
        const final = it.done; // text after the final newline, not a blank line
        const t = std.mem.trim(u8, line, " \t");
        if (t.len == 0) {
            if (!final) blank_pending = true;
        } else {
            if (blank_pending) {
                try e.w.writeByte('\n');
                blank_pending = false;
            }
            try e.writeIndent(depth);
            try e.w.writeAll(t);
            try e.w.writeByte('\n');
        }
    }
    if (ctx == .between and blank_pending) try e.w.writeByte('\n');
}

/// Trivia at a node-space position (before an entry/`{`, or trailing a node):
/// continue the first line after one space; indent continuation lines (after an
/// escline/inside a multiline block comment or slashdash) at depth+1. Return
/// true when ending mid-line (the caller needs a separator before the next element).
fn nodeSpaceTrivia(e: *Emitter, text: []const u8, depth: usize) Writer.Error!bool {
    var it: LineIterator = .{ .text = text };
    var first = true;
    var ends_inline = false;
    while (it.next()) |line| {
        const t = std.mem.trim(u8, line, " \t");
        if (!first) {
            try e.w.writeByte('\n');
            try e.writeIndent(depth + 1);
            ends_inline = false;
        }
        if (t.len > 0) {
            if (first) try e.w.writeByte(' ');
            try e.w.writeAll(t);
            ends_inline = true;
        }
        first = false;
    }
    return ends_inline;
}

/// Node-space separator before an element: " " when there is no trivia,
/// otherwise trivia + " " when it ends mid-line.
fn nodeSpace(e: *Emitter, text: []const u8, depth: usize) Writer.Error!void {
    if (text.len == 0) return e.w.writeByte(' ');
    const ends_inline = try e.nodeSpaceTrivia(text, depth);
    if (ends_inline or std.mem.indexOfAny(u8, text, "\r\n") == null)
        try e.w.writeByte(' ');
}

fn optionalNodeSpace(e: *Emitter, text: []const u8, depth: usize) Writer.Error!void {
    if (text.len > 0) _ = try e.nodeSpaceTrivia(text, depth);
}

fn isBlankTrivia(text: []const u8) bool {
    return std.mem.trim(u8, text, " \t\r\n").len == 0;
}

// ─────────────────────────────── Preserve ───────────────────────────────

fn preserveNodes(e: *Emitter, nodes: []const Node, depth: usize) Writer.Error!void {
    return e.preserveNodesMode(nodes, depth, true);
}

fn preserveNodesMode(e: *Emitter, nodes: []const Node, depth: usize, full: bool) Writer.Error!void {
    for (nodes) |*n| {
        const directly_selected = if (e.selection) |selection| selection.contains(n) else true;
        if (!full and !directly_selected and (!e.with_ancestors or !e.selectedSubtree(n))) continue;
        try e.lineTrivia(n.comments.leading, depth, .between);
        try e.writeIndent(depth);
        try e.preserveNodeMode(n, depth, full or directly_selected);
    }
}

fn preserveNode(e: *Emitter, n: *const Node, depth: usize) Writer.Error!void {
    return e.preserveNodeMode(n, depth, true);
}

fn preserveNodeMode(e: *Emitter, n: *const Node, depth: usize, full: bool) Writer.Error!void {
    const comments = &n.comments;
    const extra = n.extras();
    if (extra.type_annotation) |t| {
        try e.w.writeByte('(');
        switch (e.version) {
            .v1 => {},
            .v2 => try e.optionalNodeSpace(extra.before_ty_name, depth),
        }
        try e.styledString(t, depth, .identifier);
        switch (e.version) {
            .v1 => {},
            .v2 => try e.optionalNodeSpace(extra.after_ty_name, depth),
        }
        try e.w.writeByte(')');
        switch (e.version) {
            .v1 => {},
            .v2 => try e.optionalNodeSpace(extra.after_ty, depth),
        }
    }
    try e.styledString(n.name, depth, .identifier);
    for (n.entries.items) |*en| {
        try e.nodeSpace(en.comments.leading, depth);
        try e.preserveEntry(en, depth);
    }
    if (n.children) |*blk| {
        try e.nodeSpace(comments.before_children, depth);
        if (blk.nodes.items.len == 0 and
            isBlankTrivia(blk.comments.leading) and
            isBlankTrivia(blk.comments.trailing))
        {
            try e.w.writeAll("{}");
        } else {
            try e.w.writeByte('{');
            if (std.mem.indexOfAny(u8, blk.comments.leading, "\r\n") != null) {
                try e.lineTrivia(blk.comments.leading, depth + 1, .between);
            } else {
                try e.w.writeByte('\n');
                try e.lineTrivia(blk.comments.leading, depth + 1, .between);
            }
            try e.preserveNodesMode(blk.nodes.items, depth + 1, full);
            try e.lineTrivia(blk.comments.trailing, depth + 1, .between);
            try e.writeIndent(depth);
            try e.w.writeByte('}');
        }
    }
    const before_terminator = if (comments.terminator.len == 0)
        std.mem.trimEnd(u8, extra.before_terminator, "\r\n")
    else
        extra.before_terminator;
    try e.optionalNodeSpace(before_terminator, depth);
    if (std.mem.startsWith(u8, comments.terminator, "//")) {
        _ = try e.nodeSpaceTrivia(std.mem.trimEnd(u8, comments.terminator, "\r\n"), depth);
    }
    if (comments.trailing.len > 0) {
        _ = try e.nodeSpaceTrivia(std.mem.trimEnd(u8, comments.trailing, "\r\n"), depth);
    }
    try e.w.writeByte('\n');
}

fn preserveEntry(e: *Emitter, en: *const Entry, depth: usize) Writer.Error!void {
    const extra = en.extras();
    if (en.key) |k| {
        try e.styledString(k, depth, .identifier);
        switch (e.version) {
            .v1 => {},
            .v2 => try e.optionalNodeSpace(extra.after_key, depth),
        }
        try e.w.writeByte('=');
        switch (e.version) {
            .v1 => {},
            .v2 => try e.optionalNodeSpace(extra.after_eq, depth),
        }
    }
    if (extra.type_annotation) |t| {
        try e.w.writeByte('(');
        switch (e.version) {
            .v1 => {},
            .v2 => try e.optionalNodeSpace(extra.before_ty_name, depth),
        }
        try e.styledString(t, depth, .identifier);
        switch (e.version) {
            .v1 => {},
            .v2 => try e.optionalNodeSpace(extra.after_ty_name, depth),
        }
        try e.w.writeByte(')');
        switch (e.version) {
            .v1 => {},
            .v2 => try e.optionalNodeSpace(extra.after_ty, depth),
        }
    }
    try e.preserveValue(en.value, depth);
    try e.optionalNodeSpace(extra.trailing, depth);
}

fn preserveValue(e: *Emitter, v: Value, depth: usize) Writer.Error!void {
    switch (v) {
        .string => |s| try e.styledString(s, depth, .value),
        .integer => |i| try e.integer(i),
        .float => |f| try renderFloat(e.w, f.value),
        .big => |b| try e.w.writeAll(b.text),
        .boolean => |b| try e.w.writeAll(switch (e.version) {
            .v1 => if (b) "true" else "false",
            .v2 => if (b) "#true" else "#false",
        }),
        .null => try e.w.writeAll(switch (e.version) {
            .v1 => "null",
            .v2 => "#null",
        }),
    }
}

/// Render a string according to its style hint; when invalid for the content,
/// fall back to the nearest valid style (Identifier String→quoted,
/// raw→raw multi-line→quoted, raw multi-line→multi-line). Multi-line is usually
/// always valid because of escaping.
const StringContext = enum { identifier, value };

fn styledString(e: *Emitter, s: String, depth: usize, context: StringContext) Writer.Error!void {
    switch (e.version) {
        .v1 => try e.styledStringV1(s, context),
        .v2 => {
            switch (s.style) {
                .auto, .identifier => if (string.isIdentifierString(s.value))
                    try e.w.writeAll(s.value)
                else
                    try string.encodeQuoted(e.w, s.value),
                .quoted => try string.encodeQuoted(e.w, s.value),
                .raw => |hint| if (string.rawHashCount(s.value)) |need|
                    try e.rawString(s.value, @max(need, hint))
                else if (string.rawMultilineHashCount(s.value)) |need|
                    try e.rawMultilineString(s.value, @max(need, hint), depth)
                else
                    try string.encodeQuoted(e.w, s.value),
                .multiline => try e.multilineString(s.value, depth),
                .multiline_raw => |hint| if (string.rawMultilineHashCount(s.value)) |need|
                    try e.rawMultilineString(s.value, @max(need, hint), depth)
                else
                    try e.multilineString(s.value, depth),
            }
        },
    }
}

fn styledStringV1(e: *Emitter, s: String, context: StringContext) Writer.Error!void {
    switch (s.style) {
        .auto, .identifier => if (context == .identifier and string.isBareIdentifierV1(s.value))
            try e.w.writeAll(s.value)
        else
            try string.encodeQuotedV1(e.w, s.value),
        .raw => |hint| if (string.rawHashCountV1(s.value)) |need|
            try e.rawString(s.value, @max(need, hint))
        else
            try string.encodeQuotedV1(e.w, s.value),
        .quoted, .multiline, .multiline_raw => try string.encodeQuotedV1(e.w, s.value),
    }
}

fn rawString(e: *Emitter, value: []const u8, hashes: usize) Writer.Error!void {
    switch (e.version) {
        .v1 => try e.w.writeByte('r'),
        .v2 => {},
    }
    try e.w.splatByteAll('#', hashes);
    try e.w.writeByte('"');
    try e.w.writeAll(value);
    try e.w.writeByte('"');
    try e.w.splatByteAll('#', hashes);
}

fn multilineString(e: *Emitter, value: []const u8, depth: usize) Writer.Error!void {
    try e.w.writeAll("\"\"\"\n");
    var it = std.mem.splitScalar(u8, value, '\n');
    while (it.next()) |line| {
        if (line.len > 0) {
            try e.writeIndent(depth + 1);
            try string.encodeMultilineLine(e.w, line);
        }
        try e.w.writeByte('\n');
    }
    try e.writeIndent(depth + 1);
    try e.w.writeAll("\"\"\"");
}

fn rawMultilineString(e: *Emitter, value: []const u8, hashes: usize, depth: usize) Writer.Error!void {
    try e.w.splatByteAll('#', hashes);
    try e.w.writeAll("\"\"\"\n");
    var it = std.mem.splitScalar(u8, value, '\n');
    while (it.next()) |line| {
        if (line.len > 0) {
            try e.writeIndent(depth + 1);
            try e.w.writeAll(line);
        }
        try e.w.writeByte('\n');
    }
    try e.writeIndent(depth + 1);
    try e.w.writeAll("\"\"\"");
    try e.w.splatByteAll('#', hashes);
}

// ─────────────────────────────── Canonical ───────────────────────────────

fn canonicalNodes(e: *Emitter, nodes: []const Node, depth: usize) Writer.Error!void {
    return e.canonicalNodesMode(nodes, depth, true);
}

fn canonicalNodesMode(e: *Emitter, nodes: []const Node, depth: usize, full: bool) Writer.Error!void {
    for (nodes) |*n| {
        const directly_selected = if (e.selection) |selection| selection.contains(n) else true;
        if (!full and !directly_selected and (!e.with_ancestors or !e.selectedSubtree(n))) continue;
        try e.writeIndent(depth);
        try e.canonicalNodeMode(n, depth, full or directly_selected);
        try e.w.writeByte('\n');
    }
}

fn canonicalNode(e: *Emitter, n: *const Node, depth: usize) Writer.Error!void {
    return e.canonicalNodeMode(n, depth, true);
}

fn canonicalNodeMode(e: *Emitter, n: *const Node, depth: usize, full: bool) Writer.Error!void {
    if (n.extras().type_annotation) |t| {
        try e.w.writeByte('(');
        try e.identifierOrQuoted(t.value);
        try e.w.writeByte(')');
    }
    try e.identifierOrQuoted(n.name.value);

    // Arguments retain their definition order.
    for (n.entries.items) |*en| {
        if (en.key != null) continue;
        try e.w.writeByte(' ');
        try e.canonicalEntry(en);
    }

    // Properties are alphabetically ordered; the LAST duplicate key wins:
    // selection-scan in ascending key order, taking the last occurrence of each key.
    var last: ?[]const u8 = null;
    while (true) {
        var best: ?*const Entry = null;
        for (n.entries.items) |*en| {
            const k = (en.key orelse continue).value;
            if (last) |l| if (!std.mem.lessThan(u8, l, k)) continue;
            if (best) |b| {
                const bk = b.key.?.value;
                if (std.mem.lessThan(u8, k, bk) or std.mem.eql(u8, k, bk)) best = en;
            } else {
                best = en;
            }
        }
        const b = best orelse break;
        try e.w.writeByte(' ');
        try e.canonicalEntry(b);
        last = b.key.?.value;
    }

    if (n.children) |*blk| {
        switch (e.version) {
            .v1 => {
                try e.w.writeAll(" {\n");
                try e.canonicalNodesMode(blk.nodes.items, depth + 1, full);
                try e.writeIndent(depth);
                try e.w.writeByte('}');
            },
            .v2 => if (blk.nodes.items.len > 0) {
                try e.w.writeAll(" {\n");
                try e.canonicalNodesMode(blk.nodes.items, depth + 1, full);
                try e.writeIndent(depth);
                try e.w.writeByte('}');
            },
        }
    }
}

fn canonicalEntry(e: *Emitter, en: *const Entry) Writer.Error!void {
    if (en.key) |k| {
        try e.identifierOrQuoted(k.value);
        try e.w.writeByte('=');
    }
    if (en.extras().type_annotation) |t| {
        try e.w.writeByte('(');
        try e.identifierOrQuoted(t.value);
        try e.w.writeByte(')');
    }
    switch (e.version) {
        .v1 => switch (en.value) {
            .string => |s| try string.encodeQuotedCanonicalV1(e.w, s.value),
            .integer => |i| try e.integer(i),
            .float => |f| try renderFloatV1Canonical(e.w, f),
            .big => |b| try e.w.writeAll(b.text),
            .boolean => |b| try e.w.writeAll(if (b) "true" else "false"),
            .null => try e.w.writeAll("null"),
        },
        .v2 => switch (en.value) {
            .string => |s| try e.identifierOrQuoted(s.value),
            .integer => |i| try e.w.print("{d}", .{i.value}),
            .float => |f| try renderFloat(e.w, f.value),
            .big => |b| try e.w.writeAll(b.text),
            .boolean => |b| try e.w.writeAll(if (b) "#true" else "#false"),
            .null => try e.w.writeAll("#null"),
        },
    }
}

fn identifierOrQuoted(e: *Emitter, text: []const u8) Writer.Error!void {
    switch (e.version) {
        .v1 => {
            if (string.isBareIdentifierV1(text))
                return e.w.writeAll(text);
            return string.encodeQuotedV1(e.w, text);
        },
        .v2 => {
            if (string.isIdentifierString(text))
                return e.w.writeAll(text);
            return string.encodeQuoted(e.w, text);
        },
    }
}

// ─────────────────────────────── Numbers ───────────────────────────────

fn integer(e: *Emitter, i: Document.Integer) Writer.Error!void {
    if (i.radix == .decimal) return e.w.print("{d}", .{i.value});
    const mag: u128 = @abs(i.value);
    if (i.value < 0) try e.w.writeByte('-');
    switch (i.radix) {
        .hex => try e.w.print("0x{x}", .{mag}),
        .octal => try e.w.print("0o{o}", .{mag}),
        .binary => try e.w.print("0b{b}", .{mag}),
        .decimal => unreachable,
    }
}

/// f64 → text: decimal form for small exponents (always including ".0" for
/// integers), kdl-org-style E-notation (`1.0E+10`) for large |exponents|.
fn renderFloat(w: *Writer, f: f64) Writer.Error!void {
    if (std.math.isNan(f)) return w.writeAll("#nan");
    if (std.math.isPositiveInf(f)) return w.writeAll("#inf");
    if (std.math.isNegativeInf(f)) return w.writeAll("#-inf");

    var buf: [64]u8 = undefined;
    const sci = std.fmt.bufPrint(&buf, "{e}", .{f}) catch unreachable;
    const e_at = std.mem.indexOfScalar(u8, sci, 'e').?;
    const exp = std.fmt.parseInt(i32, sci[e_at + 1 ..], 10) catch unreachable;

    if (exp >= -4 and exp <= 9) {
        var dec_buf: [64]u8 = undefined;
        const dec = std.fmt.bufPrint(&dec_buf, "{d}", .{f}) catch unreachable;
        try w.writeAll(dec);
        if (std.mem.indexOfScalar(u8, dec, '.') == null) try w.writeAll(".0");
    } else {
        const mant = sci[0..e_at];
        try w.writeAll(mant);
        if (std.mem.indexOfScalar(u8, mant, '.') == null) try w.writeAll(".0");
        try w.print("E{c}{d}", .{ @as(u8, if (exp < 0) '-' else '+'), @abs(exp) });
    }
}

fn renderFloatV1Canonical(w: *Writer, f: Document.Float) Writer.Error!void {
    if (f.style == .exponent_without_decimal) {
        var buf: [64]u8 = undefined;
        const sci = std.fmt.bufPrint(&buf, "{e}", .{f.value}) catch unreachable;
        const sci_e = std.mem.indexOfScalar(u8, sci, 'e').?;
        const exp = std.fmt.parseInt(i32, sci[sci_e + 1 ..], 10) catch unreachable;
        try w.writeAll(sci[0..sci_e]);
        return w.print("E{c}{d}", .{ @as(u8, if (exp < 0) '-' else '+'), @abs(exp) });
    }
    return renderFloat(w, f.value);
}

// ─────────────────────────────── Tests ───────────────────────────────

const testing = std.testing;
const Parser = @import("Parser.zig");

fn expectFormat(expected: []const u8, source: []const u8, options: FormatOptions) !void {
    var doc = try Parser.parseFromSlice(testing.allocator, source, .{});
    defer doc.deinit();
    const out = try doc.formatAlloc(testing.allocator, options);
    defer testing.allocator.free(out);
    try testing.expectEqualStrings(expected, out);
}

fn expectPreserve(expected: []const u8, source: []const u8) !void {
    try expectFormat(expected, source, .{});
}

fn expectCanonical(expected: []const u8, source: []const u8) !void {
    try expectFormat(expected, source, .{ .mode = .canonical });
}

test "preserve: basic structure, indentation, and normalized node terminators" {
    try expectPreserve("node\n", "node");
    try expectPreserve("a\nb\n", "a; b;");
    try expectPreserve(
        "parent {\n    child 1\n    child 2\n}\n",
        "parent {\n child 1\n\tchild 2\n  }",
    );
    try expectPreserve("", "");
}

test "preserve: retains comments and blank lines with at most one blank line" {
    try expectPreserve(
        "first\n\n// chú thích\nsecond // cùng dòng\n",
        "first\n\n\n\n// chú thích\nsecond // cùng dòng\n",
    );
    try expectPreserve(
        "node {\n    // trong block\n    child\n}\n// cuối file\n",
        "node {\n    // trong block\n    child\n}\n// cuối file",
    );
    try expectPreserve("node {\n    a\n\n    b\n}\n", "node {\n    a\n\n    b\n}");
}

test "preserve: slashdash is stored in trivia" {
    try expectPreserve(
        "/- skipped 1 { x }\nkept\n",
        "/- skipped 1 { x }\nkept",
    );
    try expectPreserve("node 1 /- 2 3\n", "node 1 /- 2 3");
}

test "preserve: retains escline and reindents continuation lines" {
    try expectPreserve(
        "my-node 1 2 \\ // comment\n    3 4\n",
        "my-node 1 2 \\ // comment\n        3 4\n",
    );
}

test "preserve: retains string style and radix" {
    try expectPreserve(
        "node \"quoted\" ident #\"raw\"# 0xff 0o77 0b101 10\n",
        "node \"quoted\" ident #\"raw\"# 0xFF 0o77 0b101 1_0",
    );
    try expectPreserve(
        "node \"\"\"\n    foo\n    bar\n    \"\"\"\n",
        "node \"\"\"\n  foo\n  bar\n  \"\"\"",
    );
}

test "preserve: type annotations and properties" {
    try expectPreserve(
        "(published)date \"1970-01-01\"\nnode (u8)123 key=(regex)\".*\"\n",
        "(published)date \"1970-01-01\"\nnode ( u8 ) 123 key = (regex)\".*\"",
    );
}

test "preserve: empty and comment-only blocks" {
    try expectPreserve("node {}\n", "node { }");
    try expectPreserve("node {\n    // rỗng\n}\n", "node {\n// rỗng\n}");
    try expectPreserve("node {\n    /* giữ */\n    child\n}\n", "node { /* giữ */ child }");
}

test "preserve: custom indentation" {
    try expectFormat("a {\n\tb\n}\n", "a { b; }", .{ .indent = .tab });
    try expectFormat("a {\n  b\n}\n", "a { b; }", .{ .indent = .{ .spaces = 2 } });
}

test "preserve: raw string retains more than 7 hashes" {
    try expectPreserve("node #########\"x\"#########\n", "node #########\"x\"#########");
}

test "query selection: forest and pruned ancestors" {
    const source =
        \\dependencies kind="runtime" {
        \\    zig "0.15"
        \\    group note="keep" {
        \\        sqlite version="3"
        \\        ignored
        \\    }
        \\}
        \\other
    ;
    var doc = try Parser.parseFromSlice(testing.allocator, source, .{});
    defer doc.deinit();
    var query = try Query.compile(testing.allocator, "dependencies sqlite");
    defer query.deinit();
    var result = try query.execute(testing.allocator, &doc);
    defer result.deinit();

    var forest: std.Io.Writer.Allocating = .init(testing.allocator);
    defer forest.deinit();
    try emitSelection(&doc, &forest.writer, .{ .mode = .canonical }, &result, false);
    try testing.expectEqualStrings("sqlite version=\"3\"\n", forest.written());

    var ancestors: std.Io.Writer.Allocating = .init(testing.allocator);
    defer ancestors.deinit();
    try emitSelection(&doc, &ancestors.writer, .{ .mode = .canonical }, &result, true);
    try testing.expectEqualStrings(
        "dependencies kind=runtime {\n    group note=keep {\n        sqlite version=\"3\"\n    }\n}\n",
        ancestors.written(),
    );

    var preserved: std.Io.Writer.Allocating = .init(testing.allocator);
    defer preserved.deinit();
    try emitSelection(&doc, &preserved.writer, .{}, &result, true);
    try testing.expectEqualStrings(
        "dependencies kind=\"runtime\" {\n    group note=\"keep\" {\n        sqlite version=\"3\"\n    }\n}\n",
        preserved.written(),
    );
}

test "query selection: KDL v1 rejects selected non-finite values" {
    var doc: Document = .init(testing.allocator);
    defer doc.deinit();
    doc.version = .v1;
    const node = try doc.appendNode(null, "node");
    try doc.appendArg(node, .fromFloat(std.math.inf(f64)));
    var query = try Query.compile(testing.allocator, "node");
    defer query.deinit();
    var result = try query.execute(testing.allocator, &doc);
    defer result.deinit();
    var buffer: [1]u8 = undefined;
    var output: std.Io.Writer.Discarding = .init(&buffer);
    try testing.expectError(error.UnrepresentableValue, emitSelection(&doc, &output.writer, .{}, &result, false));
}

test "preserve: invalidated style hint falls back to the closest style" {
    var doc: Document = .init(testing.allocator);
    defer doc.deinit();
    const n = try doc.appendNode(null, "n");
    // identifier contains a space → quoted
    try doc.appendArg(n, .{ .string = .{ .value = "a b", .style = .identifier } });
    // raw contains a newline → raw multiline
    try doc.appendArg(n, .{ .string = .{ .value = "x\ny", .style = .{ .raw = 1 } } });
    // raw contains a control character → quoted
    try doc.appendArg(n, .{ .string = .{ .value = "x\x01y", .style = .{ .raw = 1 } } });
    // raw multiline contains \r → multiline escape
    try doc.appendArg(n, .{ .string = .{ .value = "x\ry", .style = .{ .multiline_raw = 1 } } });
    // raw contains `"#` → increase the hash count
    try doc.appendArg(n, .{ .string = .{ .value = "a\"#b", .style = .{ .raw = 1 } } });

    const out = try doc.formatAlloc(testing.allocator, .{});
    defer testing.allocator.free(out);
    try testing.expectEqualStrings(
        "n \"a b\" #\"\"\"\n    x\n    y\n    \"\"\"# \"x\\u{1}y\" \"\"\"\n    x\\ry\n    \"\"\" ##\"a\"#b\"##\n",
        out,
    );
}

test "preserve: editing a property retains comments" {
    const source =
        \\// cấu hình
        \\server "web-01" {
        \\    port 8080 // TODO đổi
        \\}
        \\
    ;
    var doc = try Parser.parseFromSlice(testing.allocator, source, .{});
    defer doc.deinit();
    const server = doc.node("server").?;
    const port = server.child("port").?;
    port.entries.items[0].value = .fromInt(9090);
    const out = try doc.formatAlloc(testing.allocator, .{});
    defer testing.allocator.free(out);
    try testing.expectEqualStrings(
        "// cấu hình\nserver \"web-01\" {\n    port 9090 // TODO đổi\n}\n",
        out,
    );
}

test "canonical: drops trivia, sorts and deduplicates properties, and omits empty children" {
    try expectCanonical("node\n", "/* c */ node // x\n/- gone");
    try expectCanonical("node arg a=2 z=1\n", "node z=1 arg a=2");
    try expectCanonical("node prop=11\n", "node prop=10 prop=11");
    try expectCanonical("node\n", "node { }");
    try expectCanonical("node {\n    a\n}\n", "node{a}");
}

test "canonical: renders strings as identifiers or quoted strings and numbers as decimal" {
    try expectCanonical("node arg arg \"arg\\\\\"\n", "node arg \"arg\" #\"arg\\\"#");
    try expectCanonical("node \"10.0\" \"true\"\n", "node \"10.0\" \"true\"");
    try expectCanonical("node 1 7 2 255\n", "node 0x01 0o07 0b10 0xff");
    try expectCanonical("node 10 \"0prop\"=val\n", "node +10 \"0prop\"=val");
}

test "canonical: floats follow suite rules" {
    try expectCanonical("node 1.0 11.0 15.7 -1.0 0.0\n", "node 1.0 1_1.0 15.7 -1.0 0.0");
    try expectCanonical("node 1.0E+10 1.0E-10 2.5E+10 1.0E-100\n", "node 1.0e10 1.0e-10 2.5E10 1.0E-100");
    try expectCanonical("node 1.23E+1000 #inf #-inf #nan\n", "node 1.23E+1000 #inf #-inf #nan");
}

test "v1 emitter renders legacy scalars, raw delimiters, and quoted string values" {
    var doc = try Parser.parseFromSlice(
        testing.allocator,
        "node true false null r#\"raw\"# \"bare-looking\"",
        .{ .version = .v1 },
    );
    defer doc.deinit();
    const preserved = try doc.formatAlloc(testing.allocator, .{});
    defer testing.allocator.free(preserved);
    try testing.expectEqualStrings(
        "node true false null r#\"raw\"# \"bare-looking\"\n",
        preserved,
    );
    const canonical = try doc.formatAlloc(testing.allocator, .{ .mode = .canonical });
    defer testing.allocator.free(canonical);
    try testing.expectEqualStrings(
        "node true false null \"raw\" \"bare-looking\"\n",
        canonical,
    );
}

test "changing Document.version migrates representable values" {
    var doc = try Parser.parseFromSlice(testing.allocator, "node #true bare", .{ .version = .v2 });
    defer doc.deinit();
    doc.version = .v1;
    const out = try doc.formatAlloc(testing.allocator, .{ .mode = .canonical });
    defer testing.allocator.free(out);
    try testing.expectEqualStrings("node true \"bare\"\n", out);
    var reparsed = try Parser.parseFromSlice(testing.allocator, out, .{ .version = .v1 });
    reparsed.deinit();
}

test "changing Document.version migrates v1 to v2 and rewrites a stale marker" {
    var doc = try Parser.parseFromSlice(
        testing.allocator,
        "/- kdl-version 1\nnode true r\"raw\"",
        .{ .version = .v1 },
    );
    defer doc.deinit();
    doc.version = .v2;
    const out = try doc.formatAlloc(testing.allocator, .{});
    defer testing.allocator.free(out);
    try testing.expect(std.mem.startsWith(u8, out, "/- kdl-version 2\n"));
    var reparsed = try Parser.parseFromSlice(testing.allocator, out, .{ .version = .v2 });
    defer reparsed.deinit();
    try testing.expectEqualStrings("raw", reparsed.node("node").?.arg(1).?.string.value);
}

test "migration does not rewrite malformed marker lookalikes" {
    var doc = try Parser.parseFromSlice(
        testing.allocator,
        "/- not-kdl-version2\nnode #true",
        .{ .version = .v2 },
    );
    defer doc.deinit();
    doc.version = .v1;
    const out = try doc.formatAlloc(testing.allocator, .{});
    defer testing.allocator.free(out);
    try testing.expect(std.mem.startsWith(u8, out, "/- not-kdl-version2\n"));
    var reparsed = try Parser.parseFromSlice(testing.allocator, out, .{ .version = .v1 });
    reparsed.deinit();
}

test "v2-only trivia is dropped when preserving a migration to v1" {
    var doc = try Parser.parseFromSlice(
        testing.allocator,
        "( node-type ) root key /*a*/ = /*b*/ ( value-type ) /*c*/ \"value\"",
        .{ .version = .v2 },
    );
    defer doc.deinit();
    doc.version = .v1;
    const out = try doc.formatAlloc(testing.allocator, .{});
    defer testing.allocator.free(out);
    var reparsed = try Parser.parseFromSlice(testing.allocator, out, .{ .version = .v1 });
    defer reparsed.deinit();
    try testing.expectEqualStrings("node-type", reparsed.nodes.items[0].extras().type_annotation.?.value);
    try testing.expectEqualStrings("value", reparsed.nodes.items[0].prop("key").?.string.value);
}

test "v2 non-finite floats cannot be silently emitted as v1" {
    var doc = try Parser.parseFromSlice(testing.allocator, "node #inf #nan", .{ .version = .v2 });
    defer doc.deinit();
    doc.version = .v1;
    try testing.expectError(error.UnrepresentableValue, doc.formatAlloc(testing.allocator, .{}));
}

test "roundtrip: preserve is idempotent on a composite example" {
    const source =
        \\/- kdl-version 2
        \\// đầu file
        \\
        \\foo {
        \\    bar (u8)1 key="giá trị" /* giữa */ 2 {
        \\        baz #true #null 0x10
        \\    }
        \\
        \\    // cuối block
        \\}
        \\qux "một" raw=#"x"# ml="""
        \\    dòng 1
        \\    dòng 2
        \\    """
        \\// cuối file
        \\
    ;
    var doc = try Parser.parseFromSlice(testing.allocator, source, .{});
    defer doc.deinit();
    const out1 = try doc.formatAlloc(testing.allocator, .{});
    defer testing.allocator.free(out1);

    var doc2 = try Parser.parseFromSlice(testing.allocator, out1, .{});
    defer doc2.deinit();
    const out2 = try doc2.formatAlloc(testing.allocator, .{});
    defer testing.allocator.free(out2);
    try testing.expectEqualStrings(out1, out2);

    // Semantic invariance through preserve: the two documents have identical canonical output.
    const c1 = try doc.formatAlloc(testing.allocator, .{ .mode = .canonical });
    defer testing.allocator.free(c1);
    const c2 = try doc2.formatAlloc(testing.allocator, .{ .mode = .canonical });
    defer testing.allocator.free(c2);
    try testing.expectEqualStrings(c1, c2);
}
