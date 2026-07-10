//! Engine selector read-only để lọc cây node KDL.
const std = @import("std");
const Document = @import("Document.zig");
const string = @import("string.zig");
const Node = Document.Node;
const Value = Document.Value;

const Query = @This();
const Allocator = std.mem.Allocator;

gpa: Allocator,
selectors: []Selector,

pub const CompileError = error{InvalidQuery} || Allocator.Error;

pub const Result = struct {
    gpa: Allocator,
    matches: []*const Node,
    direct: std.AutoHashMap(*const Node, void),
    included: std.AutoHashMap(*const Node, void),

    pub fn deinit(result: *Result) void {
        result.gpa.free(result.matches);
        result.direct.deinit();
        result.included.deinit();
        result.* = undefined;
    }

    pub fn contains(result: Result, node: *const Node) bool {
        return result.direct.contains(node);
    }

    pub fn includes(result: Result, node: *const Node) bool {
        return result.included.contains(node);
    }
};

const Relation = enum { descendant, child };
const Name = union(enum) { root, any, exact: []const u8 };
const Filter = struct {
    key: []const u8,
    expected: ?Expected = null,
};
const Expected = union(enum) {
    string: []const u8,
    boolean: bool,
    null,
    integer: i128,
    float: f64,
};
const Step = struct {
    relation: Relation = .descendant,
    name: Name,
    filters: []Filter,
    has: ?[]Step = null,
};
const Selector = struct { steps: []Step };

pub fn compile(gpa: Allocator, source: []const u8) CompileError!Query {
    var parser: QueryParser = .{ .gpa = gpa, .source = source };
    return .{ .gpa = gpa, .selectors = try parser.parse() };
}

pub fn deinit(query: *Query) void {
    for (query.selectors) |selector| {
        for (selector.steps) |step| freeStep(query.gpa, step);
        query.gpa.free(selector.steps);
    }
    query.gpa.free(query.selectors);
    query.* = undefined;
}

fn freeStep(gpa: Allocator, step: Step) void {
    switch (step.name) {
        .exact => |name| gpa.free(name),
        else => {},
    }
    for (step.filters) |filter| freeFilter(gpa, filter);
    gpa.free(step.filters);
    if (step.has) |relative| {
        for (relative) |nested| freeStep(gpa, nested);
        gpa.free(relative);
    }
}

fn freeFilter(gpa: Allocator, filter: Filter) void {
    gpa.free(filter.key);
    if (filter.expected) |expected| switch (expected) {
        .string => |value| gpa.free(value),
        else => {},
    };
}

fn freeSelector(gpa: Allocator, selector: Selector) void {
    for (selector.steps) |step| freeStep(gpa, step);
    gpa.free(selector.steps);
}

pub fn execute(query: *const Query, gpa: Allocator, doc: *const Document) Allocator.Error!Result {
    var matches: std.ArrayList(*const Node) = .empty;
    errdefer matches.deinit(gpa);
    var direct: std.AutoHashMap(*const Node, void) = .init(gpa);
    errdefer direct.deinit();
    var included: std.AutoHashMap(*const Node, void) = .init(gpa);
    errdefer included.deinit();
    var path: std.ArrayList(*const Node) = .empty;
    defer path.deinit(gpa);
    try visit(query, gpa, doc.nodes.items, &path, &matches, &direct, &included);
    return .{
        .gpa = gpa,
        .matches = try matches.toOwnedSlice(gpa),
        .direct = direct,
        .included = included,
    };
}

fn visit(query: *const Query, gpa: Allocator, nodes: []const Node, path: *std.ArrayList(*const Node), matches: *std.ArrayList(*const Node), direct: *std.AutoHashMap(*const Node, void), included: *std.AutoHashMap(*const Node, void)) Allocator.Error!void {
    for (nodes) |*node| {
        try path.append(gpa, node);
        var matched = false;
        for (query.selectors) |selector| {
            if (matchesSelector(selector, path.items)) {
                matched = true;
                break;
            }
        }
        if (matched) {
            try matches.append(gpa, node);
            try direct.put(node, {});
            for (path.items) |ancestor| try included.put(ancestor, {});
        }
        if (node.children) |children| try visit(query, gpa, children.nodes.items, path, matches, direct, included);
        _ = path.pop();
    }
}

fn matchesSelector(selector: Selector, path: []const *const Node) bool {
    return matchesStep(selector.steps, selector.steps.len - 1, path, path.len - 1);
}

