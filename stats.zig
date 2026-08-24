// Đếm số node/entry phải cấp phát Comment.Extra trên một file KDL thật,
// và với mỗi field trong Extra, đếm bao nhiêu lần field đó thực sự khác rỗng.
const std = @import("std");
const Document = @import("src/Document.zig");
const Parser = @import("src/Parser.zig");

const NodeExtra = Document.Node.Extra;
const EntryExtra = Document.Entry.Extra;

fn FieldCounts(comptime Extra: type) type {
    const fields = @typeInfo(Extra).@"struct".fields;
    return struct {
        counts: [fields.len]usize = @splat(0),

        fn accumulate(self: *@This(), extra: *const Extra) void {
            inline for (@typeInfo(Extra).@"struct".fields, 0..) |f, i| {
                const v = @field(extra, f.name);
                const set = switch (@typeInfo(@TypeOf(v))) {
                    .optional => v != null,
                    else => v.len != 0,
                };
                if (set) self.counts[i] += 1;
            }
        }

        fn print(self: *const @This(), out: anytype) !void {
            inline for (@typeInfo(Extra).@"struct".fields, 0..) |f, i| {
                try out.print("    {s}: {d}\n", .{ f.name, self.counts[i] });
            }
        }
    };
}

var node_total: usize = 0;
var node_extra: usize = 0;
var node_field_counts: FieldCounts(NodeExtra) = .{};
var entry_total: usize = 0;
var entry_extra: usize = 0;
var entry_field_counts: FieldCounts(EntryExtra) = .{};

fn walk(nodes: []const Document.Node) void {
    for (nodes) |*n| {
        node_total += 1;
        if (n.extra) |extra| {
            node_extra += 1;
            node_field_counts.accumulate(extra);
        }
        for (n.entries.items) |*e| {
            entry_total += 1;
            if (e.extra) |extra| {
                entry_extra += 1;
                entry_field_counts.accumulate(extra);
            }
        }
        if (n.children) |blk| walk(blk.nodes.items);
    }
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) return error.MissingArg;

    const source = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], gpa, .unlimited);
    defer gpa.free(source);
    var doc = try Parser.parseFromSlice(gpa, source, .{});
    defer doc.deinit();

    walk(doc.nodes.items);

    var buf: [4096]u8 = undefined;
    var w = std.Io.File.stdout().writer(init.io, &buf);
    const out = &w.interface;
    try out.print("nodes: {d}, extra allocated: {d}\n", .{ node_total, node_extra });
    try node_field_counts.print(out);
    try out.print("entries: {d}, extra allocated: {d}\n", .{ entry_total, entry_extra });
    try entry_field_counts.print(out);
    try out.flush();
}
