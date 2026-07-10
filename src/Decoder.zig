const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const Document = @import("Document.zig");
const Parser = @import("Parser.zig");

pub const node = struct {
    const Shape = union(enum) {
        argument: usize,
        property: ?[]const u8,
        child: ?[]const u8,
        children: void,
        name: []const u8,
    };

    pub fn arg(index: usize) Shape {
        return .{ .argument = index };
    }
    pub fn prop() Shape {
        return .{ .property = null };
    }
    pub fn propNamed(name: []const u8) Shape {
        return .{ .property = name };
    }

    pub fn child() Shape {
        return .{ .child = null };
    }

    pub fn childNamed(name: []const u8) Shape {
        return .{ .child = name };
    }

    pub fn children() Shape {
        return .{ .children = {} };
    }

    pub fn named(name: []const u8) Shape {
        return .{ .name = name };
    }
};

pub const IgnoreUnknownFields = struct {
    node: bool = false,
    property: bool = false,
    argument: bool = false,

    pub const none: @This() = .{};
    pub const all: @This() = .{ .node = true, .property = true, .argument = true };
};

pub const DuplicateNodeBehavior = enum { use_first, @"error", use_last };

/// Details for the most recent `InvalidData` error. Dynamic input names are
/// copied so diagnostics returned by `decodeFromSlice` never borrow its DOM.
pub const DecodeDiagnostics = struct {
    kind: Kind = .none,
    message: []const u8 = "",
    field_name: ?[]const u8 = null,
    expected_name: ?[]const u8 = null,
    target_type: ?[]const u8 = null,
    argument_index: ?usize = null,
    actual_name_buffer: [256]u8 = undefined,
    actual_name_len: u16 = 0,
    actual_name_truncated: bool = false,

    pub const Kind = enum {
        none,
        missing_node,
        duplicate_node,
        missing_property,
        missing_argument,
        unexpected_node,
        unexpected_property,
        unexpected_argument,
        type_mismatch,
        overflow,
        depth_limit_exceeded,
    };

    pub fn actualName(diagnostics: *const DecodeDiagnostics) []const u8 {
        return diagnostics.actual_name_buffer[0..diagnostics.actual_name_len];
    }
};

pub const DecodeOptions = struct {
    diagnostics: ?*DecodeDiagnostics = null,
    ignore_unknown_fields: IgnoreUnknownFields = .none,
    duplicate_node_behavior: DuplicateNodeBehavior = .@"error",
    max_depth: usize = 128,
};

pub const DecodeFromSliceOptions = struct {
    parse: Parser.ParseOptions = .{},
    decode: DecodeOptions = .{},
};

pub const DecodeError = error{ InvalidData, OutOfMemory };

/// Owns every allocation reachable through `value` in one arena.
pub fn Decoded(comptime T: type) type {
    return struct {
        arena: *ArenaAllocator,
        value: T,

        pub fn deinit(self: @This()) void {
            const allocator = self.arena.child_allocator;
            self.arena.deinit();
            allocator.destroy(self.arena);
        }
    };
}

/// Decodes `doc` without borrowing from it; the returned value has its own arena.
pub fn decodeFromDocument(
    gpa: Allocator,
    doc: *const Document,
    comptime T: type,
    options: DecodeOptions,
) DecodeError!Decoded(T) {
    if (options.diagnostics) |diagnostics| diagnostics.* = .{};

    const arena = try gpa.create(ArenaAllocator);
    errdefer gpa.destroy(arena);
    arena.* = .init(gpa);
    errdefer arena.deinit();

    var decoder: Decoder = .{
        .arena = arena.allocator(),
        .options = options,
    };
    return .{
        .arena = arena,
        .value = try decoder.decodeRoot(T, doc),
    };
}

/// Parses `source`, decodes an independent owned value.
pub fn decodeFromSlice(
    gpa: Allocator,
    source: []const u8,
    comptime T: type,
    options: DecodeFromSliceOptions,
) (Parser.ParseError || DecodeError)!Decoded(T) {
    var doc = try Parser.parseFromSlice(gpa, source, options.parse);
    defer doc.deinit();
    return decodeFromDocument(gpa, &doc, T, options.decode);
}