fn matchesStep(steps: []const Step, step_i: usize, path: []const *const Node, node_i: usize) bool {
    const step = steps[step_i];
    if (!matchesNode(step, path[node_i], node_i == 0)) return false;
    if (step_i == 0) return step.name != .root or node_i == 0;
    if (steps[step_i - 1].name == .root)
        return step.relation == .descendant or node_i == 0;
    return switch (step.relation) {
        .child => if (node_i == 0) false else matchesStep(steps, step_i - 1, path, node_i - 1),
        .descendant => blk: {
            var i = node_i;
            while (i > 0) {
                i -= 1;
                if (matchesStep(steps, step_i - 1, path, i)) break :blk true;
            }
            break :blk false;
        },
    };
}

fn matchesNode(step: Step, node: *const Node, is_root_node: bool) bool {
    switch (step.name) {
        .root => if (!is_root_node) return false,
        .any => {},
        .exact => |name| if (!std.mem.eql(u8, name, node.name.value)) return false,
    }
    for (step.filters) |filter| {
        const actual = node.prop(filter.key) orelse return false;
        if (filter.expected) |expected| if (!valueEquals(actual.*, expected)) return false;
    }
    if (step.has) |relative| if (!matchesRelative(node, relative, 0)) return false;
    return true;
}

fn matchesRelative(parent: *const Node, steps: []const Step, step_i: usize) bool {
    const children = if (parent.children) |children| children.nodes.items else return false;
    for (children) |*child| {
        if (matchesNode(steps[step_i], child, false) and
            (step_i + 1 == steps.len or matchesRelative(child, steps, step_i + 1))) return true;
        if (steps[step_i].relation == .descendant and matchesRelative(child, steps, step_i)) return true;
    }
    return false;
}

fn valueEquals(actual: Value, expected: Expected) bool {
    return switch (expected) {
        .string => |s| actual == .string and std.mem.eql(u8, actual.string.value, s),
        .boolean => |b| actual == .boolean and actual.boolean == b,
        .null => actual == .null,
        .integer => |i| actual == .integer and actual.integer.value == i,
        .float => |f| actual == .float and actual.float.value == f,
    };
}

