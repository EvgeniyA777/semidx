//! Swift declarations and single-unit call evidence (ADR 018).

const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("semidx_core");
const ts = @import("semidx_tree_sitter");
const model = core.model;
const contract = core.contract;

pub const grammar: ts.Grammar = .swift;
pub const capabilities: contract.Capabilities = .{
    .language = .swift,
    .producer = .{
        .name = "frontend.swift",
        .version = std.fmt.comptimePrint("plan-021+ts-abi{d}", .{ts.runtime_abi_version}),
    },
    .entity_roles = &.{ "class", "struct", "enum", "actor", "protocol", "function", "method" },
    .relationship_kinds = &.{.defines},
    .coverage_note = "top-level classes, structs, enums, actors, protocols and functions, " ++
        "and their direct methods; function bodies are not analyzed yet",
};

const eql = std.mem.eql;

fn kind(node: ts.Node, name: []const u8) bool {
    return eql(u8, node.kind(), name);
}

/// The first child, anonymous tokens included, of the given kind.
fn child(node: ts.Node, name: []const u8) ?ts.Node {
    var i: u32 = 0;
    while (node.childAt(i)) |item| : (i += 1) {
        if (kind(item, name)) return item;
    }
    return null;
}

fn identifierText(node: ts.Node, source: []const u8) []const u8 {
    const written = node.text(source);
    if (written.len >= 2 and written[0] == '`' and written[written.len - 1] == '`') {
        return written[1 .. written.len - 1];
    }
    return written;
}

fn isComment(node: ts.Node) bool {
    return kind(node, "comment") or kind(node, "multiline_comment");
}

/// The declaration keyword of a `class_declaration` or `protocol_declaration`:
/// `class`, `struct`, `enum`, `actor`, `extension`, or `protocol`.
fn declarationKeyword(node: ts.Node) ?[]const u8 {
    const keyword = node.childByFieldName("declaration_kind") orelse return null;
    return keyword.kind();
}

fn typeRole(node: ts.Node) ?[]const u8 {
    if (kind(node, "protocol_declaration")) return "protocol";
    if (!kind(node, "class_declaration")) return null;
    const keyword = declarationKeyword(node) orelse return null;
    for ([_][]const u8{ "class", "struct", "enum", "actor" }) |role| {
        if (eql(u8, keyword, role)) return role;
    }
    return null;
}

fn isCallable(node: ts.Node) bool {
    return kind(node, "function_declaration") or kind(node, "protocol_function_declaration");
}

/// The function's own name. `function_declaration` gives the field `name` to
/// both this identifier and the return type, so the identifier is read as the
/// child right after `func`. An operator function has a token there instead and
/// has no name in this slice.
fn functionName(node: ts.Node) ?ts.Node {
    var i: u32 = 0;
    var after_func = false;
    while (node.childAt(i)) |item| : (i += 1) {
        if (after_func) return if (kind(item, "simple_identifier")) item else null;
        if (kind(item, "func")) after_func = true;
    }
    return null;
}

fn access(node: ts.Node) []const u8 {
    const modifiers = child(node, "modifiers") orelse return "internal";
    const visibility = child(modifiers, "visibility_modifier") orelse return "internal";
    return (visibility.childAt(0) orelse return "internal").kind();
}

fn hasModifier(node: ts.Node, source: []const u8, modifier_kind: []const u8, value: []const u8) bool {
    const modifiers = child(node, "modifiers") orelse return false;
    var items = modifiers.namedChildren();
    while (items.next()) |item| {
        if (kind(item, modifier_kind) and eql(u8, item.text(source), value)) return true;
    }
    return false;
}

/// `static func` carries a `static` modifier; `class func` writes the `class`
/// keyword as a direct token of the declaration.
fn isStatic(node: ts.Node, source: []const u8) bool {
    return hasModifier(node, source, "property_modifier", "static") or
        hasModifier(node, source, "property_modifier", "class") or
        child(node, "class") != null;
}

fn hasAttribute(node: ts.Node) bool {
    const modifiers = child(node, "modifiers") orelse return false;
    return child(modifiers, "attribute") != null;
}

fn appendChildren(stack: *std.ArrayList(ts.Node), gpa: Allocator, node: ts.Node) Allocator.Error!void {
    var i = node.childCount();
    while (i > 0) {
        i -= 1;
        try stack.append(gpa, node.childAt(i).?);
    }
}