const Decoder = struct {
    arena: Allocator,
    options: DecodeOptions,
    field_name: ?[]const u8 = null,
    target_type: ?[]const u8 = null,

    fn decodeRoot(decoder: *Decoder, comptime T: type, doc: *const Document) DecodeError!T {
        return switch (@typeInfo(T)) {
            .@"struct" => decoder.decodeDocumentStruct(T, doc),
            .@"union" => decoder.decodeNodeStream(T, doc.nodes.items, 0),
            .optional => |optional| blk: {
                if (@typeInfo(optional.child) != .@"union")
                    @compileError("only tagged union optional KDL document root is supported");
                break :blk decoder.decodeNodeStream(T, doc.nodes.items, 0);
            },
            .pointer => |pointer| switch (pointer.size) {
                .slice => blk: {
                    if (pointer.child == u8 or @typeInfo(pointer.child) != .@"union")
                        @compileError("KDL document root slice must contain a tagged union");
                    break :blk decoder.decodeNodeStream(T, doc.nodes.items, 0);
                },
                .one => blk: {
                    validateStructPointer(T, pointer);
                    const value = try decoder.arena.create(pointer.child);
                    value.* = try decoder.decodeDocumentStruct(pointer.child, doc);
                    break :blk value;
                },
                else => @compileError("unsupported KDL document root pointer: " ++ @typeName(T)),
            },
            else => @compileError("KDL document root must be a struct, struct pointer, tagged union, optional tagged union, or tagged-union slice"),
        };
    }

    fn decodeDocumentStruct(decoder: *Decoder, comptime T: type, doc: *const Document) DecodeError!T {
        validateDocumentStruct(T);
        var result: T = undefined;
        inline for (@typeInfo(T).@"struct".fields) |field| {
            decoder.setTarget(field.name, field.type);
            const name = if (comptime declaredShape(T, field.name)) |shape| shape.name else field.name;
            const matches = findNamedNodes(doc.nodes.items, name);
            if (matches.count == 0) {
                @field(result, field.name) = try decoder.missingField(
                    field,
                    .missing_node,
                    "missing required node",
                    name,
                    null,
                );
            } else {
                @field(result, field.name) = try decoder.decodeNamedNodes(
                    field.type,
                    doc.nodes.items,
                    name,
                    matches,
                    0,
                );
            }
        }

        if (!decoder.options.ignore_unknown_fields.node) {
            for (doc.nodes.items) |*doc_node| {
                if (!documentNodeClaimed(T, doc_node.name.value))
                    return decoder.failActual(.unexpected_node, "unexpected node", doc_node.name.value);
            }
        }
        return result;
    }

    fn decodeNamedNodes(
        decoder: *Decoder,
        comptime T: type,
        nodes: []const Document.Node,
        name: []const u8,
        matches: NamedNodes,
        depth: usize,
    ) DecodeError!T {
        if (comptime isCollectionSlice(T)) {
            const Child = @typeInfo(T).pointer.child;
            const values = try decoder.arena.alloc(Child, matches.count);
            var out_i: usize = 0;
            for (nodes) |*doc_node| {
                if (std.mem.eql(u8, doc_node.name.value, name)) {
                    values[out_i] = try decoder.decodeNodePayload(Child, doc_node, depth + 1);
                    out_i += 1;
                }
            }
            return values;
        }

        const selected_index: usize = if (matches.count == 1) matches.first.? else switch (decoder.options.duplicate_node_behavior) {
            .use_first => matches.first.?,
            .use_last => matches.last.?,
            .@"error" => return decoder.failExpected(.duplicate_node, "duplicate singleton node", name, null),
        };
        return decoder.decodeNodePayload(T, &nodes[selected_index], depth + 1);
    }

    fn decodeNodePayload(decoder: *Decoder, comptime T: type, doc_node: *const Document.Node, depth: usize) DecodeError!T {
        if (depth > decoder.options.max_depth)
            return decoder.failActual(.depth_limit_exceeded, "decode depth limit exceeded", doc_node.name.value);

        return switch (@typeInfo(T)) {
            .optional => |optional| blk: {
                if (comptime isScalarType(optional.child)) {
                    const value = doc_node.arg(0) orelse {
                        try decoder.checkUnknownNodeContent(optional.child, doc_node);
                        break :blk null;
                    };
                    if (value.* == .null) {
                        try decoder.checkUnknownNodeContent(optional.child, doc_node);
                        break :blk null;
                    }
                }
                break :blk try decoder.decodeNodePayload(optional.child, doc_node, depth);
            },
            .pointer => |pointer| switch (pointer.size) {
                .one => blk: {
                    validateStructPointer(T, pointer);
                    const value = try decoder.arena.create(pointer.child);
                    value.* = try decoder.decodeNodePayload(pointer.child, doc_node, depth);
                    break :blk value;
                },
                .slice => decoder.decodeScalarNode(T, doc_node),
                else => @compileError("unsupported KDL pointer payload: " ++ @typeName(T)),
            },
            .@"struct" => decoder.decodeNodeStruct(T, doc_node, depth),
            .@"union" => decoder.decodeUnionNode(T, doc_node, depth),
            .void => blk: {
                try decoder.checkUnknownNodeContent(void, doc_node);
                break :blk {};
            },
            else => decoder.decodeScalarNode(T, doc_node),
        };
    }

    fn decodeScalarNode(decoder: *Decoder, comptime T: type, doc_node: *const Document.Node) DecodeError!T {
        const value = doc_node.arg(0) orelse
            return decoder.failExpected(.missing_argument, "missing required argument", null, 0);
        const result = try decoder.decodeScalar(T, value.*);
        try decoder.checkUnknownNodeContent(T, doc_node);
        return result;
    }

    fn decodeNodeStruct(decoder: *Decoder, comptime T: type, doc_node: *const Document.Node, depth: usize) DecodeError!T {
        validateNodeStruct(T);
        var result: T = undefined;
        inline for (@typeInfo(T).@"struct".fields) |field| {
            decoder.setTarget(field.name, field.type);
            const shape = comptime declaredShape(T, field.name).?;
            switch (shape) {
                .argument => |argument| {
                    if (doc_node.arg(argument)) |value| {
                        @field(result, field.name) = try decoder.decodeScalar(field.type, value.*);
                    } else {
                        @field(result, field.name) = try decoder.missingField(
                            field,
                            .missing_argument,
                            "missing required argument",
                            null,
                            argument,
                        );
                    }
                },
                .property => |property| {
                    const name = property orelse field.name;
                    if (doc_node.prop(name)) |value| {
                        @field(result, field.name) = try decoder.decodeScalar(field.type, value.*);
                    } else {
                        @field(result, field.name) = try decoder.missingField(
                            field,
                            .missing_property,
                            "missing required property",
                            name,
                            null,
                        );
                    }
                },
                .child => |child_named| {
                    const name = child_named orelse field.name;
                    const nodes = childNodes(doc_node);
                    const matches = findNamedNodes(nodes, name);
                    if (matches.count == 0) {
                        @field(result, field.name) = try decoder.missingField(
                            field,
                            .missing_node,
                            "missing required child node",
                            name,
                            null,
                        );
                    } else {
                        @field(result, field.name) = try decoder.decodeNamedNodes(
                            field.type,
                            nodes,
                            name,
                            matches,
                            depth,
                        );
                    }
                },
                .children => {
                    const nodes = childNodes(doc_node);
                    if (nodes.len == 0) {
                        @field(result, field.name) = try decoder.missingField(
                            field,
                            .missing_node,
                            "missing required child node",
                            null,
                            null,
                        );
                    } else {
                        @field(result, field.name) = try decoder.decodeNodeStream(field.type, nodes, depth);
                    }
                },
                else => unreachable,
            }
        }
        try decoder.checkUnknownNodeContent(T, doc_node);
        return result;
    }

    fn decodeNodeStream(decoder: *Decoder, comptime T: type, nodes: []const Document.Node, depth: usize) DecodeError!T {
        return switch (@typeInfo(T)) {
            .pointer => |pointer| blk: {
                if (pointer.size != .slice or @typeInfo(pointer.child) != .@"union")
                    @compileError("KDL node stream must be a tagged union, optional tagged union, or tagged-union slice");
                validateTaggedUnion(pointer.child);
                var recognized: usize = 0;
                for (nodes) |*doc_node| {
                    if (unionRecognizes(pointer.child, doc_node.name.value)) recognized += 1 else if (!decoder.options.ignore_unknown_fields.node)
                        return decoder.failActual(.unexpected_node, "unexpected node", doc_node.name.value);
                }
                const values = try decoder.arena.alloc(pointer.child, recognized);
                var out_i: usize = 0;
                for (nodes) |*doc_node| {
                    if (unionRecognizes(pointer.child, doc_node.name.value)) {
                        values[out_i] = try decoder.decodeUnionNode(pointer.child, doc_node, depth + 1);
                        out_i += 1;
                    }
                }
                break :blk values;
            },
            .optional => |optional| blk: {
                if (@typeInfo(optional.child) != .@"union")
                    @compileError("optional KDL node stream target must contain a tagged union");
                const index = try decoder.selectStreamNode(optional.child, nodes);
                break :blk if (index) |i| try decoder.decodeUnionNode(optional.child, &nodes[i], depth + 1) else null;
            },
            .@"union" => blk: {
                const index = (try decoder.selectStreamNode(T, nodes)) orelse
                    return decoder.failExpected(.missing_node, "missing required node", null, null);
                break :blk decoder.decodeUnionNode(T, &nodes[index], depth + 1);
            },
            else => @compileError("KDL node stream must be a tagged union, optional tagged union, or tagged-union slice"),
        };
    }

    fn selectStreamNode(decoder: *Decoder, comptime U: type, nodes: []const Document.Node) DecodeError!?usize {
        validateTaggedUnion(U);
        var first: ?usize = null;
        var last: ?usize = null;
        var count: usize = 0;
        for (nodes, 0..) |*doc_node, i| {
            if (unionRecognizes(U, doc_node.name.value)) {
                if (first == null) first = i;
                last = i;
                count += 1;
            } else if (!decoder.options.ignore_unknown_fields.node) {
                return decoder.failActual(.unexpected_node, "unexpected node", doc_node.name.value);
            }
        }
        if (count <= 1) return first;
        return switch (decoder.options.duplicate_node_behavior) {
            .use_first => first,
            .use_last => last,
            .@"error" => decoder.failExpected(.duplicate_node, "duplicate singleton node", null, null),
        };
    }

    fn decodeUnionNode(decoder: *Decoder, comptime U: type, doc_node: *const Document.Node, depth: usize) DecodeError!U {
        validateTaggedUnion(U);
        inline for (@typeInfo(U).@"union".fields) |field| {
            if (std.mem.eql(u8, effectiveName(U, field.name), doc_node.name.value)) {
                const payload = try decoder.decodeNodePayload(field.type, doc_node, depth);
                return @unionInit(U, field.name, payload);
            }
        }
        return decoder.failActual(.unexpected_node, "unexpected node", doc_node.name.value);
    }

    fn decodeScalar(decoder: *Decoder, comptime T: type, value: Document.Value) DecodeError!T {
        if (@typeInfo(T) == .optional) {
            const Child = @typeInfo(T).optional.child;
            if (value == .null) return null;
            return try decoder.decodeScalar(Child, value);
        }

        return switch (@typeInfo(T)) {
            .int => value.asInt(T) catch |err| switch (err) {
                error.Overflow => decoder.failExpected(.overflow, "numeric value is out of range", null, null),
                error.NotANumber, error.NotAnInteger => decoder.failExpected(.type_mismatch, "expected an integer", null, null),
            },
            .float => value.asFloat(T) catch decoder.failExpected(.type_mismatch, "expected a number", null, null),
            .bool => switch (value) {
                .boolean => |boolean| boolean,
                else => decoder.failExpected(.type_mismatch, "expected a boolean", null, null),
            },
            .pointer => |pointer| blk: {
                if (pointer.size != .slice or pointer.child != u8)
                    @compileError("unsupported KDL scalar pointer type: " ++ @typeName(T));
                const string = value.asString() orelse
                    return decoder.failExpected(.type_mismatch, "expected a string", null, null);
                break :blk try decoder.arena.dupe(u8, string);
            },
            .@"enum" => decoder.decodeEnum(T, value),
            else => @compileError("unsupported KDL scalar type: " ++ @typeName(T)),
        };
    }

    fn decodeEnum(decoder: *Decoder, comptime E: type, value: Document.Value) DecodeError!E {
        const string = value.asString() orelse
            return decoder.failExpected(.type_mismatch, "expected a string for enum", null, null);
        validateEnum(E);
        inline for (@typeInfo(E).@"enum".fields) |field| {
            if (std.mem.eql(u8, effectiveName(E, field.name), string))
                return @enumFromInt(field.value);
        }
        return decoder.failActual(.type_mismatch, "unknown enum tag", string);
    }

    fn missingField(
        decoder: *Decoder,
        comptime field: std.builtin.Type.StructField,
        kind: DecodeDiagnostics.Kind,
        message: []const u8,
        expected_name: ?[]const u8,
        argument_index: ?usize,
    ) DecodeError!field.type {
        if (field.defaultValue()) |default| return default;
        return switch (@typeInfo(field.type)) {
            .optional => null,
            .pointer => |pointer| if (pointer.size == .slice and pointer.child != u8)
                try decoder.arena.alloc(pointer.child, 0)
            else
                decoder.failExpected(kind, message, expected_name, argument_index),
            else => decoder.failExpected(kind, message, expected_name, argument_index),
        };
    }

    fn checkUnknownNodeContent(decoder: *Decoder, comptime T: type, doc_node: *const Document.Node) DecodeError!void {
        var argument_index: usize = 0;
        for (doc_node.entries.items) |*entry| {
            if (entry.key) |key| {
                if (!decoder.options.ignore_unknown_fields.property and !propertyClaimed(T, key.value))
                    return decoder.failActual(.unexpected_property, "unexpected property", key.value);
            } else {
                if (!decoder.options.ignore_unknown_fields.argument and !argumentClaimed(T, argument_index))
                    return decoder.failExpected(.unexpected_argument, "unexpected argument", null, argument_index);
                argument_index += 1;
            }
        }
        if (!decoder.options.ignore_unknown_fields.node) {
            for (childNodes(doc_node)) |*child| {
                if (!childClaimed(T, child.name.value))
                    return decoder.failActual(.unexpected_node, "unexpected child node", child.name.value);
            }
        }
    }

    fn failExpected(
        decoder: *Decoder,
        kind: DecodeDiagnostics.Kind,
        message: []const u8,
        expected_name: ?[]const u8,
        argument_index: ?usize,
    ) DecodeError {
        if (decoder.options.diagnostics) |diagnostics| {
            diagnostics.kind = kind;
            diagnostics.message = message;
            diagnostics.field_name = decoder.field_name;
            diagnostics.target_type = decoder.target_type;
            diagnostics.expected_name = expected_name;
            diagnostics.argument_index = argument_index;
        }
        return error.InvalidData;
    }

    fn failActual(decoder: *Decoder, kind: DecodeDiagnostics.Kind, message: []const u8, actual_name: []const u8) DecodeError {
        if (decoder.options.diagnostics) |diagnostics| {
            diagnostics.kind = kind;
            diagnostics.message = message;
            diagnostics.field_name = decoder.field_name;
            diagnostics.target_type = decoder.target_type;
            const len = @min(actual_name.len, diagnostics.actual_name_buffer.len);
            @memcpy(diagnostics.actual_name_buffer[0..len], actual_name[0..len]);
            diagnostics.actual_name_len = @intCast(len);
            diagnostics.actual_name_truncated = actual_name.len > len;
        }
        return error.InvalidData;
    }

    fn setTarget(decoder: *Decoder, comptime field_name: []const u8, comptime T: type) void {
        decoder.field_name = field_name;
        decoder.target_type = @typeName(T);
    }
};

