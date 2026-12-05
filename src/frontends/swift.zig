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
    .relationship_kinds = &.{ .defines, .calls },
    .coverage_note = "top-level classes, structs, enums, actors, protocols and functions, " ++
        "and their direct methods; calls in their bodies, where a bare, `self.`, or " ++
        "`Self.` callee is a fact only inside a closed private or fileprivate class or " ++
        "struct under ADR 018, and every other call stays unresolved",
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

/// Attributes that compile as the compiler's own attribute even when a macro of
/// the same name is declared (ADR 018 Probe Q). Any other attribute may name an
/// attached macro, and one on a member may add members of any name (Probe R).
const builtin_attributes = [_][]const u8{ "available", "discardableResult", "inlinable", "usableFromInline" };

/// Whether `node` carries an attribute that may name an attached macro.
fn hasMacroCandidateAttribute(node: ts.Node, source: []const u8) bool {
    const holders = [_]?ts.Node{ child(node, "modifiers"), node };
    for (holders) |holder| {
        const attributes = holder orelse continue;
        var i: u32 = 0;
        next: while (attributes.childAt(i)) |item| : (i += 1) {
            if (!kind(item, "attribute")) continue;
            const name = child(item, "user_type") orelse return true;
            for (builtin_attributes) |builtin| {
                if (eql(u8, name.text(source), builtin)) continue :next;
            }
            return true;
        }
    }
    return false;
}

/// Whether any member of a type body, conditional members included, carries
/// an attribute that may name an attached macro.
fn membersCarryMacroCandidate(body: ts.Node, source: []const u8) bool {
    var members = body.namedChildren();
    while (members.next()) |member| {
        if (hasMacroCandidateAttribute(member, source)) return true;
    }
    return false;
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
    /// The type's position in `Analysis.types`.
    slot: usize,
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

/// What a covered type declares under one base name (ADR 018 condition 5).
const Member = struct {
    /// Covered methods of this name, each recorded as a definition.
    methods: u32 = 0,
    /// Every other member of this name: a property, a nested type or
    /// typealias, or a callable this slice withheld.
    other: u32 = 0,
    /// The covered method of this name; meaningful when `methods == 1`.
    index: u32 = 0,
    is_static: bool = false,
    attributed: bool = false,
};

/// What ADR 018 conditions 1, 2, and 5 read about a covered top-level type.
const TypeFacts = struct {
    name: []const u8,
    role: []const u8,
    access: []const u8,
    supertypes: bool,
    attributed: bool,
    body_macro: bool,
    /// A member carries an attribute outside `builtin_attributes`.
    member_macro: bool,
    members: std.StringHashMapUnmanaged(Member) = .empty,
};

/// A covered callable whose body is walked for calls.
const Caller = struct {
    index: u32,
    node: ts.Node,
    /// The enclosing type's position in `Analysis.types`; null for a
    /// top-level function.
    owner: ?usize,
    is_static: bool,
    attributed: bool,
};

/// What ADR 018 condition 2 reads about the whole unit.
const UnitFacts = struct {
    conditional: bool = false,
    typealias: bool = false,
    extension: bool = false,
    top_level_macro: bool = false,
    /// Every type name written in the extended type of an `extension`.
    extended: std.StringHashMapUnmanaged(void) = .empty,
};

const Analysis = struct {
    builder: *contract.BatchBuilder,
    source: []const u8,
    unsupported: Unsupported = .{},
    unit: UnitFacts = .{},
    types: std.ArrayList(TypeFacts) = .empty,
    callers: std.ArrayList(Caller) = .empty,

    fn deinit(self: *Analysis) void {
        const gpa = self.builder.gpa;
        self.unsupported.seen.deinit(gpa);
        self.unit.extended.deinit(gpa);
        for (self.types.items) |*facts| facts.members.deinit(gpa);
        self.types.deinit(gpa);
        self.callers.deinit(gpa);
    }

    fn note(self: *Analysis, form: []const u8) !void {
        try self.unsupported.note(self.builder, form);
    }

    fn member(self: *Analysis, slot: usize, name: []const u8) !*Member {
        const entry = try self.types.items[slot].members.getOrPut(self.builder.gpa, name);
        if (!entry.found_existing) entry.value_ptr.* = .{};
        return entry.value_ptr;
    }
};

pub fn analyze(builder: *contract.BatchBuilder, input: contract.FrontendInput, tree: ts.Tree) !void {
    const root = tree.root();
    if (root.hasError()) {
        try builder.addDiagnostic(.analysis_failed, "the Swift source unit does not parse cleanly");
        return;
    }
    var analysis: Analysis = .{ .builder = builder, .source = input.unit.bytes };
    defer analysis.deinit();
    try scanUnit(&analysis, root);
    try analyzeScope(&analysis, root, null);
    if (builder.entities.items.len == 0) {
        try builder.addDiagnostic(.confirmed_absence, "the parsed unit declares no covered Swift definition");
    }
    for (analysis.callers.items) |caller| try walkCalls(&analysis, caller);
}

/// Reads the unit-wide conditions under which no call is a fact: `#if`, a
/// `typealias` together with an `extension`, an `extension` naming a type, and
/// a top-level freestanding macro expansion.
fn scanUnit(analysis: *Analysis, root: ts.Node) !void {
    const gpa = analysis.builder.gpa;
    var top = root.namedChildren();
    while (top.next()) |node| {
        if (kind(node, "macro_invocation")) analysis.unit.top_level_macro = true;
    }
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, root);
    while (stack.pop()) |node| {
        if (kind(node, "directive")) analysis.unit.conditional = true;
        if (kind(node, "typealias_declaration")) analysis.unit.typealias = true;
        if (kind(node, "class_declaration")) {
            if (declarationKeyword(node)) |keyword| {
                if (eql(u8, keyword, "extension")) {
                    analysis.unit.extension = true;
                    if (node.childByFieldName("name")) |extended| try collectTypeNames(analysis, extended);
                }
            }
        }
        try appendChildren(&stack, gpa, node);
    }
}