fn wordByte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte >= 128 or byte == '_' or byte == '`';
}

/// Preserve token spelling while disregarding trivia between type tokens.
fn appendType(out: *std.ArrayList(u8), gpa: Allocator, node: ts.Node, source: []const u8, previous_word: *bool) !void {
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, node);
    while (stack.pop()) |item| {
        if (isComment(item)) continue;
        if (item.childCount() != 0) {
            try appendChildren(&stack, gpa, item);
            continue;
        }
        const spelling = item.text(source);
        if (spelling.len == 0) continue;
        if (previous_word.* and wordByte(spelling[0])) try out.append(gpa, ' ');
        try out.appendSlice(gpa, spelling);
        previous_word.* = wordByte(spelling[spelling.len - 1]);
    }
}

/// `[static ]name(label:Type,...)[ async][->Return]` (ADR 018). The label is
/// the external argument label, which is the parameter name when none is
/// written; the internal name is not part of the signature.
fn signature(builder: *contract.BatchBuilder, node: ts.Node, name: []const u8, source: []const u8) ![]const u8 {
    const gpa = builder.gpa;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    if (isStatic(node, source)) try out.appendSlice(gpa, "static ");
    try out.appendSlice(gpa, name);
    try out.append(gpa, '(');
    var first = true;
    var after_arrow = false;
    var return_type: ?ts.Node = null;
    var is_async = false;
    var i: u32 = 0;
    while (node.childAt(i)) |item| : (i += 1) {
        if (isComment(item)) continue;
        if (after_arrow and return_type == null) {
            return_type = item;
            continue;
        }
        if (kind(item, "->")) after_arrow = true;
        if (kind(item, "async")) is_async = true;
        if (!kind(item, "parameter")) continue;
        if (!first) try out.append(gpa, ',');
        first = false;
        const label = item.childByFieldName("external_name") orelse child(item, "simple_identifier") orelse item;
        try out.appendSlice(gpa, identifierText(label, source));
        try out.append(gpa, ':');
        // A parameter without a written type keeps only its label.
        const colon_end = if (child(item, ":")) |colon| colon.endByte() else item.endByte();
        var parts: u32 = 0;
        var previous_word = false;
        while (item.childAt(parts)) |part| : (parts += 1) {
            if (part.startByte() < colon_end or isComment(part)) continue;
            try appendType(&out, gpa, part, source, &previous_word);
        }
    }
    try out.append(gpa, ')');
    if (is_async) try out.appendSlice(gpa, " async");
    if (return_type) |returned| {
        try out.appendSlice(gpa, "->");
        var previous_word = false;
        try appendType(&out, gpa, returned, source, &previous_word);
    }
    return builder.dupe(out.items);
}

const Container = struct {
    name: []const u8,
    index: u32,
};

const Unsupported = struct {
    seen: std.StringHashMapUnmanaged(void) = .empty,

    fn note(self: *Unsupported, builder: *contract.BatchBuilder, form: []const u8) !void {
        const entry = try self.seen.getOrPut(builder.gpa, form);
        if (entry.found_existing) return;
        try builder.addDiagnostic(.unsupported_construct, try builder.print(
            "Swift construct outside the covered declaration slice: {s}",
            .{form},
        ));
    }
};

/// The name a diagnostic reports for a declaration or statement this slice
/// does not cover.
fn unsupportedForm(node: ts.Node, nested: bool) []const u8 {
    if (kind(node, "class_declaration") or kind(node, "protocol_declaration")) {
        if (declarationKeyword(node)) |keyword| {
            if (eql(u8, keyword, "extension")) return "extension";
        }
        return if (nested) "nested type" else node.kind();
    }
    if (isCallable(node)) return "operator function";
    const names = [_]struct { []const u8, []const u8 }{
        .{ "import_declaration", "import" },
        .{ "property_declaration", "property" },
        .{ "protocol_property_declaration", "property" },
        .{ "init_declaration", "init" },
        .{ "deinit_declaration", "deinit" },
        .{ "subscript_declaration", "subscript" },
        .{ "typealias_declaration", "typealias" },
        .{ "associatedtype_declaration", "associatedtype" },
        .{ "operator_declaration", "operator" },
        .{ "precedence_group_declaration", "precedencegroup" },
        .{ "enum_entry", "enum case" },
        .{ "macro_invocation", "freestanding macro expansion" },
    };
    for (names) |entry| {
        if (kind(node, entry[0])) return entry[1];
    }
    return node.kind();
}