fn childNodes(doc_node: *const Document.Node) []const Document.Node {
    return if (doc_node.children) |block| block.nodes.items else &.{};
}

fn isCollectionSlice(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .pointer => |pointer| pointer.size == .slice and pointer.child != u8,
        else => false,
    };
}

fn isScalarType(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .int, .float, .bool, .@"enum" => true,
        .pointer => |pointer| pointer.size == .slice and pointer.child == u8,
        else => false,
    };
}

fn validateStructPointer(comptime T: type, comptime pointer: std.builtin.Type.Pointer) void {
    if (pointer.size != .one or @typeInfo(pointer.child) != .@"struct" or pointer.is_allowzero or
        pointer.sentinel_ptr != null or pointer.address_space != .generic or pointer.alignment != null)
        @compileError("KDL one-item pointer must use default attributes and point to a struct: " ++ @typeName(T));
}

fn declaredShape(comptime T: type, comptime name: []const u8) ?node.Shape {
    if (!@hasDecl(T, "KDL")) return null;
    const KDL = T.KDL;
    if (!@hasDecl(KDL, name)) return null;
    const shape = @field(KDL, name);
    if (@TypeOf(shape) != node.Shape)
        @compileError(@typeName(T) ++ ".KDL." ++ name ++ " must have type kdl.Node");
    return shape;
}