/// Every `type_identifier` in an extended type, so `extension Outer.Box` and
/// `extension Array<Box>` both count as naming `Box`.
fn collectTypeNames(analysis: *Analysis, extended: ts.Node) !void {
    const gpa = analysis.builder.gpa;
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, extended);
    while (stack.pop()) |node| {
        if (kind(node, "type_identifier")) {
            try analysis.unit.extended.put(gpa, identifierText(node, analysis.source), {});
        }
        try appendChildren(&stack, gpa, node);
    }
}

/// Records the covered declarations directly in `scope`: the source file when
/// `container` is null, otherwise a covered type's body. Types are covered only
/// at file scope; a covered type's body is read right after the type.
fn analyzeScope(analysis: *Analysis, scope: ts.Node, container: ?Container) !void {
    const builder = analysis.builder;
    const source = analysis.source;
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
            try analysis.note("#if conditional compilation");
            switch (directive(node)) {
                .open => conditional_depth += 1,
                .close => conditional_depth -|= 1,
                .branch, .other => {},
            }
            continue;
        }
        if (conditional_depth > 0) {
            try analysis.note("declaration inside #if");
            if (container) |owner| try noteOtherMember(analysis, owner.slot, node);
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
            try analysis.note(unsupportedForm(node, container != null));
            if (container) |owner| try noteOtherMember(analysis, owner.slot, node);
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
        if (keys.get(item.key orelse item.name).? != 1) {
            if (container) |owner| (try analysis.member(owner.slot, item.name)).other += 1;
            continue;
        }
        const index = try addDefinition(builder, item, container, source);
        if (item.key == null) {
            const body = item.node.childByFieldName("body");
            try analysis.types.append(gpa, .{
                .name = item.name,
                .role = item.role,
                .access = access(item.node),
                .supertypes = child(item.node, "inheritance_specifier") != null,
                .attributed = hasAttribute(item.node),
                .body_macro = if (body) |members| child(members, "macro_invocation") != null else false,
                .member_macro = if (body) |members| membersCarryMacroCandidate(members, source) else false,
            });
            const slot = analysis.types.items.len - 1;
            // A generic parameter of the type is visible in its methods.
            if (child(item.node, "type_parameters")) |parameters| {
                var each = parameters.namedChildren();
                while (each.next()) |parameter| {
                    if (child(parameter, "type_identifier")) |name| (try analysis.member(slot, identifierText(name, source))).other += 1;
                }
            }
            if (body) |members| {
                try analyzeScope(analysis, members, .{ .name = item.name, .index = index, .slot = slot });
            }
            continue;
        }
        const is_static = isStatic(item.node, source);
        const attributed = hasAttribute(item.node);
        if (container) |owner| {
            const slot = try analysis.member(owner.slot, item.name);
            slot.methods += 1;
            slot.index = index;
            slot.is_static = is_static;
            slot.attributed = attributed;
        }
        if (item.node.childByFieldName("body") != null) {
            try analysis.callers.append(gpa, .{
                .index = index,
                .node = item.node,
                .owner = if (container) |owner| owner.slot else null,
                .is_static = is_static,
                .attributed = attributed,
            });
        }
    }
}