const Directive = enum { open, branch, close, other };

fn directive(node: ts.Node) Directive {
    const keyword = (node.childAt(0) orelse return .other).kind();
    if (eql(u8, keyword, "#if")) return .open;
    if (eql(u8, keyword, "#elseif") or eql(u8, keyword, "#else")) return .branch;
    if (eql(u8, keyword, "#endif")) return .close;
    return .other;
}

/// A covered declaration found in one scope, recorded once the whole scope has
/// been read so that colliding keys can be withheld together.
const Declaration = struct {
    node: ts.Node,
    name: []const u8,
    /// The callable signature; null for a type.
    key: ?[]const u8,
    role: []const u8,
};

pub fn analyze(builder: *contract.BatchBuilder, input: contract.FrontendInput, tree: ts.Tree) !void {
    const root = tree.root();
    if (root.hasError()) {
        try builder.addDiagnostic(.analysis_failed, "the Swift source unit does not parse cleanly");
        return;
    }
    var unsupported: Unsupported = .{};
    defer unsupported.seen.deinit(builder.gpa);
    try analyzeScope(builder, root, null, input.unit.bytes, &unsupported);
    if (builder.entities.items.len == 0) {
        try builder.addDiagnostic(.confirmed_absence, "the parsed unit declares no covered Swift definition");
    }
}

/// Records the covered declarations directly in `scope`: the source file when
/// `container` is null, otherwise a covered type's body. Types are covered only
/// at file scope; a covered type's body is read right after the type.
fn analyzeScope(
    builder: *contract.BatchBuilder,
    scope: ts.Node,
    container: ?Container,
    source: []const u8,
    unsupported: *Unsupported,
) !void {
    const gpa = builder.gpa;
    var keys: std.StringHashMapUnmanaged(usize) = .empty;
    defer keys.deinit(gpa);
    var found: std.ArrayList(Declaration) = .empty;
    defer found.deinit(gpa);

    // Declarations between `#if` and `#endif` depend on compilation conditions
    // this slice does not evaluate, so none of them is recorded.
    var conditional_depth: usize = 0;
    var declarations = scope.namedChildren();
    while (declarations.next()) |node| {
        if (isComment(node)) continue;
        if (kind(node, "directive")) {
            try unsupported.note(builder, "#if conditional compilation");
            switch (directive(node)) {
                .open => conditional_depth += 1,
                .close => conditional_depth -|= 1,
                .branch, .other => {},
            }
            continue;
        }
        if (conditional_depth > 0) {
            try unsupported.note(builder, "declaration inside #if");
            continue;
        }
        const declaration: ?Declaration = blk: {
            if (container == null) {
                if (typeRole(node)) |role| {
                    const name_node = node.childByFieldName("name").?;
                    break :blk .{ .node = node, .name = identifierText(name_node, source), .key = null, .role = role };
                }
            }
            if (isCallable(node)) {
                if (functionName(node)) |name_node| {
                    const name = identifierText(name_node, source);
                    break :blk .{
                        .node = node,
                        .name = name,
                        .key = try signature(builder, node, name, source),
                        .role = if (container == null) "function" else "method",
                    };
                }
            }
            break :blk null;
        };
        const covered = declaration orelse {
            try unsupported.note(builder, unsupportedForm(node, container != null));
            continue;
        };
        // A type's methods are contained by its name, so two types of one
        // name collide whatever their kinds.
        const key = covered.key orelse covered.name;
        const entry = try keys.getOrPut(gpa, key);
        if (!entry.found_existing) entry.value_ptr.* = 0;
        entry.value_ptr.* += 1;
        if (entry.value_ptr.* == 2) try builder.addDiagnostic(.unsupported_construct, try builder.print(
            "Swift {s} collision in {s}: {s}",
            .{
                if (covered.key == null) "type name" else "callable signature",
                if (container) |owner| owner.name else "file scope",
                key,
            },
        ));
        try found.append(gpa, covered);
    }

    for (found.items) |item| {
        if (keys.get(item.key orelse item.name).? != 1) continue;
        const index = try addDefinition(builder, item, container, source);
        if (item.key == null) {
            if (item.node.childByFieldName("body")) |body| {
                try analyzeScope(builder, body, .{ .name = item.name, .index = index }, source, unsupported);
            }
        } else if (item.node.childByFieldName("body") != null) {
            try unsupported.note(builder, "function body (calls pending)");
        }
    }
}