fn validateDocumentStruct(comptime T: type) void {
    inline for (@typeInfo(T).@"struct".fields) |field| {
        if (comptime declaredShape(T, field.name)) |shape| switch (shape) {
            .name => {},
            else => @compileError(@typeName(T) ++ ".KDL." ++ field.name ++ " must use node.named at document scope"),
        };
    }
    validateSchemaDeclarations(T);
    validateStructCollisions(T, .document);
}

fn validateNodeStruct(comptime T: type) void {
    inline for (@typeInfo(T).@"struct".fields) |field| {
        const shape = comptime declaredShape(T, field.name) orelse
            @compileError(@typeName(T) ++ ".KDL must describe node field " ++ field.name);
        switch (shape) {
            .argument, .property, .child => {},
            .children => validateNodeStreamType(field.type),
            else => @compileError(@typeName(T) ++ ".KDL." ++ field.name ++ " uses a shape invalid inside a node"),
        }
    }
    validateSchemaDeclarations(T);
    validateStructCollisions(T, .node);
}

fn validateSchemaDeclarations(comptime T: type) void {
    if (!@hasDecl(T, "KDL")) return;
    inline for (@typeInfo(T.KDL).@"struct".decls) |decl| {
        if (comptime !hasTypeField(T, decl.name))
            @compileError(@typeName(T) ++ ".KDL declares unknown field or variant " ++ decl.name);
    }
}