const QueryParser = struct {
    gpa: Allocator,
    source: []const u8,
    i: usize = 0,

    fn parse(p: *QueryParser) CompileError![]Selector {
        var selectors: std.ArrayList(Selector) = .empty;
        errdefer {
            for (selectors.items) |selector| freeSelector(p.gpa, selector);
            selectors.deinit(p.gpa);
        }
        p.skipSpace();
        if (p.i == p.source.len) return error.InvalidQuery;
        while (true) {
            try selectors.ensureUnusedCapacity(p.gpa, 1);
            selectors.appendAssumeCapacity(.{ .steps = try p.parseSelector() });
            p.skipSpace();
            if (p.i == p.source.len) break;
            if (p.source[p.i] != ',') return error.InvalidQuery;
            p.i += 1;
            p.skipSpace();
            if (p.i == p.source.len) return error.InvalidQuery;
        }
        return selectors.toOwnedSlice(p.gpa);
    }

    fn parseSelector(p: *QueryParser) CompileError![]Step {
        var steps: std.ArrayList(Step) = .empty;
        errdefer {
            for (steps.items) |step| freeStep(p.gpa, step);
            steps.deinit(p.gpa);
        }
        try steps.ensureUnusedCapacity(p.gpa, 1);
        steps.appendAssumeCapacity(try p.parseStep(.descendant, true));
        while (true) {
            const before_space = p.i;
            p.skipSpace();
            if (p.i == p.source.len or p.source[p.i] == ',') break;
            const relation: Relation = if (p.source[p.i] == '>') blk: {
                p.i += 1;
                p.skipSpace();
                break :blk .child;
            } else if (p.i > before_space)
                .descendant
            else
                return error.InvalidQuery;
            try steps.ensureUnusedCapacity(p.gpa, 1);
            steps.appendAssumeCapacity(try p.parseStep(relation, true));
        }
        return steps.toOwnedSlice(p.gpa);
    }

    fn parseStep(p: *QueryParser, relation: Relation, allow_has: bool) CompileError!Step {
        const name: Name = if (p.take(":root"))
            .root
        else if (p.take("*"))
            .any
        else blk: {
            const start = p.i;
            while (p.i < p.source.len) : (p.i += 1) {
                const c = p.source[p.i];
                if (std.ascii.isWhitespace(c) or c == '>' or c == ',' or c == '[' or c == ')' or
                    std.mem.startsWith(u8, p.source[p.i..], ":has(")) break;
            }
            if (p.i == start) return error.InvalidQuery;
            break :blk .{ .exact = try p.gpa.dupe(u8, p.source[start..p.i]) };
        };
        errdefer if (name == .exact) p.gpa.free(name.exact);
        var filters: std.ArrayList(Filter) = .empty;
        errdefer {
            for (filters.items) |filter| freeFilter(p.gpa, filter);
            filters.deinit(p.gpa);
        }
        while (p.i < p.source.len and p.source[p.i] == '[') {
            try filters.ensureUnusedCapacity(p.gpa, 1);
            filters.appendAssumeCapacity(try p.parseFilter());
        }
        const owned_filters = try filters.toOwnedSlice(p.gpa);
        errdefer {
            for (owned_filters) |filter| freeFilter(p.gpa, filter);
            p.gpa.free(owned_filters);
        }
        const has = if (p.take(":has(")) blk: {
            if (!allow_has) return error.InvalidQuery;
            break :blk try p.parseRelativeSelector();
        } else null;
        return .{ .relation = relation, .name = name, .filters = owned_filters, .has = has };
    }

    fn parseRelativeSelector(p: *QueryParser) CompileError![]Step {
        var steps: std.ArrayList(Step) = .empty;
        errdefer {
            for (steps.items) |step| freeStep(p.gpa, step);
            steps.deinit(p.gpa);
        }
        p.skipSpace();
        var relation: Relation = .descendant;
        if (p.i < p.source.len and p.source[p.i] == '>') {
            relation = .child;
            p.i += 1;
            p.skipSpace();
        }
        if (p.i == p.source.len or p.source[p.i] == ')') return error.InvalidQuery;
        while (true) {
            try steps.ensureUnusedCapacity(p.gpa, 1);
            steps.appendAssumeCapacity(try p.parseStep(relation, false));
            const before_space = p.i;
            p.skipSpace();
            if (p.i == p.source.len or p.source[p.i] == ',') return error.InvalidQuery;
            if (p.source[p.i] == ')') {
                p.i += 1;
                break;
            }
            relation = if (p.source[p.i] == '>') blk: {
                p.i += 1;
                p.skipSpace();
                break :blk .child;
            } else if (p.i > before_space)
                .descendant
            else
                return error.InvalidQuery;
            if (p.i == p.source.len or p.source[p.i] == ')') return error.InvalidQuery;
        }
        return steps.toOwnedSlice(p.gpa);
    }

    fn parseFilter(p: *QueryParser) CompileError!Filter {
        p.i += 1;
        const key_start = p.i;
        while (p.i < p.source.len and p.source[p.i] != '=' and p.source[p.i] != ']') : (p.i += 1) {}
        const key_end = p.i;
        if (key_end == key_start or p.i == p.source.len) return error.InvalidQuery;
        const trimmed_key = std.mem.trim(u8, p.source[key_start..key_end], " \t");
        if (trimmed_key.len == 0) return error.InvalidQuery;
        const key = try p.gpa.dupe(u8, trimmed_key);
        errdefer p.gpa.free(key);
        if (p.source[p.i] == ']') {
            p.i += 1;
            return .{ .key = key };
        }
        p.i += 1;
        p.skipSpace();
        const expected = try p.parseExpected();
        errdefer if (expected == .string) p.gpa.free(expected.string);
        p.skipSpace();
        if (p.i == p.source.len or p.source[p.i] != ']') return error.InvalidQuery;
        p.i += 1;
        return .{ .key = key, .expected = expected };
    }

    fn parseExpected(p: *QueryParser) CompileError!Expected {
        if (p.i < p.source.len and p.source[p.i] == '"') {
            const start = p.i;
            p.i += 1;
            while (p.i < p.source.len and p.source[p.i] != '"') {
                if (p.source[p.i] == '\\') {
                    p.i += 1;
                    if (p.i == p.source.len) return error.InvalidQuery;
                }
                p.i += 1;
            }
            if (p.i == p.source.len) return error.InvalidQuery;
            p.i += 1;
            const decoded = string.decodeQuotedAlloc(p.gpa, p.source[start..p.i]) catch |err| switch (err) {
                error.InvalidLiteral => return error.InvalidQuery,
                error.OutOfMemory => return error.OutOfMemory,
            };
            return .{ .string = decoded };
        }
        const start = p.i;
        while (p.i < p.source.len and p.source[p.i] != ']' and !std.ascii.isWhitespace(p.source[p.i])) : (p.i += 1) {}
        const text = p.source[start..p.i];
        if (std.mem.eql(u8, text, "true") or std.mem.eql(u8, text, "#true")) return .{ .boolean = true };
        if (std.mem.eql(u8, text, "false") or std.mem.eql(u8, text, "#false")) return .{ .boolean = false };
        if (std.mem.eql(u8, text, "null") or std.mem.eql(u8, text, "#null")) return .null;
        if (std.fmt.parseInt(i128, text, 10)) |v| return .{ .integer = v } else |_| {}
        if (std.fmt.parseFloat(f64, text)) |v| return .{ .float = v } else |_| {}
        if (text.len == 0) return error.InvalidQuery;
        return .{ .string = try p.gpa.dupe(u8, text) };
    }

    fn skipSpace(p: *QueryParser) void {
        while (p.i < p.source.len and std.ascii.isWhitespace(p.source[p.i])) p.i += 1;
    }

    fn take(p: *QueryParser, text: []const u8) bool {
        if (!std.mem.startsWith(u8, p.source[p.i..], text)) return false;
        p.i += text.len;
        return true;
    }
};