fn addDefinition(
    builder: *contract.BatchBuilder,
    item: Declaration,
    container: ?Container,
    source: []const u8,
) !u32 {
    var labels: [5]model.ExtensionLabel = undefined;
    labels[0] = .{ .key = "swift.construct", .value = if (item.key == null) item.role else "func" };
    labels[1] = .{ .key = "swift.access", .value = access(item.node) };
    var count: usize = 2;
    if (item.key == null) {
        labels[count] = .{
            .key = "swift.supertypes",
            .value = if (child(item.node, "inheritance_specifier") == null) "none" else "declared",
        };
        count += 1;
    } else {
        if (isStatic(item.node, source)) {
            labels[count] = .{ .key = "swift.static", .value = "true" };
            count += 1;
        }
        if (child(item.node, "async") != null) {
            labels[count] = .{ .key = "swift.async", .value = "true" };
            count += 1;
        }
        if (child(item.node, "throws") != null) {
            labels[count] = .{ .key = "swift.throws", .value = "true" };
            count += 1;
        }
    }
    const owned = try builder.dupe(item.name);
    const evidence = evidenceOf(builder.unit, item.node, owned);
    const resolution: model.Resolution = .{ .fact = .{ .method = "covered Swift declaration in this source unit" } };
    const index = try builder.addEntity(.{
        .kind = .definition,
        .identity = .{
            .scope = .{ .unit = builder.unit },
            .language = .swift,
            .role = item.role,
            .name = owned,
            .signature = item.key,
            .container_path = if (container) |owner| try builder.dupeSlice(&.{owner.name}) else &.{},
        },
        .evidence = evidence,
        .extension = .{ .namespace = "swift", .labels = try builder.labels(labels[0..count]) },
        .resolution = resolution,
    });
    try builder.addRelationship(.{
        .kind = .defines,
        .source = if (container) |owner| .{ .entity = owner.index } else .unit_container,
        .target = .{ .local = index },
        .evidence = evidence,
        .resolution = resolution,
    });
    return index;
}

fn evidenceOf(unit: model.SourceUnitId, node: ts.Node, text: []const u8) model.SourceEvidence {
    const range = node.range();
    return .{
        .unit = unit,
        .range = .{
            .start_byte = range.start_byte,
            .end_byte = range.end_byte,
            .start_row = range.start_row,
            .start_column = range.start_column,
            .end_row = range.end_row,
            .end_column = range.end_column,
        },
        .text = text,
    };
}

const testing = std.testing;

fn testBatch(source: []const u8) !contract.BatchBuilder {
    var parser = try ts.Parser.init(.swift);
    defer parser.deinit();
    var tree = try parser.parse(source, null);
    defer tree.deinit();
    const unit: contract.SourceUnit = .{ .id = @enumFromInt(1), .path = "Sample.swift", .language = .swift, .bytes = source };
    var builder = contract.BatchBuilder.init(testing.allocator, unit.id, capabilities);
    errdefer builder.deinit();
    try analyze(&builder, .{ .unit = unit }, tree);
    return builder;
}

fn diagnosticCount(builder: contract.BatchBuilder, diagnostic: model.DiagnosticKind, message: []const u8) usize {
    var count: usize = 0;
    for (builder.diagnostics.items) |item| {
        if (item.kind == diagnostic and std.mem.indexOf(u8, item.message, message) != null) count += 1;
    }
    return count;
}

fn findEntity(builder: contract.BatchBuilder, name: []const u8, signature_key: ?[]const u8) ?contract.DraftEntity {
    for (builder.entities.items) |entity| {
        if (!eql(u8, entity.identity.name.?, name)) continue;
        if (signature_key) |key| {
            if (!eql(u8, entity.identity.signature orelse continue, key)) continue;
        }
        return entity;
    }
    return null;
}