fn hasTypeField(comptime T: type, comptime name: []const u8) bool {
    switch (@typeInfo(T)) {
        .@"struct" => |info| inline for (info.fields) |field| {
            if (std.mem.eql(u8, name, field.name)) return true;
        },
        .@"union" => |info| inline for (info.fields) |field| {
            if (std.mem.eql(u8, name, field.name)) return true;
        },
        .@"enum" => |info| inline for (info.fields) |field| {
            if (std.mem.eql(u8, name, field.name)) return true;
        },
        else => unreachable,
    }
    return false;
}

const StructContext = enum { document, node };

fn validateStructCollisions(comptime T: type, comptime context: StructContext) void {
    const fields = @typeInfo(T).@"struct".fields;
    inline for (fields, 0..) |left, i| {
        inline for (fields[i + 1 ..]) |right| {
            if (context == .document) {
                if (comptime std.mem.eql(u8, effectiveName(T, left.name), effectiveName(T, right.name)))
                    @compileError(@typeName(T) ++ " has duplicate document node mappings");
            } else {
                const a = comptime declaredShape(T, left.name).?;
                const b = comptime declaredShape(T, right.name).?;
                switch (a) {
                    .argument => |aa| switch (b) {
                        .argument => |bb| if (comptime aa == bb) @compileError(@typeName(T) ++ " has duplicate argument indexes"),
                        else => {},
                    },
                    .property => |ap| switch (b) {
                        .property => |bp| if (comptime std.mem.eql(u8, ap orelse left.name, bp orelse right.name))
                            @compileError(@typeName(T) ++ " has duplicate property mappings"),
                        else => {},
                    },
                    .child => |ac| switch (b) {
                        .child => |bc| if (comptime std.mem.eql(u8, ac orelse left.name, bc orelse right.name))
                            @compileError(@typeName(T) ++ " has duplicate child mappings"),
                        .children => @compileError(@typeName(T) ++ " cannot mix node.children with named children"),
                        else => {},
                    },
                    .children => switch (b) {
                        .child, .children => @compileError(@typeName(T) ++ " cannot mix node.children with other child mappings"),
                        else => {},
                    },
                    else => unreachable,
                }
            }
        }
    }
}