/// Counts the names an uncovered member declares against the covered type,
/// so a bare `m()` never resolves past a property, nested type, or withheld
/// callable of that name. A property wrapper also declares `_name` and `$name`.
fn noteOtherMember(analysis: *Analysis, slot: usize, node: ts.Node) !void {
    const source = analysis.source;
    if (isCallable(node)) {
        if (functionName(node)) |name| (try analysis.member(slot, identifierText(name, source))).other += 1;
        return;
    }
    if (kind(node, "class_declaration") or kind(node, "protocol_declaration") or
        kind(node, "typealias_declaration") or kind(node, "associatedtype_declaration"))
    {
        if (node.childByFieldName("name")) |name| (try analysis.member(slot, identifierText(name, source))).other += 1;
        return;
    }
    if (!kind(node, "property_declaration") and !kind(node, "enum_entry")) return;
    const wrapped = hasAttribute(node);
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(analysis.builder.gpa);
    try boundNames(analysis.builder.gpa, node, source, &names);
    for (names.items) |name| {
        (try analysis.member(slot, name)).other += 1;
        if (wrapped) {
            (try analysis.member(slot, try analysis.builder.print("_{s}", .{name}))).other += 1;
            (try analysis.member(slot, try analysis.builder.print("${s}", .{name}))).other += 1;
        }
    }
}