test "Swift records covered types, functions, and direct methods with signatures and labels" {
    var batch = try testBatch(
        \\import Foundation
        \\private struct Box: Equatable {
        \\    var count = 0
        \\    static func make(_ x: Int, label y: String) -> Self { Box() }
        \\    class func shared() {}
        \\    func run() async throws -> [String: Int]? { nil }
        \\    mutating func pick(_ n: Int /* note */) -> String { "m" }
        \\    func decode() -> Int { 1 }
        \\    func decode() -> String { "" }
        \\    static func n() {}
        \\    func n() {}
        \\    func f(g: @escaping (Int) -> Void, x: inout Int, d: Int = 3, xs: Int...) {}
        \\    init() {}
        \\    subscript(i: Int) -> Int { i }
        \\    struct Inner {}
        \\}
        \\fileprivate class K {}
        \\enum E { case a; func f() {} }
        \\public actor A { func g() {} }
        \\public protocol P { func req(x: Int) -> Int; var v: Int { get }; static func s() }
        \\extension Box { func extra() {} }
        \\func top<T: Hashable>(_ t: T, xs: Int...) -> (Int, String) { (1, "") }
        \\func `default`(x y: Int) {}
        \\
    );
    defer batch.deinit();

    const expected = [_]struct { name: []const u8, role: []const u8, key: ?[]const u8 }{
        .{ .name = "Box", .role = "struct", .key = null },
        .{ .name = "make", .role = "method", .key = "static make(_:Int,label:String)->Self" },
        .{ .name = "shared", .role = "method", .key = "static shared()" },
        .{ .name = "run", .role = "method", .key = "run() async->[String:Int]?" },
        .{ .name = "pick", .role = "method", .key = "pick(_:Int)->String" },
        .{ .name = "decode", .role = "method", .key = "decode()->Int" },
        .{ .name = "decode", .role = "method", .key = "decode()->String" },
        .{ .name = "n", .role = "method", .key = "static n()" },
        .{ .name = "n", .role = "method", .key = "n()" },
        .{ .name = "f", .role = "method", .key = "f(g:@escaping(Int)->Void,x:inout Int,d:Int,xs:Int...)" },
        .{ .name = "K", .role = "class", .key = null },
        .{ .name = "E", .role = "enum", .key = null },
        .{ .name = "f", .role = "method", .key = "f()" },
        .{ .name = "A", .role = "actor", .key = null },
        .{ .name = "g", .role = "method", .key = "g()" },
        .{ .name = "P", .role = "protocol", .key = null },
        .{ .name = "req", .role = "method", .key = "req(x:Int)->Int" },
        .{ .name = "s", .role = "method", .key = "static s()" },
        .{ .name = "top", .role = "function", .key = "top(_:T,xs:Int...)->(Int,String)" },
        .{ .name = "default", .role = "function", .key = "default(x:Int)" },
    };
    try testing.expectEqual(expected.len, batch.entities.items.len);
    try testing.expectEqual(expected.len, batch.relationships.items.len);
    for (expected, batch.entities.items) |want, entity| {
        try testing.expectEqualStrings(want.name, entity.identity.name.?);
        try testing.expectEqualStrings(want.role, entity.identity.role);
        if (want.key) |key| {
            try testing.expectEqualStrings(key, entity.identity.signature.?);
        } else {
            try testing.expect(entity.identity.signature == null);
        }
    }
    for (batch.relationships.items) |link| try testing.expectEqual(model.RelationshipKind.defines, link.kind);

    // Methods are contained by their type; types and functions by the file.
    const box = batch.entities.items[0];
    try testing.expectEqualStrings("private", box.extension.get("swift.access").?);
    try testing.expectEqualStrings("declared", box.extension.get("swift.supertypes").?);
    try testing.expectEqualStrings("struct", box.extension.get("swift.construct").?);
    try testing.expectEqual(@as(u32, 0), batch.relationships.items[1].source.entity);
    try testing.expectEqualStrings("Box", batch.entities.items[1].identity.container_path[0]);
    try testing.expect(batch.relationships.items[10].source == .unit_container);
    try testing.expectEqual(@as(u32, 11), batch.relationships.items[12].source.entity);

    const make = batch.entities.items[1];
    try testing.expectEqualStrings("func", make.extension.get("swift.construct").?);
    try testing.expectEqualStrings("internal", make.extension.get("swift.access").?);
    try testing.expectEqualStrings("true", make.extension.get("swift.static").?);
    try testing.expect(make.extension.get("swift.async") == null);
    const run = batch.entities.items[3];
    try testing.expectEqualStrings("true", run.extension.get("swift.async").?);
    try testing.expectEqualStrings("true", run.extension.get("swift.throws").?);
    try testing.expectEqualStrings("true", batch.entities.items[2].extension.get("swift.static").?);
    try testing.expectEqualStrings("fileprivate", batch.entities.items[10].extension.get("swift.access").?);
    try testing.expectEqualStrings("none", batch.entities.items[10].extension.get("swift.supertypes").?);
    try testing.expectEqualStrings("public", batch.entities.items[13].extension.get("swift.access").?);

    for ([_][]const u8{
        "import",    "extension",                     "property", "init", "subscript", "nested type",
        "enum case", "function body (calls pending)",
    }) |form| {
        try testing.expectEqual(@as(usize, 1), diagnosticCount(batch, .unsupported_construct, form));
    }
    try testing.expect(findEntity(batch, "extra", null) == null);
    try testing.expect(findEntity(batch, "Inner", null) == null);
}