fn validateTaggedUnion(comptime U: type) void {
    const info = @typeInfo(U).@"union";
    if (info.tag_type == null) @compileError("KDL node union must be tagged: " ++ @typeName(U));
    inline for (info.fields) |field| {
        if (comptime declaredShape(U, field.name)) |shape| switch (shape) {
            .name => {},
            else => @compileError(@typeName(U) ++ ".KDL." ++ field.name ++ " must use node.named"),
        };
    }
    validateSchemaDeclarations(U);
    inline for (info.fields, 0..) |left, i| {
        inline for (info.fields[i + 1 ..]) |right| {
            if (comptime std.mem.eql(u8, effectiveName(U, left.name), effectiveName(U, right.name)))
                @compileError(@typeName(U) ++ " has duplicate node names");
        }
    }
}

fn validateEnum(comptime E: type) void {
    const info = @typeInfo(E).@"enum";
    inline for (info.fields) |field| {
        if (comptime declaredShape(E, field.name)) |shape| switch (shape) {
            .name => {},
            else => @compileError(@typeName(E) ++ ".KDL." ++ field.name ++ " must use node.named"),
        };
    }
    validateSchemaDeclarations(E);
    inline for (info.fields, 0..) |left, i| {
        inline for (info.fields[i + 1 ..]) |right| {
            if (comptime std.mem.eql(u8, effectiveName(E, left.name), effectiveName(E, right.name)))
                @compileError(@typeName(E) ++ " has duplicate enum names");
        }
    }
}

fn validateNodeStreamType(comptime T: type) void {
    const U = switch (@typeInfo(T)) {
        .@"union" => T,
        .optional => |optional| optional.child,
        .pointer => |pointer| if (pointer.size == .slice) pointer.child else @compileError("node.children requires a tagged union target"),
        else => @compileError("node.children requires a tagged union target"),
    };
    if (@typeInfo(U) != .@"union") @compileError("node.children requires a tagged union target");
    validateTaggedUnion(U);
}

fn effectiveName(comptime T: type, comptime field_name: []const u8) []const u8 {
    return if (comptime declaredShape(T, field_name)) |shape| shape.name else field_name;
}

fn unionRecognizes(comptime U: type, name: []const u8) bool {
    inline for (@typeInfo(U).@"union".fields) |field| {
        if (std.mem.eql(u8, effectiveName(U, field.name), name)) return true;
    }
    return false;
}

fn documentNodeClaimed(comptime T: type, name: []const u8) bool {
    inline for (@typeInfo(T).@"struct".fields) |field| {
        if (std.mem.eql(u8, effectiveName(T, field.name), name)) return true;
    }
    return false;
}

fn argumentClaimed(comptime T: type, index: usize) bool {
    if (T == void or isScalarType(T)) return index == 0 and T != void;
    if (@typeInfo(T) != .@"struct") return false;
    inline for (@typeInfo(T).@"struct".fields) |field| switch (comptime declaredShape(T, field.name).?) {
        .argument => |argument| if (argument == index) return true,
        else => {},
    };
    return false;
}

fn propertyClaimed(comptime T: type, name: []const u8) bool {
    if (@typeInfo(T) != .@"struct") return false;
    inline for (@typeInfo(T).@"struct".fields) |field| switch (comptime declaredShape(T, field.name).?) {
        .property => |property| if (std.mem.eql(u8, property orelse field.name, name)) return true,
        else => {},
    };
    return false;
}

fn childClaimed(comptime T: type, name: []const u8) bool {
    if (@typeInfo(T) != .@"struct") return false;
    inline for (@typeInfo(T).@"struct".fields) |field| switch (comptime declaredShape(T, field.name).?) {
        .child => |child_named| if (std.mem.eql(u8, child_named orelse field.name, name)) return true,
        .children => return true,
        else => {},
    };
    return false;
}

const NamedNodes = struct {
    count: usize = 0,
    first: ?usize = null,
    last: ?usize = null,
};

fn findNamedNodes(nodes: []const Document.Node, name: []const u8) NamedNodes {
    var matches: NamedNodes = .{};
    for (nodes, 0..) |n, i| {
        if (std.mem.eql(u8, n.name.value, name)) {
            if (matches.first == null) matches.first = i;
            matches.last = i;
            matches.count += 1;
        }
    }
    return matches;
}

test "decodeFromSlice decodes a required scalar root node" {
    const Config = struct { port: u16 };

    var decoded = try decodeFromSlice(std.testing.allocator, "port 8080", Config, .{});
    defer decoded.deinit();

    try std.testing.expectEqual(@as(u16, 8080), decoded.value.port);
}