/// The names a property or enum case declaration introduces: every identifier
/// in its patterns, or the case names directly under an `enum_entry`. A
/// property's initializer is not a pattern, so its identifiers are not read.
fn boundNames(gpa: Allocator, node: ts.Node, source: []const u8, names: *std.ArrayList([]const u8)) !void {
    const case_names = kind(node, "enum_entry");
    var i: u32 = 0;
    while (node.childAt(i)) |item| : (i += 1) {
        if (case_names and kind(item, "simple_identifier")) try names.append(gpa, identifierText(item, source));
        if (!kind(item, "pattern")) continue;
        var stack: std.ArrayList(ts.Node) = .empty;
        defer stack.deinit(gpa);
        try stack.append(gpa, item);
        while (stack.pop()) |part| {
            if (kind(part, "simple_identifier")) try names.append(gpa, identifierText(part, source));
            try appendChildren(&stack, gpa, part);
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

/// One step of a call walk, carrying what the enclosing expressions decide for
/// every call below them.
const Frame = struct {
    node: ts.Node,
    /// Inside a `lambda_literal`, whose parameters, captures, or result
    /// builder may rebind the callee (ADR 018 condition 6).
    closure: bool = false,
    /// Inside a freestanding macro expansion, which may rewrite its arguments.
    macro: bool = false,
};

/// Records every call in a covered callable's body. Calls in nested `func`
/// declarations and closures belong to the covered callable; a nested type
/// opens a scope this slice does not model, so it is reported and not walked.
fn walkCalls(analysis: *Analysis, caller: Caller) !void {
    const gpa = analysis.builder.gpa;
    const body = caller.node.childByFieldName("body") orelse return;
    var locals: std.StringHashMapUnmanaged(void) = .empty;
    defer locals.deinit(gpa);
    try collectLocalBindings(analysis, caller.node, &locals);

    var stack: std.ArrayList(Frame) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, .{ .node = body });
    while (stack.pop()) |frame| {
        const node = frame.node;
        if (kind(node, "class_declaration") or kind(node, "protocol_declaration")) {
            try analysis.note("nested type in a function body");
            continue;
        }
        var inner = frame;
        if (kind(node, "lambda_literal")) inner.closure = true;
        if (kind(node, "macro_invocation")) {
            try recordMacro(analysis, caller, node);
            inner.macro = true;
        }
        if (kind(node, "call_expression")) try recordCall(analysis, caller, &locals, frame, node);
        var i = node.childCount();
        while (i > 0) {
            i -= 1;
            inner.node = node.childAt(i).?;
            try stack.append(gpa, inner);
        }
    }
}

/// Every name the calling callable binds anywhere in its parameters and body,
/// nested scopes included. Over-approximating can only leave a bare call
/// unresolved, never resolve one wrongly. The callable's own name is not a
/// binding: a bare call of it is a call of the member.
fn collectLocalBindings(analysis: *Analysis, caller: ts.Node, locals: *std.StringHashMapUnmanaged(void)) !void {
    const gpa = analysis.builder.gpa;
    const source = analysis.source;
    const Step = struct { node: ts.Node, pattern: bool = false, wrapped: bool = false };
    var stack: std.ArrayList(Step) = .empty;
    defer stack.deinit(gpa);
    var i: u32 = 0;
    while (caller.childAt(i)) |item| : (i += 1) try stack.append(gpa, .{ .node = item });

    while (stack.pop()) |step| {
        const node = step.node;
        var next = step;
        if (kind(node, "simple_identifier")) {
            if (step.pattern) {
                const name = identifierText(node, source);
                try locals.put(gpa, name, {});
                if (step.wrapped) {
                    try locals.put(gpa, try analysis.builder.print("_{s}", .{name}), {});
                    try locals.put(gpa, try analysis.builder.print("${s}", .{name}), {});
                }
            }
            continue;
        }
        if (kind(node, "pattern")) next.pattern = true;
        if (kind(node, "property_declaration")) next.wrapped = hasAttribute(node);
        // Parameters, closure parameters, and capture list entries write the
        // bound identifier as a direct child. So does every condition that
        // binds with `let` or `var` (`if`, `guard`, `while`, `case`), beside its
        // `value_binding_pattern`, whatever statement holds it.
        if (kind(node, "parameter") or kind(node, "lambda_parameter") or
            kind(node, "capture_list_item") or child(node, "value_binding_pattern") != null)
        {
            var j: u32 = 0;
            while (node.childAt(j)) |item| : (j += 1) {
                if (kind(item, "simple_identifier")) try locals.put(gpa, identifierText(item, source), {});
            }
        }
        // A generic parameter names a type, so `m()` may construct it.
        if (kind(node, "type_parameter")) {
            if (child(node, "type_identifier")) |name| try locals.put(gpa, identifierText(name, source), {});
        }
        // `catch` without a pattern binds `error`.
        if (kind(node, "catch_block")) try locals.put(gpa, "error", {});
        if (isCallable(node)) {
            if (functionName(node)) |name| try locals.put(gpa, identifierText(name, source), {});
        }
        if (kind(node, "class_declaration") or kind(node, "protocol_declaration") or
            kind(node, "typealias_declaration"))
        {
            if (node.childByFieldName("name")) |name| try locals.put(gpa, identifierText(name, source), {});
            continue;
        }
        var j = node.childCount();
        while (j > 0) {
            j -= 1;
            next.node = node.childAt(j).?;
            try stack.append(gpa, next);
        }
    }
}

const CalleeForm = enum { bare, self_member, type_member, receiver, implicit_member, computed };

const CallDecision = union(enum) {
    definition: u32,
    unresolved: []const u8,
};

fn recordCall(
    analysis: *Analysis,
    caller: Caller,
    locals: *const std.StringHashMapUnmanaged(void),
    frame: Frame,
    call: ts.Node,
) !void {
    const builder = analysis.builder;
    const source = analysis.source;
    const callee = call.namedChild(0) orelse return;
    // The callee as the source wrote it: the evidence for this claim, and the
    // thing the designator is read out of rather than the designator itself.
    const written = try builder.dupe(callee.text(source));
    if (written.len == 0) return;

    var name: []const u8 = "";
    var form: CalleeForm = .computed;
    if (kind(callee, "simple_identifier")) {
        name = identifierText(callee, source);
        form = .bare;
    } else if (kind(callee, "navigation_expression")) {
        if (callee.childByFieldName("suffix")) |suffix| {
            if (suffix.childByFieldName("suffix")) |member| {
                if (kind(member, "simple_identifier")) name = identifierText(member, source);
            }
        }
        form = .receiver;
        if (callee.childByFieldName("target")) |target| {
            if (kind(target, "self_expression")) form = .self_member;
            if (kind(target, "simple_identifier") and eql(u8, target.text(source), "Self")) form = .type_member;
        }
    } else if (kind(callee, "prefix_expression")) {
        const operation = callee.childByFieldName("operation");
        const target = callee.childByFieldName("target");
        if (operation != null and target != null and kind(operation.?, ".") and kind(target.?, "simple_identifier")) {
            name = identifierText(target.?, source);
            form = .implicit_member;
        }
    }
    if (name.len == 0 and form != .computed) form = .computed;

    const decision = decideCall(analysis, caller, locals, frame, form, name);
    // `receiver.m(...)` keeps the name it calls and no qualifier: nothing in one
    // unit establishes whether the receiver is a value, a type, or a module.
    try builder.addRelationship(.{
        .kind = .calls,
        .source = .{ .entity = caller.index },
        .target = switch (decision) {
            .definition => |index| .{ .local = index },
            .unresolved => .{ .designator = .{ .name = try builder.dupe(name) } },
        },
        .evidence = evidenceOf(builder.unit, call, written),
        .resolution = switch (decision) {
            .definition => .{ .fact = .{
                .method = "bare, `self.`, or `Self.` callee naming the one covered method of that name in the enclosing private or fileprivate class or struct, closed within this source unit (ADR 018 conditions 1-6)",
            } },
            .unresolved => |explanation| .{ .unresolved = .{
                .missing = .target_entity,
                .explanation = explanation,
            } },
        },
    });
}

/// A freestanding macro expansion is recorded as a call with no name: what it
/// expands to is decided by its implementation, which this slice does not run.
fn recordMacro(analysis: *Analysis, caller: Caller, macro: ts.Node) !void {
    const builder = analysis.builder;
    const end = if (child(macro, "simple_identifier")) |name| name.endByte() else macro.endByte();
    const written = try builder.dupe(analysis.source[macro.startByte()..end]);
    try builder.addRelationship(.{
        .kind = .calls,
        .source = .{ .entity = caller.index },
        .target = .{ .designator = .{ .name = "" } },
        .evidence = evidenceOf(builder.unit, macro, written),
        .resolution = .{ .unresolved = .{
            .missing = .target_entity,
            .explanation = "a freestanding macro expansion is decided by its macro implementation, which this slice does not evaluate",
        } },
    });
}

/// Decides a call under ADR 018 conditions 1-6. Every check that fails names
/// its own reason, so an unresolved call says why it is not a fact.
fn decideCall(
    analysis: *const Analysis,
    caller: Caller,
    locals: *const std.StringHashMapUnmanaged(void),
    frame: Frame,
    form: CalleeForm,
    name: []const u8,
) CallDecision {
    switch (form) {
        .bare, .self_member, .type_member => {},
        .receiver => return .{ .unresolved = "the callee is a member of a receiver expression; one source unit does not establish whether the receiver is a value, a type, or a module" },
        .implicit_member => return .{ .unresolved = "the callee is an implicit member expression, whose type comes from the call's context" },
        .computed => return .{ .unresolved = "the callee is not a name or a member access" },
    }
    if (frame.closure) return .{ .unresolved = "the call is inside a closure, whose parameters, captures, or result builder may rebind the callee" };
    if (frame.macro) return .{ .unresolved = "the call is an argument of a freestanding macro expansion, which may rewrite it" };
    const slot = caller.owner orelse return .{ .unresolved = switch (form) {
        .bare => "a bare callee in a top-level function may name a function declared or overloaded in another file of the module",
        else => "`self` and `Self` in a top-level function name no enclosing type",
    } };
    const owner = analysis.types.items[slot];
    if (eql(u8, owner.role, "enum")) return .{ .unresolved = "an enum may conform implicitly to Equatable and Hashable, whose extensions in another file can supply members" };
    if (eql(u8, owner.role, "actor")) return .{ .unresolved = "an actor conforms implicitly to Actor, whose extensions in another file can supply members" };
    if (!eql(u8, owner.access, "private") and !eql(u8, owner.access, "fileprivate")) {
        return .{ .unresolved = "the enclosing type is not private or fileprivate, so another file or module may extend it" };
    }
    if (owner.supertypes) return .{ .unresolved = "the enclosing type declares inheritance or protocol conformances, which can supply members" };
    if (owner.attributed) return .{ .unresolved = "the enclosing type carries an attribute, which may be a macro that adds members" };
    if (owner.body_macro) return .{ .unresolved = "the enclosing type's body contains a freestanding macro expansion, which may add members" };
    if (owner.member_macro) return .{ .unresolved = "a member of the enclosing type carries an attribute that may be an attached macro, which may add members of any name" };
    const unit = analysis.unit;
    if (unit.conditional) return .{ .unresolved = "the unit contains `#if` conditional compilation, which this slice does not evaluate" };
    if (unit.extended.contains(owner.name)) return .{ .unresolved = "the unit contains an `extension` naming the enclosing type" };
    if (unit.typealias and unit.extension) return .{ .unresolved = "the unit declares a `typealias` and an `extension`, and an extension of an alias extends the aliased type" };
    if (unit.top_level_macro) return .{ .unresolved = "the unit contains a top-level freestanding macro expansion, which may add declarations" };
    if (caller.attributed) return .{ .unresolved = "the calling method carries an attribute, which may be a body macro that replaces its body" };

    const target = owner.members.get(name) orelse
        return .{ .unresolved = "the enclosing type declares no member of this name; it may name a global or another module's declaration" };
    if (target.methods == 0) return .{ .unresolved = "the enclosing type's member of this name is not a covered method" };
    if (target.methods + target.other > 1) return .{ .unresolved = "the enclosing type declares more than one member of this name, or one this slice does not cover" };
    if (target.attributed) return .{ .unresolved = "the target method carries an attribute" };
    if (form == .self_member and caller.is_static) return .{ .unresolved = "`self.` inside a static method names the type, not an instance" };
    if (form == .type_member and !caller.is_static) return .{ .unresolved = "`Self.` inside an instance method is not covered" };
    if (caller.is_static != target.is_static) return .{ .unresolved = "the calling and the target method differ in static and instance context" };
    if (form == .bare and locals.contains(name)) return .{ .unresolved = "a parameter or local binding in the calling method has this name" };
    return .{ .definition = target.index };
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
    const unit: contract.SourceUnit = .{ .id = @fromBackingInt(@intCast(1)), .path = "Sample.swift", .language = .swift, .bytes = source };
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
    // Definitions come first; the calls of their bodies follow.
    try testing.expectEqual(expected.len + 1, batch.relationships.items.len);
    for (expected, batch.entities.items) |want, entity| {
        try testing.expectEqualStrings(want.name, entity.identity.name.?);
        try testing.expectEqualStrings(want.role, entity.identity.role);
        if (want.key) |key| {
            try testing.expectEqualStrings(key, entity.identity.signature.?);
        } else {
            try testing.expect(entity.identity.signature == null);
        }
    }
    for (batch.relationships.items[0..expected.len]) |link| try testing.expectEqual(model.RelationshipKind.defines, link.kind);
    try testing.expectEqual(model.RelationshipKind.calls, batch.relationships.items[expected.len].kind);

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
        "import", "extension", "property", "init", "subscript", "nested type", "enum case",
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

fn entityIndex(builder: contract.BatchBuilder, name: []const u8) ?u32 {
    for (builder.entities.items, 0..) |entity, index| {
        if (eql(u8, entity.identity.name.?, name)) return @intCast(index);
    }
    return null;
}

/// The call recorded from `caller` whose callee was written `written`.
fn callFrom(builder: contract.BatchBuilder, caller: []const u8, written: []const u8) ?contract.DraftRelationship {
    const index = entityIndex(builder, caller) orelse return null;
    for (builder.relationships.items) |relationship| {
        if (relationship.kind != .calls) continue;
        if (relationship.source != .entity or relationship.source.entity != index) continue;
        if (eql(u8, relationship.evidence.text, written)) return relationship;
    }
    return null;
}

fn expectFact(builder: contract.BatchBuilder, caller: []const u8, written: []const u8, target: []const u8) !void {
    const call = callFrom(builder, caller, written) orelse return error.CallNotRecorded;
    try testing.expect(call.resolution.isFact());
    try testing.expectEqual(entityIndex(builder, target).?, call.target.local);
}

fn expectUnresolved(builder: contract.BatchBuilder, caller: []const u8, written: []const u8, name: []const u8, reason: []const u8) !void {
    const call = callFrom(builder, caller, written) orelse return error.CallNotRecorded;
    try testing.expectEqual(model.ResolutionCategory.unresolved, call.resolution.category());
    try testing.expectEqualStrings(name, call.target.designator.name);
    try testing.expect(call.target.designator.qualifier == null);
    if (std.mem.indexOf(u8, call.resolution.unresolved.explanation, reason) == null) {
        std.debug.print("explanation: {s}\n", .{call.resolution.unresolved.explanation});
        return error.WrongReason;
    }
}

test "Swift calls inside a closed private class or struct are facts" {
    var batch = try testBatch(
        \\private struct Box {
        \\    func pick(_ n: Int) -> String { "m" }
        \\    func run() -> String { _ = self.pick(1); return pick(2) }
        \\    static func make() -> Int { 1 }
        \\    static func build() -> Int { _ = Self.make(); return make() }
        \\    func again() -> String { again() }
        \\}
        \\fileprivate class Shelf {
        \\    func put(x: Int) {}
        \\    class func shared() {}
        \\    func fill() { put(x: 1); self.put(x: 2) }
        \\    class func both() { shared(); Self.shared() }
        \\}
        \\
    );
    defer batch.deinit();
    try expectFact(batch, "run", "self.pick", "pick");
    try expectFact(batch, "run", "pick", "pick");
    try expectFact(batch, "build", "Self.make", "make");
    try expectFact(batch, "build", "make", "make");
    try expectFact(batch, "again", "again", "again");
    try expectFact(batch, "fill", "put", "put");
    try expectFact(batch, "fill", "self.put", "put");
    try expectFact(batch, "both", "shared", "shared");
    try expectFact(batch, "both", "Self.shared", "shared");
}

test "Swift calls stay unresolved outside a closed private class or struct" {
    const cases = [_]struct { source: []const u8, reason: []const u8 }{
        .{ .source = "private enum T { case a\n func m() -> Int { 1 }\n func run() -> Int { m() } }\n", .reason = "an enum may conform" },
        .{ .source = "private actor T { func m() -> Int { 1 }\n func run() -> Int { m() } }\n", .reason = "an actor conforms" },
        .{ .source = "struct T { func m() {}\n func run() { m() } }\n", .reason = "not private or fileprivate" },
        .{ .source = "public struct T { func m() {}\n func run() { m() } }\n", .reason = "not private or fileprivate" },
        .{ .source = "open class T { func m() {}\n func run() { m() } }\n", .reason = "not private or fileprivate" },
        .{ .source = "package class T { func m() {}\n func run() { m() } }\n", .reason = "not private or fileprivate" },
        .{ .source = "private struct T: P { func m() {}\n func run() { m() } }\n", .reason = "inheritance or protocol conformances" },
        .{ .source = "@Observable private class T { func m() {}\n func run() { m() } }\n", .reason = "carries an attribute, which may be a macro" },
        .{ .source = "#if DEBUG\n#endif\nprivate struct T { func m() {}\n func run() { m() } }\n", .reason = "`#if` conditional compilation" },
        .{ .source = "private struct T { func m() {}\n func run() { m() } }\nextension T {}\n", .reason = "an `extension` naming the enclosing type" },
        .{ .source = "private struct T { func m() {}\n func run() { m() } }\nprivate typealias B = T\nextension B { func m(_ s: String) {} }\n", .reason = "a `typealias` and an `extension`" },
        .{ .source = "typealias N = Int\nextension Int {}\nprivate struct T { func m() {}\n func run() { m() } }\n", .reason = "a `typealias` and an `extension`" },
        .{ .source = "#decl(1)\nprivate struct T { func m() {}\n func run() { m() } }\n", .reason = "top-level freestanding macro expansion" },
        .{ .source = "private struct T { func m(_ x: Int) {}\n func m(_ s: String) {}\n func run() { m() } }\n", .reason = "more than one member of this name" },
        .{ .source = "private struct T { func m() -> Int { 1 }\n func m() -> String { \"\" }\n func run() { m() } }\n", .reason = "more than one member of this name" },
        .{ .source = "private struct T { static func m() {}\n func m() {}\n func run() { m() } }\n", .reason = "more than one member of this name" },
        .{ .source = "private struct T { func m<A: P>(_ a: A) {}\n func m<A: Q>(_ a: A) {}\n func run() { m() } }\n", .reason = "not a covered method" },
        .{ .source = "private struct T { var m: () -> Int = { 1 }\n func run() { m() } }\n", .reason = "not a covered method" },
        .{ .source = "private struct T { var m = 0\n func m() {}\n func run() { m() } }\n", .reason = "more than one member of this name" },
        .{ .source = "private struct T { @W var x = 0\n func _x() {}\n func run() { _x() } }\n", .reason = "may be an attached macro" },
        .{ .source = "private struct T { func m() {}\n @Custom func other() {}\n func run() { m() } }\n", .reason = "may be an attached macro" },
        .{ .source = "private struct T { func m() {}\n @MainActor var y = 0\n func run() { m() } }\n", .reason = "may be an attached macro" },
        .{ .source = "private class T { func m() {}\n @Lib.Peer init() {}\n func run() { m() } }\n", .reason = "may be an attached macro" },
        .{ .source = "private struct T { func m() {}\n @Custom struct N {}\n func run() { m() } }\n", .reason = "may be an attached macro" },
        .{ .source = "private struct T { func m() {}\n @objc @discardableResult func other() -> Int { 1 }\n func run() { m() } }\n", .reason = "may be an attached macro" },
        .{ .source = "private struct T { struct m {}\n func run() { m() } }\n", .reason = "not a covered method" },
        .{ .source = "private struct T { func run() { m() } }\n", .reason = "declares no member of this name" },
        .{ .source = "private struct T<m> { func m() {}\n func run() { m() } }\n", .reason = "more than one member of this name" },
        .{ .source = "private struct T { @available(*, deprecated) func m() {}\n func run() { m() } }\n", .reason = "target method carries an attribute" },
        .{ .source = "private struct T { func m() {}\n @inlinable func run() { m() } }\n", .reason = "calling method carries an attribute" },
        .{ .source = "private struct T { static func m() {}\n func run() { m() } }\n", .reason = "differ in static and instance context" },
        .{ .source = "private struct T { func m() {}\n static func run() { m() } }\n", .reason = "differ in static and instance context" },
        .{ .source = "private struct T { static func m() {}\n static func run() { self.m() } }\n", .reason = "`self.` inside a static method" },
        .{ .source = "private struct T { func m() {}\n func run() { Self.m() } }\n", .reason = "`Self.` inside an instance method" },
        .{ .source = "private struct T { func m() {}\n func run() { [1].forEach { _ in m() } } }\n", .reason = "inside a closure" },
        .{ .source = "private struct T { func m() {}\n func run() { _ = { self.m() } } }\n", .reason = "inside a closure" },
        .{ .source = "private struct T { func m() -> Int { 1 }\n func run() { _ = #stringify(m()) } }\n", .reason = "argument of a freestanding macro expansion" },
    };
    for (cases) |case| {
        var batch = try testBatch(case.source);
        defer batch.deinit();
        const written = if (std.mem.indexOf(u8, case.source, "self.m()") != null)
            "self.m"
        else if (std.mem.indexOf(u8, case.source, "Self.m()") != null)
            "Self.m"
        else if (std.mem.indexOf(u8, case.source, "_x()") != null)
            "_x"
        else
            "m";
        expectUnresolved(batch, "run", written, if (eql(u8, written, "_x")) "_x" else "m", case.reason) catch |err| {
            std.debug.print("case: {s}\n", .{case.source});
            return err;
        };
    }

    var top = try testBatch("private func helper() {}\nfunc top() { helper() }\n");
    defer top.deinit();
    try expectUnresolved(top, "top", "helper", "helper", "top-level function");
}

test "Swift built-in attributes on other members keep a closed type's facts" {
    var batch = try testBatch(
        \\private struct T {
        \\    func m() {}
        \\    @discardableResult func other() -> Int { 1 }
        \\    @available(*, deprecated) var y = 0
        \\    @inlinable @usableFromInline func third() {}
        \\    func run() { m() }
        \\}
        \\
    );
    defer batch.deinit();
    try expectFact(batch, "run", "m", "m");
}

test "Swift bare calls a local binding shadows stay unresolved" {
    const bindings = [_][]const u8{
        "func run(m: Int) { m() }",
        "func run(label m: Int) { m() }",
        "func run() { let m = 1; m() }",
        "func run() { var (a, m) = (1, 2); m() }",
        "func run() { for m in xs {}; m() }",
        "func run() { if let m = opt {}; m() }",
        "func run() { guard let m = opt else { return }; m() }",
        "func run() { while let m = it.next() {}; m() }",
        "func run() { if case let m = v {}; m() }",
        "func run() { for case let m? in xs {}; m() }",
        "func run() { guard case .some(let m) = v else { return }; m() }",
        "func run() { if let a = x, let m = y {}; m() }",
        "func run() { if let m {}; m() }",
        "func run() { async let m = g(); m() }",
        "func run() { do { try f() } catch let m {}; m() }",
        "func run() { switch v { case .a(let m): break; default: break }; m() }",
        "func run() { func m() {}; m() }",
        "func run() { struct m {}; m() }",
        "func run() { typealias m = Int; m() }",
        "func run<m: P>() { m() }",
        "func run() { @W var x = 0; _m() }",
    };
    for (bindings) |binding| {
        const source = try std.fmt.allocPrint(testing.allocator, "private struct T {{\n func m() {{}}\n func _m() {{}}\n {s}\n}}\n", .{binding});
        defer testing.allocator.free(source);
        var batch = try testBatch(source);
        defer batch.deinit();
        const written = if (std.mem.indexOf(u8, binding, "_m()") != null) "_m" else "m";
        _ = std.mem.indexOf(u8, binding, "@W") orelse {
            expectUnresolved(batch, "run", written, written, "local binding") catch |err| {
                std.debug.print("binding: {s}\n", .{binding});
                return err;
            };
            continue;
        };
        // A property wrapper `x` binds `_x` and `$x`, not `_m`: the call stays a fact.
        try expectFact(batch, "run", "_m", "_m");
    }
    var catch_all = try testBatch("private struct T {\n func error() {}\n func run() { do { try f() } catch { error() } }\n}\n");
    defer catch_all.deinit();
    try expectUnresolved(catch_all, "run", "error", "error", "local binding");
}

test "Swift calls through receivers, implicit members, computed callees, and macros keep their designators" {
    var batch = try testBatch(
        \\private struct T {
        \\    func m() -> () -> Void { {} }
        \\    func run() {
        \\        obj.m()
        \\        a.b.c(1)
        \\        let _: T = .make()
        \\        m()()
        \\        _ = 1 + m()
        \\        #log("x")
        \\        struct Local { func q() { m() } }
        \\    }
        \\}
        \\
    );
    defer batch.deinit();
    try expectUnresolved(batch, "run", "obj.m", "m", "receiver expression");
    try expectUnresolved(batch, "run", "a.b.c", "c", "receiver expression");
    try expectUnresolved(batch, "run", ".make", "make", "implicit member expression");
    try expectUnresolved(batch, "run", "m()", "", "not a name or a member access");
    try expectFact(batch, "run", "m", "m");
    // The pinned grammar parses `1 + m()` as a call of `1 + m`, so the call is
    // unresolved as a computed callee and never becomes a fact.
    try expectUnresolved(batch, "run", "1 + m", "", "not a name or a member access");
    try expectUnresolved(batch, "run", "#log", "", "freestanding macro expansion is decided");
    try testing.expectEqual(@as(usize, 1), diagnosticCount(batch, .unsupported_construct, "nested type in a function body"));
    // `m()`, `m()()`, `1 + m()`, `obj.m()`, `a.b.c(1)`, `.make()`, and `#log`:
    // nothing from `Local`.
    var calls: usize = 0;
    for (batch.relationships.items) |relationship| {
        if (relationship.kind == .calls) calls += 1;
    }
    try testing.expectEqual(@as(usize, 7), calls);
}