test "Swift withholds colliding declarations and conditional ones" {
    var duplicate = try testBatch(
        \\private struct S {
        \\    func f<T: P>(_ t: T) {}
        \\    func f<T: Q>(_ t: T) {}
        \\    func g() {}
        \\    static func == (l: S, r: S) -> Bool { true }
        \\}
        \\struct D {}
        \\class D {}
        \\
    );
    defer duplicate.deinit();
    try testing.expectEqual(@as(usize, 2), duplicate.entities.items.len);
    try testing.expect(findEntity(duplicate, "g", "g()") != null);
    try testing.expectEqual(@as(usize, 1), diagnosticCount(duplicate, .unsupported_construct, "callable signature collision in S: f(_:T)"));
    try testing.expectEqual(@as(usize, 1), diagnosticCount(duplicate, .unsupported_construct, "type name collision in file scope: D"));
    try testing.expectEqual(@as(usize, 1), diagnosticCount(duplicate, .unsupported_construct, "operator function"));

    var conditional = try testBatch(
        \\#if DEBUG
        \\func debugOnly() {}
        \\#else
        \\func releaseOnly() {}
        \\#endif
        \\private class C {
        \\    #if os(macOS)
        \\    func mac() {}
        \\    #endif
        \\    func always() {}
        \\}
        \\
    );
    defer conditional.deinit();
    try testing.expectEqual(@as(usize, 2), conditional.entities.items.len);
    try testing.expect(findEntity(conditional, "C", null) != null);
    try testing.expect(findEntity(conditional, "always", "always()") != null);
    try testing.expectEqual(@as(usize, 1), diagnosticCount(conditional, .unsupported_construct, "#if conditional compilation"));
    try testing.expectEqual(@as(usize, 1), diagnosticCount(conditional, .unsupported_construct, "declaration inside #if"));
}

test "Swift distinguishes parse failure from confirmed absence" {
    var manifest = try testBatch(
        \\// swift-tools-version:5.9
        \\import PackageDescription
        \\let package = Package(name: "Demo", targets: [.target(name: "Demo")])
        \\
    );
    defer manifest.deinit();
    try testing.expectEqual(@as(usize, 0), manifest.entities.items.len);
    try testing.expectEqual(@as(usize, 1), diagnosticCount(manifest, .confirmed_absence, ""));
    try testing.expectEqual(@as(usize, 1), diagnosticCount(manifest, .unsupported_construct, "property"));

    var broken = try testBatch("private class Broken { func m(\n");
    defer broken.deinit();
    try testing.expectEqual(@as(usize, 1), diagnosticCount(broken, .analysis_failed, ""));
    try testing.expectEqual(@as(usize, 0), diagnosticCount(broken, .confirmed_absence, ""));

    // The pinned grammar cannot parse a freestanding macro expansion in a type
    // body, so such a type yields no definitions at all.
    var macro = try testBatch("private struct S {\n    #member(1)\n    func m() {}\n}\n");
    defer macro.deinit();
    try testing.expectEqual(@as(usize, 1), diagnosticCount(macro, .analysis_failed, ""));
}