test "decodeFromSlice decodes ordered union nodes and recursive children" {
    const Route = struct {
        path: []const u8,
        subroutes: []@This(),

        pub const KDL = struct {
            pub const path = node.arg(0);
            pub const subroutes = node.childNamed("route");
        };
    };
    const Plugin = struct {
        name: []const u8,
        endpoint: []const u8,

        pub const KDL = struct {
            pub const name = node.arg(0);
            pub const endpoint = node.propNamed("url");
        };
    };
    const TopLevelNode = union(enum) {
        route: Route,
        web_plugin: Plugin,

        pub const KDL = struct {
            pub const web_plugin = node.named("plugin");
        };
    };

    var decoded = try decodeFromSlice(
        std.testing.allocator,
        \\route "/api" {
        \\    route "/api/v1"
        \\}
        \\plugin "http" url="https://example.org/http"
    ,
        []TopLevelNode,
        .{},
    );
    defer decoded.deinit();

    try std.testing.expectEqual(@as(usize, 2), decoded.value.len);
    try std.testing.expectEqualStrings("/api", decoded.value[0].route.path);
    try std.testing.expectEqualStrings("/api/v1", decoded.value[0].route.subroutes[0].path);
    try std.testing.expectEqualStrings("http", decoded.value[1].web_plugin.name);
    try std.testing.expectEqualStrings("https://example.org/http", decoded.value[1].web_plugin.endpoint);
}

test "root node cardinality honors optionals defaults collections and duplicate policy" {
    const Config = struct {
        item: []u16,
        enabled: ?bool,
        limit: u8 = 7,
        port: u16,
    };
    const source =
        \\item 1
        \\item 2
        \\port 80
        \\port 81
    ;

    var diagnostics: DecodeDiagnostics = .{};
    try std.testing.expectError(error.InvalidData, decodeFromSlice(
        std.testing.allocator,
        source,
        Config,
        .{ .decode = .{ .diagnostics = &diagnostics } },
    ));
    try std.testing.expectEqual(.duplicate_node, diagnostics.kind);
    try std.testing.expectEqualStrings("port", diagnostics.field_name.?);
    try std.testing.expectEqualStrings("u16", diagnostics.target_type.?);

    var decoded = try decodeFromSlice(std.testing.allocator, source, Config, .{
        .decode = .{ .duplicate_node_behavior = .use_last },
    });
    defer decoded.deinit();

    try std.testing.expectEqualSlices(u16, &.{ 1, 2 }, decoded.value.item);
    try std.testing.expectEqual(@as(?bool, null), decoded.value.enabled);
    try std.testing.expectEqual(@as(u8, 7), decoded.value.limit);
    try std.testing.expectEqual(@as(u16, 81), decoded.value.port);
}

test "node payload owns scalars enum values and optional struct pointers" {
    const Mode = enum {
        dev,

        pub const KDL = struct {
            pub const dev = node.named("development");
        };
    };
    const Server = struct {
        port: u16,

        pub const KDL = struct {
            pub const port = node.arg(0);
        };
    };
    const App = struct {
        mode: Mode,
        enabled: ?bool,
        label: []u8,
        server: ?*const Server,

        pub const KDL = struct {
            pub const mode = node.arg(0);
            pub const enabled = node.prop();
            pub const label = node.prop();
            pub const server = node.child();
        };
    };
    const Config = struct { app: *App };

    var decoded = try decodeFromSlice(
        std.testing.allocator,
        \\app "development" enabled=#null label="first" label="last" {
        \\    server 8080
        \\}
    ,
        Config,
        .{},
    );
    defer decoded.deinit();

    try std.testing.expectEqual(Mode.dev, decoded.value.app.mode);
    try std.testing.expectEqual(@as(?bool, null), decoded.value.app.enabled);
    try std.testing.expectEqualStrings("last", decoded.value.app.label);
    decoded.value.app.label[0] = 'L';
    try std.testing.expectEqualStrings("Last", decoded.value.app.label);
    try std.testing.expectEqual(@as(u16, 8080), decoded.value.app.server.?.port);
}

test "unknown arguments properties and nodes are controlled independently" {
    const Known = struct {
        value: u8,

        pub const KDL = struct {
            pub const value = node.arg(0);
        };
    };
    const Config = struct { known: Known };
    const source =
        \\known 1 2 extra-property=3 {
        \\    extra-child
        \\}
        \\extra-root
    ;

    var diagnostics: DecodeDiagnostics = .{};
    try std.testing.expectError(error.InvalidData, decodeFromSlice(
        std.testing.allocator,
        source,
        Config,
        .{ .decode = .{ .diagnostics = &diagnostics } },
    ));
    try std.testing.expectEqual(.unexpected_argument, diagnostics.kind);
    try std.testing.expectEqual(@as(?usize, 1), diagnostics.argument_index);

    diagnostics = .{};
    try std.testing.expectError(error.InvalidData, decodeFromSlice(
        std.testing.allocator,
        source,
        Config,
        .{ .decode = .{
            .diagnostics = &diagnostics,
            .ignore_unknown_fields = .{ .argument = true },
        } },
    ));
    try std.testing.expectEqual(.unexpected_property, diagnostics.kind);
    try std.testing.expectEqualStrings("extra-property", diagnostics.actualName());

    diagnostics = .{};
    try std.testing.expectError(error.InvalidData, decodeFromSlice(
        std.testing.allocator,
        source,
        Config,
        .{ .decode = .{
            .diagnostics = &diagnostics,
            .ignore_unknown_fields = .{ .argument = true, .property = true },
        } },
    ));
    try std.testing.expectEqual(.unexpected_node, diagnostics.kind);
    try std.testing.expectEqualStrings("extra-child", diagnostics.actualName());

    var decoded = try decodeFromSlice(std.testing.allocator, source, Config, .{
        .decode = .{ .ignore_unknown_fields = .all },
    });
    defer decoded.deinit();
    try std.testing.expectEqual(@as(u8, 1), decoded.value.known.value);
}