const testing = std.testing;
const Parser = @import("Parser.zig");

fn expectNames(expected: []const []const u8, selector: []const u8, source: []const u8) !void {
    var doc = try Parser.parseFromSlice(testing.allocator, source, .{});
    defer doc.deinit();
    var query = try compile(testing.allocator, selector);
    defer query.deinit();
    var result = try query.execute(testing.allocator, &doc);
    defer result.deinit();
    try testing.expectEqual(expected.len, result.matches.len);
    for (expected, result.matches) |name, node| try testing.expectEqualStrings(name, node.name.value);
}

test "selector: tên, wildcard con trực tiếp, descendant và root" {
    const source = "dependencies { zig; group { sqlite; }; }; other";
    try expectNames(&.{"dependencies"}, "dependencies", source);
    try expectNames(&.{ "zig", "group" }, "dependencies > *", source);
    try expectNames(&.{ "zig", "group", "sqlite" }, "dependencies *", source);
    try expectNames(&.{ "dependencies", "other" }, ":root > *", source);
}

test "selector: filter property, union, thứ tự document và dedup" {
    const source = "server env=\"prod\" label=\"a\\nb\"; server env=\"dev\"; worker env=\"prod\"";
    try expectNames(&.{ "server", "worker" }, "server[env=\"prod\"], worker[env]", source);
    try expectNames(&.{"server"}, "server[label=\"a\\nb\"]", source);
    try expectNames(&.{"server"}, "server, server[env]", "server env=\"prod\"");
    try expectNames(&.{"http:server"}, "http:server", "http:server");
    try expectNames(&.{"http:server"}, "http:server:has(route)", "http:server { route; }");
}

test "selector: has với descendant và con trực tiếp" {
    const source =
        \\server { route method="GET"; group { route method="POST"; }; }
        \\server { group { route method="GET"; }; }
        \\server { worker; }
    ;
    try expectNames(&.{ "server", "server" }, "server:has(route)", source);
    try expectNames(&.{"server"}, "server:has(> route)", source);
    try expectNames(&.{"server"}, "server:has(route[method=POST])", source);
}

test "selector: has hỗ trợ chuỗi selector tương đối" {
    const source =
        \\server { group { route method="POST"; }; }
        \\server { group; route method="POST"; }
    ;
    try expectNames(&.{"server"}, "server:has(> group > route[method=POST])", source);
}

test "compile reject selector sai format" {
    for ([_][]const u8{ "", "server >", "server[", "server[env=", "server[a][b=", "server[ ]", "server[ =x]", "server:has()", "server:has(route", "server:has(route, worker)", "server:has(route:has(worker))" }) |source|
        try testing.expectError(error.InvalidQuery, compile(testing.allocator, source));
}

fn allocationFailureCompile(gpa: Allocator) !void {
    var query = try compile(gpa, "server[a][label=\"a\\nb\"]:has(> group > route[method=POST]) > child, worker[env]");
    query.deinit();
}

test "allocator fail vẫn cleanup query đã compile" {
    try testing.checkAllAllocationFailures(testing.allocator, allocationFailureCompile, .{});
}