test "children decodes an ordered tagged-union child stream" {
    const Event = union(enum) {
        count: u16,
        ready: void,
    };
    const Events = struct {
        items: []Event,

        pub const KDL = struct {
            pub const items = node.children();
        };
    };
    const Config = struct { events: Events };

    var decoded = try decodeFromSlice(
        std.testing.allocator,
        \\events {
        \\    count 2
        \\    ready
        \\}
    ,
        Config,
        .{},
    );
    defer decoded.deinit();

    try std.testing.expectEqual(@as(usize, 2), decoded.value.events.items.len);
    try std.testing.expectEqual(@as(u16, 2), decoded.value.events.items[0].count);
    try std.testing.expect(decoded.value.events.items[1] == .ready);
}

test "decode depth limit rejects deeper child payloads" {
    const Branch = struct {
        children: []@This(),

        pub const KDL = struct {
            pub const children = node.childNamed("branch");
        };
    };
    const Config = struct { branch: Branch };
    var diagnostics: DecodeDiagnostics = .{};

    try std.testing.expectError(error.InvalidData, decodeFromSlice(
        std.testing.allocator,
        \\branch {
        \\    branch
        \\}
    ,
        Config,
        .{ .decode = .{ .max_depth = 1, .diagnostics = &diagnostics } },
    ));
    try std.testing.expectEqual(.depth_limit_exceeded, diagnostics.kind);
    try std.testing.expectEqualStrings("branch", diagnostics.actualName());
}

test "decodeFromDocument honors root renames and numeric conversions" {
    const Metrics = struct {
        count: u8,
        ratio: f32,

        pub const KDL = struct {
            pub const count = node.arg(0);
            pub const ratio = node.prop();
        };
    };
    const Config = struct {
        stats: Metrics,

        pub const KDL = struct {
            pub const stats = node.named("metrics");
        };
    };

    var doc = try Parser.parseFromSlice(std.testing.allocator, "metrics 2.0 ratio=0.5", .{});
    defer doc.deinit();
    var decoded = try decodeFromDocument(std.testing.allocator, &doc, Config, .{});
    defer decoded.deinit();

    try std.testing.expectEqual(@as(u8, 2), decoded.value.stats.count);
    try std.testing.expectEqual(@as(f32, 0.5), decoded.value.stats.ratio);
}

test "present optional scalar node without a value decodes null" {
    const Config = struct { maybe: ?u8 };

    var decoded = try decodeFromSlice(std.testing.allocator, "maybe", Config, .{});
    defer decoded.deinit();
    try std.testing.expectEqual(@as(?u8, null), decoded.value.maybe);

    const Required = struct { port: u16 };
    var diagnostics: DecodeDiagnostics = .{};
    try std.testing.expectError(error.InvalidData, decodeFromSlice(
        std.testing.allocator,
        "port",
        Required,
        .{ .decode = .{ .diagnostics = &diagnostics } },
    ));
    try std.testing.expectEqual(.missing_argument, diagnostics.kind);
    try std.testing.expectEqual(@as(?[]const u8, null), diagnostics.expected_name);
    try std.testing.expectEqualStrings("", diagnostics.actualName());
}

test "children decodes recognized child nodes and falls back to a declared default when empty" {
    const Event = union(enum) { ready: void, count: u16 };
    const Events = struct {
        first: Event = .ready,

        pub const KDL = struct {
            pub const first = node.children();
        };
    };
    const Config = struct { events: Events };

    var empty = try decodeFromSlice(std.testing.allocator, "events {}", Config, .{});
    defer empty.deinit();
    try std.testing.expect(empty.value.events.first == .ready);

    var ready = try decodeFromSlice(std.testing.allocator, "events {ready}", Config, .{});
    defer ready.deinit();
    try std.testing.expect(ready.value.events.first == .ready);

    var populated = try decodeFromSlice(
        std.testing.allocator,
        \\events {
        \\    count 5
        \\}
    ,
        Config,
        .{},
    );
    defer populated.deinit();
    try std.testing.expectEqual(@as(u16, 5), populated.value.events.first.count);
}
