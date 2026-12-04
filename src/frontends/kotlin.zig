//! Kotlin declarations and single-unit call evidence (ADR 017).

const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("semidx_core");
const ts = @import("semidx_tree_sitter");
const model = core.model;
const contract = core.contract;

pub const grammar: ts.Grammar = .kotlin;
/// Compiler release used to verify the frontend's resolution rules (ADR 017).
pub const pinned_kotlin_version = "2.4.21";

pub const capabilities: contract.Capabilities = .{
    .language = .kotlin,
    .producer = .{
        .name = "frontend.kotlin",
        .version = std.fmt.comptimePrint("plan-020+ts-abi{d}", .{ts.runtime_abi_version}),
    },
    .entity_roles = &.{ "class", "interface", "object", "function", "method" },
    .relationship_kinds = &.{ .defines, .calls },
    .coverage_note = "top-level classes, interfaces, objects and non-extension functions, " ++
        "and their direct non-extension methods; body calls resolve only to an applicable " ++
        "zero-parameter member in the same type and unit when receiver and name are established",
};

const eql = std.mem.eql;

fn kind(node: ts.Node, name: []const u8) bool {
    return eql(u8, node.kind(), name);
}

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
    return kind(node, "line_comment") or kind(node, "block_comment");
}

fn modifier(node: ts.Node, source: []const u8, modifier_kind: []const u8, value: []const u8) bool {
    const modifiers = child(node, "modifiers") orelse return false;
    var items = modifiers.namedChildren();
    while (items.next()) |item| {
        if (kind(item, modifier_kind) and eql(u8, item.text(source), value)) return true;
    }
    return false;
}

fn typeRole(node: ts.Node, source: []const u8) ?[]const u8 {
    if (kind(node, "object_declaration")) return "object";
    if (!kind(node, "class_declaration")) return null;
    if (modifier(node, source, "class_modifier", "enum") or
        modifier(node, source, "class_modifier", "annotation")) return null;
    return if (child(node, "interface") != null) "interface" else "class";
}

fn isExtension(node: ts.Node, name: ts.Node) bool {
    var i: u32 = 0;
    var after_fun = false;
    while (node.childAt(i)) |item| : (i += 1) {
        if (item.startByte() >= name.startByte()) break;
        if (after_fun and item.isNamed() and !kind(item, "type_parameters") and !isComment(item)) return true;
        if (kind(item, "fun")) after_fun = true;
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
fn appendType(out: *std.ArrayList(u8), gpa: Allocator, node: ts.Node, source: []const u8) !void {
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, node);
    var previous_word = false;
    while (stack.pop()) |item| {
        if (isComment(item)) continue;
        if (item.childCount() != 0) {
            try appendChildren(&stack, gpa, item);
            continue;
        }
        const spelling = item.text(source);
        if (spelling.len == 0) continue;
        if (previous_word and wordByte(spelling[0])) try out.append(gpa, ' ');
        try out.appendSlice(gpa, spelling);
        previous_word = wordByte(spelling[spelling.len - 1]);
    }
}

fn signature(builder: *contract.BatchBuilder, node: ts.Node, name: []const u8, source: []const u8) ![]const u8 {
    var types: std.ArrayList(u8) = .empty;
    defer types.deinit(builder.gpa);
    var first = true;
    var is_vararg = false;
    const parameters = child(node, "function_value_parameters").?;
    var items = parameters.namedChildren();
    while (items.next()) |item| {
        if (kind(item, "parameter_modifiers")) {
            var mods = item.namedChildren();
            while (mods.next()) |mod| {
                if (kind(mod, "parameter_modifier") and eql(u8, mod.text(source), "vararg")) is_vararg = true;
            }
        }
        if (!kind(item, "parameter")) continue;
        if (!first) try types.append(builder.gpa, ',');
        first = false;
        if (is_vararg) try types.appendSlice(builder.gpa, "vararg ");
        is_vararg = false;
        var parameter_children = item.namedChildren();
        while (parameter_children.next()) |part| {
            if (part.startByte() < child(item, ":").?.endByte() or isComment(part)) continue;
            try appendType(&types, builder.gpa, part, source);
            break;
        }
    }
    return builder.print("{s}({s})", .{ name, types.items });
}

const Container = struct {
    name: []const u8,
    index: u32,
    node: ts.Node,
};

const Callable = struct {
    node: ts.Node,
    name: []const u8,
    key: []const u8,
    index: ?u32 = null,
};

const Unsupported = struct {
    seen: std.StringHashMapUnmanaged(void) = .empty,

    fn note(self: *Unsupported, builder: *contract.BatchBuilder, form: []const u8) !void {
        const entry = try self.seen.getOrPut(builder.gpa, form);
        if (entry.found_existing) return;
        try builder.addDiagnostic(.unsupported_construct, try builder.print(
            "Kotlin construct outside the covered declaration slice: {s}",
            .{form},
        ));
    }
};

fn unsupportedForm(node: ts.Node, source: []const u8) []const u8 {
    if (kind(node, "function_declaration")) return "extension function";
    if (modifier(node, source, "class_modifier", "enum")) return "enum class";
    if (modifier(node, source, "class_modifier", "annotation")) return "annotation class";
    return node.kind();
}

pub fn analyze(builder: *contract.BatchBuilder, input: contract.FrontendInput, tree: ts.Tree) !void {
    const root = tree.root();
    if (root.hasError()) {
        try builder.addDiagnostic(.analysis_failed, "the Kotlin source unit does not parse cleanly");
        return;
    }
    const source = input.unit.bytes;
    const package = if (child(root, "package_header")) |header|
        if (child(header, "qualified_identifier")) |path| path.text(source) else null
    else
        null;

    var unsupported: Unsupported = .{};
    defer unsupported.seen.deinit(builder.gpa);
    var bindings = try UnitBindings.collect(builder.gpa, root, source);
    defer bindings.deinit(builder.gpa);
    if (bindings.unsupported_context) {
        try builder.addDiagnostic(.analysis_failed, "the pinned Kotlin parser does not support context clauses");
        return;
    }
    var type_counts: std.StringHashMapUnmanaged(usize) = .empty;
    defer type_counts.deinit(builder.gpa);
    var types = root.namedChildren();
    while (types.next()) |node| {
        if (typeRole(node, source) == null) continue;
        const name = identifierText(node.childByFieldName("name").?, source);
        const entry = try type_counts.getOrPut(builder.gpa, name);
        if (!entry.found_existing) entry.value_ptr.* = 0;
        entry.value_ptr.* += 1;
        if (entry.value_ptr.* == 2) try builder.addDiagnostic(.unsupported_construct, try builder.print(
            "Kotlin type name collision in file scope: {s}",
            .{name},
        ));
    }
    types = root.namedChildren();
    while (types.next()) |node| {
        const role = typeRole(node, source) orelse continue;
        const name = identifierText(node.childByFieldName("name").?, source);
        if (type_counts.get(name).? != 1) continue;
        const index = try addDefinition(builder, node, name, role, null, null, package, source);
        if (child(node, "primary_constructor") != null) try unsupported.note(builder, "primary_constructor");
        if (child(node, "class_body")) |body| {
            try analyzeScope(builder, body, .{ .name = name, .index = index, .node = node }, package, source, &unsupported, &bindings);
        }
    }
    try analyzeScope(builder, root, null, package, source, &unsupported, &bindings);
    if (builder.entities.items.len == 0) {
        try builder.addDiagnostic(.confirmed_absence, "the parsed unit declares no covered Kotlin definition");
    }
}

fn analyzeScope(
    builder: *contract.BatchBuilder,
    scope: ts.Node,
    container: ?Container,
    package: ?[]const u8,
    source: []const u8,
    unsupported: *Unsupported,
    bindings: *const UnitBindings,
) !void {
    var keys: std.StringHashMapUnmanaged(usize) = .empty;
    defer keys.deinit(builder.gpa);
    var callables: std.ArrayList(Callable) = .empty;
    defer callables.deinit(builder.gpa);

    var declarations = scope.namedChildren();
    while (declarations.next()) |node| {
        if (isComment(node)) continue;
        if (container == null and (kind(node, "package_header") or kind(node, "import") or
            typeRole(node, source) != null)) continue;
        if (kind(node, "function_declaration")) {
            if (node.childByFieldName("name")) |name_node| {
                if (!isExtension(node, name_node)) {
                    const name = identifierText(name_node, source);
                    const key = try signature(builder, node, name, source);
                    const entry = try keys.getOrPut(builder.gpa, key);
                    if (!entry.found_existing) entry.value_ptr.* = 0;
                    entry.value_ptr.* += 1;
                    if (entry.value_ptr.* == 2) try builder.addDiagnostic(.unsupported_construct, try builder.print(
                        "Kotlin callable signature collision in {s}: {s}",
                        .{ if (container) |owner| owner.name else "file scope", key },
                    ));
                    try callables.append(builder.gpa, .{ .node = node, .name = name, .key = key });
                    continue;
                }
            }
        }
        try unsupported.note(builder, unsupportedForm(node, source));
    }

    for (callables.items) |*callable| {
        if (keys.get(callable.key).? != 1) continue;
        callable.index = try addDefinition(builder, callable.node, callable.name, if (container == null) "function" else "method", callable.key, container, package, source);
    }
    var scope_calls: ScopeCalls = .{};
    defer scope_calls.deinit(builder.gpa);
    if (container) |owner| try scope_calls.collect(builder.gpa, owner.node, scope, callables.items, source);
    for (callables.items) |callable| {
        if (callable.index == null) continue;
        try recordCalls(builder, callable, container != null, &scope_calls, bindings, source, unsupported);
    }
}

fn addDefinition(
    builder: *contract.BatchBuilder,
    node: ts.Node,
    name: []const u8,
    role: []const u8,
    key: ?[]const u8,
    container: ?Container,
    package: ?[]const u8,
    source: []const u8,
) !u32 {
    var labels: [4]model.ExtensionLabel = undefined;
    labels[0] = .{ .key = "kotlin.construct", .value = if (key == null) role else "function" };
    var count: usize = 1;
    if (package) |path| {
        labels[count] = .{ .key = "kotlin.package", .value = path };
        count += 1;
    }
    const mods = child(node, "modifiers");
    const visibility = if (mods) |m| if (child(m, "visibility_modifier")) |v| v.text(source) else "public" else "public";
    labels[count] = .{ .key = "kotlin.visibility", .value = visibility };
    count += 1;
    if (key == null) {
        labels[count] = .{
            .key = "kotlin.supertypes",
            .value = if (child(node, "delegation_specifiers") == null) "none" else "declared",
        };
        count += 1;
    } else if (modifier(node, source, "function_modifier", "suspend")) {
        labels[count] = .{ .key = "kotlin.suspend", .value = "true" };
        count += 1;
    }
    const owned = try builder.dupe(name);
    const evidence = evidenceOf(builder.unit, node, owned);
    const resolution: model.Resolution = .{ .fact = .{ .method = "covered Kotlin declaration in this source unit" } };
    const index = try builder.addEntity(.{
        .kind = .definition,
        .identity = .{
            .scope = .{ .unit = builder.unit },
            .language = .kotlin,
            .role = role,
            .name = owned,
            .signature = key,
            .container_path = if (container) |owner| try builder.dupeSlice(&.{owner.name}) else &.{},
        },
        .evidence = evidence,
        .extension = .{ .namespace = "kotlin", .labels = try builder.labels(labels[0..count]) },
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

const NameSet = std.StringHashMapUnmanaged(void);

fn addNodeName(names: *NameSet, gpa: Allocator, node: ?ts.Node, source: []const u8) !void {
    if (node) |id| try names.put(gpa, identifierText(id, source), {});
}

fn addVariableNames(names: *NameSet, gpa: Allocator, declaration: ts.Node, source: []const u8) !void {
    if (child(declaration, "variable_declaration")) |variable| {
        try addNodeName(names, gpa, child(variable, "identifier"), source);
    }
    if (child(declaration, "multi_variable_declaration")) |destructuring| {
        var parts = destructuring.namedChildren();
        while (parts.next()) |part| {
            if (kind(part, "variable_declaration")) try addNodeName(names, gpa, child(part, "identifier"), source);
        }
    }
}

const UnitBindings = struct {
    imports: NameSet = .empty,
    declarations: NameSet = .empty,
    wildcard: bool = false,
    unsupported_context: bool = false,

    fn deinit(self: *UnitBindings, gpa: Allocator) void {
        self.imports.deinit(gpa);
        self.declarations.deinit(gpa);
    }

    fn collect(gpa: Allocator, root: ts.Node, source: []const u8) !UnitBindings {
        var result: UnitBindings = .{};
        errdefer result.deinit(gpa);
        var forms = root.namedChildren();
        while (forms.next()) |node| {
            if (kind(node, "import")) {
                if (child(node, "*") != null) {
                    result.wildcard = true;
                } else if (child(node, "identifier")) |alias| {
                    try addNodeName(&result.imports, gpa, alias, source);
                } else if (child(node, "qualified_identifier")) |path| {
                    var last: ?ts.Node = null;
                    var parts = path.namedChildren();
                    while (parts.next()) |part| {
                        if (kind(part, "identifier")) last = part;
                    }
                    try addNodeName(&result.imports, gpa, last, source);
                }
            } else if (kind(node, "property_declaration")) {
                try addVariableNames(&result.declarations, gpa, node, source);
            } else if (kind(node, "type_alias")) {
                try addNodeName(&result.declarations, gpa, node.childByFieldName("type"), source);
            } else if (kind(node, "call_expression")) {
                // The grammar can misparse legacy `context(Receiver)` at file
                // scope as a standalone expression. Kotlin permits no such
                // expression at file scope in a regular .kt unit.
                if (firstNamed(node)) |callee| {
                    if (kind(callee, "identifier") and eql(u8, callee.text(source), "context")) {
                        result.unsupported_context = true;
                    }
                }
            } else {
                try addNodeName(&result.declarations, gpa, node.childByFieldName("name"), source);
            }
        }
        return result;
    }
};

const Member = struct {
    count: usize = 0,
    index: ?u32 = null,
    ineligible: ?[]const u8 = null,
    may_have_contract: bool = false,
};

const ScopeCalls = struct {
    members: std.StringHashMapUnmanaged(Member) = .empty,
    properties: NameSet = .empty,
    blocked: ?[]const u8 = null,

    fn deinit(self: *ScopeCalls, gpa: Allocator) void {
        self.members.deinit(gpa);
        self.properties.deinit(gpa);
    }

    fn collect(
        self: *ScopeCalls,
        gpa: Allocator,
        owner: ts.Node,
        body: ts.Node,
        callables: []const Callable,
        source: []const u8,
    ) !void {
        if (child(owner, "delegation_specifiers") != null) self.blocked = "the enclosing Kotlin type declares supertypes";
        if (modifier(owner, source, "class_modifier", "data")) self.blocked = "the enclosing Kotlin type is data";
        if (child(owner, "primary_constructor")) |constructor| {
            if (child(constructor, "class_parameters")) |params| {
                var nodes = params.namedChildren();
                while (nodes.next()) |node| {
                    if (child(node, "val") != null or child(node, "var") != null) {
                        try addNodeName(&self.properties, gpa, child(node, "identifier"), source);
                    }
                }
            }
        }
        var members = body.namedChildren();
        while (members.next()) |node| {
            if (kind(node, "function_declaration")) {
                const id = node.childByFieldName("name") orelse continue;
                const entry = try self.members.getOrPut(gpa, identifierText(id, source));
                if (!entry.found_existing) entry.value_ptr.* = .{};
                entry.value_ptr.count += 1;
            } else if (kind(node, "property_declaration")) {
                try addVariableNames(&self.properties, gpa, node, source);
            } else if (kind(node, "companion_object")) {
                self.blocked = "the enclosing Kotlin type declares a companion object";
            } else if (kind(node, "class_declaration") or kind(node, "object_declaration")) {
                self.blocked = "the enclosing Kotlin type declares a nested type";
            }
        }
        for (callables) |callable| {
            const index = callable.index orelse continue;
            const entry = self.members.getPtr(callable.name).?;
            entry.index = index;
            entry.ineligible = memberIneligibility(callable.node, source);
            entry.may_have_contract = memberMayHaveContract(callable.node);
        }
    }
};

fn memberIneligibility(node: ts.Node, source: []const u8) ?[]const u8 {
    if (child(child(node, "function_value_parameters").?, "parameter") != null) return "the named Kotlin method declares value parameters";
    if (child(node, "type_parameters") != null) return "the named Kotlin method declares type parameters";
    if (child(node, "modifiers")) |mods| {
        if (child(mods, "annotation") != null) return "the named Kotlin method has an annotation";
    }
    if (modifier(node, source, "function_modifier", "suspend")) return "the named Kotlin method is suspend";
    return null;
}

/// Kotlin contracts must appear as the first statement of a function body and can
/// be enabled without an annotation via `-opt-in` or called through an aliased import.
fn memberMayHaveContract(node: ts.Node) bool {
    const body = child(node, "function_body") orelse return false;
    var first = firstNamed(body) orelse return false;
    if (kind(first, "block")) {
        first = firstNamed(first) orelse return false;
    }
    while (kind(first, "annotated_expression") or kind(first, "labeled_expression") or
        kind(first, "parenthesized_expression"))
    {
        var inner: ?ts.Node = null;
        var items = first.namedChildren();
        while (items.next()) |item| {
            if (isComment(item) or kind(item, "annotation") or kind(item, "label")) continue;
            inner = item;
            break;
        }
        first = inner orelse return false;
    }
    return kind(first, "call_expression");
}

fn firstNamed(node: ts.Node) ?ts.Node {
    var children = node.namedChildren();
    while (children.next()) |item| {
        if (!isComment(item)) return item;
    }
    return null;
}

fn isOpaqueBody(node: ts.Node) bool {
    return kind(node, "class_declaration") or kind(node, "object_declaration") or
        kind(node, "companion_object") or kind(node, "object_literal");
}

fn collectLocalBindings(gpa: Allocator, declaration: ts.Node, source: []const u8) !NameSet {
    var bindings: NameSet = .empty;
    errdefer bindings.deinit(gpa);
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    // Exclude the caller's name itself. It is a member, not a local binding.
    try appendChildren(&stack, gpa, declaration);
    while (stack.pop()) |node| {
        if (isOpaqueBody(node)) {
            try addNodeName(&bindings, gpa, node.childByFieldName("name"), source);
            continue;
        }
        if (kind(node, "variable_declaration") or kind(node, "parameter") or kind(node, "catch_block")) {
            try addNodeName(&bindings, gpa, child(node, "identifier"), source);
        } else if (kind(node, "function_declaration")) {
            try addNodeName(&bindings, gpa, node.childByFieldName("name"), source);
        } else if (kind(node, "type_alias")) {
            try addNodeName(&bindings, gpa, node.childByFieldName("type"), source);
        }
        try appendChildren(&stack, gpa, node);
    }
    return bindings;
}

const Callee = struct {
    shape: enum { bare, self, labeled_self, navigation, computed },
    name: []const u8 = "",
    written: []const u8,

    fn of(call: ts.Node, source: []const u8) Callee {
        const callee = firstNamed(call) orelse return .{ .shape = .computed, .written = call.text(source) };
        if (kind(callee, "identifier")) return .{ .shape = .bare, .name = identifierText(callee, source), .written = callee.text(source) };
        const computed: Callee = .{ .shape = .computed, .written = callee.text(source) };
        if (!kind(callee, "navigation_expression")) return computed;
        var parts = callee.namedChildren();
        const receiver = firstNamed(callee) orelse return computed;
        var last = receiver;
        while (parts.next()) |part| {
            if (!isComment(part)) last = part;
        }
        if (!kind(last, "identifier")) return computed;
        const name = identifierText(last, source);
        if (kind(receiver, "this_expression") and child(callee, ".") != null) {
            return .{ .shape = if (child(receiver, "this") != null) .self else .labeled_self, .name = name, .written = last.text(source) };
        }
        return .{ .shape = .navigation, .name = name, .written = last.text(source) };
    }
};

const CallDecision = union(enum) {
    local: struct { index: u32, may_have_contract: bool },
    unresolved: []const u8,
};

fn resolveCall(
    call: ts.Node,
    callee: Callee,
    member_context: bool,
    nested_callable: bool,
    this_unrefined: bool,
    scope: *const ScopeCalls,
    unit: *const UnitBindings,
    locals: NameSet,
) CallDecision {
    switch (callee.shape) {
        .navigation => return .{ .unresolved = "Kotlin navigation or safe call has an unestablished receiver" },
        .computed => return .{ .unresolved = "Kotlin call has a computed callee" },
        .labeled_self => return .{ .unresolved = "Kotlin call uses a labeled this receiver" },
        .bare, .self => {},
    }
    if (nested_callable) return .{ .unresolved = "Kotlin call is inside a lambda, anonymous function, or local function declaration" };
    if (!member_context) return .{ .unresolved = "Kotlin call in a top-level function has no established member receiver" };
    if (child(call, "type_arguments") != null) return .{ .unresolved = "Kotlin call passes explicit type arguments" };
    if (child(call, "annotated_lambda") != null) return .{ .unresolved = "Kotlin call passes a trailing lambda" };
    if (child(call, "value_arguments")) |args| {
        if (child(args, "value_argument") != null) return .{ .unresolved = "Kotlin call passes value arguments whose types are unverified" };
    }
    if (scope.blocked) |reason| return .{ .unresolved = reason };
    if (scope.properties.contains(callee.name)) return .{ .unresolved = "a Kotlin property competes for this member name" };
    if (callee.shape == .bare) {
        if (locals.contains(callee.name)) return .{ .unresolved = "a local Kotlin binding competes for this name" };
        if (unit.wildcard) return .{ .unresolved = "a Kotlin wildcard import may introduce this name" };
        if (unit.imports.contains(callee.name)) return .{ .unresolved = "a Kotlin explicit or aliased import introduces this name" };
        if (unit.declarations.contains(callee.name)) return .{ .unresolved = "a top-level Kotlin declaration competes for this name" };
    }
    const member = scope.members.get(callee.name) orelse return .{ .unresolved = "no Kotlin method of this name is established in the enclosing type" };
    if (member.count != 1) return .{ .unresolved = "the enclosing Kotlin type declares multiple functions with this name" };
    const index = member.index orelse return .{ .unresolved = "the named Kotlin method is outside the covered declaration slice" };
    if (member.ineligible) |reason| return .{ .unresolved = reason };
    if (!this_unrefined) return .{ .unresolved = "the Kotlin receiver this may be refined before this call" };
    return .{ .local = .{ .index = index, .may_have_contract = member.may_have_contract } };
}

const SafeLocals = struct {
    counts: std.StringHashMapUnmanaged(usize) = .empty,
    history: std.ArrayList([]const u8) = .empty,

    fn deinit(self: *SafeLocals, gpa: Allocator) void {
        self.counts.deinit(gpa);
        self.history.deinit(gpa);
    }

    fn push(self: *SafeLocals, gpa: Allocator, name: []const u8) !void {
        const entry = try self.counts.getOrPut(gpa, name);
        if (!entry.found_existing) entry.value_ptr.* = 0;
        entry.value_ptr.* += 1;
        try self.history.append(gpa, name);
    }

    fn popTo(self: *SafeLocals, saved_len: usize) void {
        while (self.history.items.len > saved_len) {
            const name = self.history.pop().?;
            const count = self.counts.getPtr(name).?;
            count.* -= 1;
            if (count.* == 0) _ = self.counts.remove(name);
        }
    }

    fn contains(self: *const SafeLocals, name: []const u8) bool {
        return self.counts.contains(name);
    }
};

fn trailingLambdaFragment(node: ts.Node) ?ts.Node {
    // The grammar can wrap `m(args)` in a second call for its trailing
    // lambda. A parenthesized or type-applied callee stays a distinct call.
    if (child(node, "annotated_lambda") != null and
        child(node, "value_arguments") == null and child(node, "type_arguments") == null)
    {
        if (firstNamed(node)) |callee| {
            if (kind(callee, "call_expression") and child(callee, "value_arguments") != null and
                child(callee, "annotated_lambda") == null) return callee;
        }
    }
    return null;
}

fn emitCall(
    builder: *contract.BatchBuilder,
    from_index: u32,
    node: ts.Node,
    callee: Callee,
    decision: CallDecision,
) !void {
    var relationship: contract.DraftRelationship = .{
        .kind = .calls,
        .source = .{ .entity = from_index },
        .target = undefined,
        .evidence = evidenceOf(builder.unit, node, try builder.dupe(callee.written)),
        .resolution = undefined,
    };
    switch (decision) {
        .local => |target| {
            relationship.target = .{ .local = target.index };
            relationship.resolution = .{ .fact = .{ .method = "applicable zero-parameter member in the enclosing Kotlin type" } };
        },
        .unresolved => |reason| {
            relationship.target = .{ .designator = .{ .name = try builder.dupe(callee.name) } };
            relationship.resolution = .{ .unresolved = .{ .missing = .target_entity, .explanation = reason } };
        },
    }
    try builder.addRelationship(relationship);
}

fn recordCalls(
    builder: *contract.BatchBuilder,
    from: Callable,
    member_context: bool,
    scope: *const ScopeCalls,
    unit: *const UnitBindings,
    source: []const u8,
    unsupported: *Unsupported,
) !void {
    const body = child(from.node, "function_body") orelse return;
    var locals = if (member_context) try collectLocalBindings(builder.gpa, from.node, source) else NameSet.empty;
    defer locals.deinit(builder.gpa);
    var safe_locals: SafeLocals = .{};
    defer safe_locals.deinit(builder.gpa);
    if (member_context) {
        if (child(from.node, "function_value_parameters")) |params| {
            var items = params.namedChildren();
            while (items.next()) |item| {
                if (kind(item, "parameter")) {
                    if (child(item, "identifier")) |id| {
                        try safe_locals.push(builder.gpa, identifierText(id, source));
                    }
                }
            }
        }
    }
    const BranchState = struct { entry_unrefined: bool, joined_unrefined: bool };
    const Step = union(enum) {
        visit: struct { node: ts.Node, nested_callable: bool, in_annotation: bool = false, call_fragment: bool = false },
        taint: void,
        add_local: []const u8,
        pop_locals: usize,
        if_after_cond: struct { then_node: ?ts.Node, else_node: ?ts.Node },
        branch_next: ts.Node,
        branch_end: void,
        when_start: void,
        when_entry: ts.Node,
        when_after_conds: ?ts.Node,
        when_after_body: void,
        when_end: void,
    };
    var stack: std.ArrayList(Step) = .empty;
    defer stack.deinit(builder.gpa);
    var branch_stack: std.ArrayList(BranchState) = .empty;
    defer branch_stack.deinit(builder.gpa);

    var this_unrefined = member_context;
    try stack.append(builder.gpa, .{ .visit = .{ .node = body, .nested_callable = false } });
    while (stack.pop()) |step| {
        switch (step) {
            .taint => {
                this_unrefined = false;
                continue;
            },
            .add_local => |name| {
                try safe_locals.push(builder.gpa, name);
                continue;
            },
            .pop_locals => |saved_len| {
                safe_locals.popTo(saved_len);
                continue;
            },
            .if_after_cond => |branches| {
                const cond_state = this_unrefined;
                try branch_stack.append(builder.gpa, .{ .entry_unrefined = cond_state, .joined_unrefined = cond_state });
                try stack.append(builder.gpa, .branch_end);
                if (branches.then_node != null and branches.else_node != null) {
                    try stack.append(builder.gpa, .{ .branch_next = branches.else_node.? });
                    try stack.append(builder.gpa, .{ .visit = .{ .node = branches.then_node.?, .nested_callable = false } });
                } else if (branches.then_node) |then_node| {
                    try stack.append(builder.gpa, .{ .visit = .{ .node = then_node, .nested_callable = false } });
                } else if (branches.else_node) |else_node| {
                    try stack.append(builder.gpa, .{ .visit = .{ .node = else_node, .nested_callable = false } });
                }
                continue;
            },
            .branch_next => |next_node| {
                const top = &branch_stack.items[branch_stack.items.len - 1];
                top.joined_unrefined = top.joined_unrefined and this_unrefined;
                this_unrefined = top.entry_unrefined;
                try stack.append(builder.gpa, .{ .visit = .{ .node = next_node, .nested_callable = false } });
                continue;
            },
            .branch_end => {
                const top = branch_stack.pop().?;
                this_unrefined = top.joined_unrefined and this_unrefined;
                continue;
            },
            .when_start => {
                try branch_stack.append(builder.gpa, .{ .entry_unrefined = this_unrefined, .joined_unrefined = true });
                continue;
            },
            .when_entry => |entry| {
                const top = branch_stack.items[branch_stack.items.len - 1];
                this_unrefined = top.entry_unrefined;
                const arrow = child(entry, "->");
                var body_node: ?ts.Node = null;
                if (arrow) |tok| {
                    var i = entry.namedChildCount();
                    while (i > 0) {
                        i -= 1;
                        const item = entry.namedChild(i).?;
                        if (isComment(item)) continue;
                        if (item.startByte() >= tok.endByte()) {
                            body_node = item;
                            break;
                        }
                    }
                }
                try stack.append(builder.gpa, .{ .when_after_conds = body_node });
                if (arrow) |tok| {
                    var i = entry.namedChildCount();
                    while (i > 0) {
                        i -= 1;
                        const item = entry.namedChild(i).?;
                        if (isComment(item) or item.startByte() >= tok.startByte()) continue;
                        try stack.append(builder.gpa, .{ .visit = .{ .node = item, .nested_callable = false } });
                    }
                }
                continue;
            },
            .when_after_conds => |body_node| {
                branch_stack.items[branch_stack.items.len - 1].entry_unrefined = this_unrefined;
                if (body_node) |target| {
                    try stack.append(builder.gpa, .when_after_body);
                    try stack.append(builder.gpa, .{ .visit = .{ .node = target, .nested_callable = false } });
                }
                continue;
            },
            .when_after_body => {
                const top = &branch_stack.items[branch_stack.items.len - 1];
                top.joined_unrefined = top.joined_unrefined and this_unrefined;
                continue;
            },
            .when_end => {
                const top = branch_stack.pop().?;
                this_unrefined = top.entry_unrefined and top.joined_unrefined;
                continue;
            },
            .visit => |frame| {
                const node = frame.node;
                if (isComment(node)) continue;
                if (isOpaqueBody(node)) {
                    try unsupported.note(builder, node.kind());
                    if (!frame.nested_callable and !frame.in_annotation and kind(node, "object_literal")) this_unrefined = false;
                    continue;
                }
                if (frame.in_annotation) {
                    // Annotation arguments are compile-time metadata: record any
                    // parsed calls as unresolved without mutating `this_unrefined`.
                    var call_fragment: ?ts.Node = null;
                    if (kind(node, "call_expression") and !frame.call_fragment) {
                        call_fragment = trailingLambdaFragment(node);
                        const callee = Callee.of(call_fragment orelse node, source);
                        const decision = resolveCall(node, callee, member_context, frame.nested_callable, false, scope, unit, locals);
                        try emitCall(builder, from.index.?, node, callee, decision);
                    }
                    var i = node.namedChildCount();
                    while (i > 0) {
                        i -= 1;
                        const item = node.namedChild(i).?;
                        try stack.append(builder.gpa, .{ .visit = .{
                            .node = item,
                            .nested_callable = frame.nested_callable,
                            .in_annotation = true,
                            .call_fragment = if (call_fragment) |fragment| item.startByte() == fragment.startByte() else false,
                        } });
                    }
                    continue;
                }
                if (frame.nested_callable or kind(node, "lambda_literal") or
                    kind(node, "anonymous_function") or kind(node, "function_declaration"))
                {
                    var call_fragment: ?ts.Node = null;
                    if (kind(node, "call_expression") and !frame.call_fragment) {
                        call_fragment = trailingLambdaFragment(node);
                        const callee = Callee.of(call_fragment orelse node, source);
                        const decision = resolveCall(node, callee, member_context, true, false, scope, unit, locals);
                        try emitCall(builder, from.index.?, node, callee, decision);
                    }
                    var i = node.namedChildCount();
                    while (i > 0) {
                        i -= 1;
                        const item = node.namedChild(i).?;
                        try stack.append(builder.gpa, .{ .visit = .{
                            .node = item,
                            .nested_callable = true,
                            .call_fragment = if (call_fragment) |fragment| item.startByte() == fragment.startByte() else false,
                        } });
                    }
                    continue;
                }

                // Covered method body (`nested_callable == false`): preserve
                // `this_unrefined` only across constructs proven unable to refine `this`.
                if (kind(node, "call_expression")) {
                    if (!frame.call_fragment) {
                        const call_fragment = trailingLambdaFragment(node);
                        const callee = Callee.of(call_fragment orelse node, source);
                        const decision = resolveCall(node, callee, member_context, false, this_unrefined, scope, unit, locals);
                        try emitCall(builder, from.index.?, node, callee, decision);
                        switch (decision) {
                            .local => |target| {
                                if (target.may_have_contract) this_unrefined = false;
                                continue;
                            },
                            .unresolved => {
                                if (callee.shape == .bare or callee.shape == .self) {
                                    this_unrefined = false;
                                    var i = node.namedChildCount();
                                    while (i > 0) {
                                        i -= 1;
                                        const item = node.namedChild(i).?;
                                        try stack.append(builder.gpa, .{ .visit = .{
                                            .node = item,
                                            .nested_callable = false,
                                            .call_fragment = if (call_fragment) |fragment| item.startByte() == fragment.startByte() else false,
                                        } });
                                    }
                                    continue;
                                }
                                // Computed, navigation, or labeled-this callee executes before the
                                // call's arguments and before the call itself can refine `this`.
                                const first = firstNamed(node);
                                var i = node.namedChildCount();
                                while (i > 0) {
                                    i -= 1;
                                    const item = node.namedChild(i).?;
                                    if (first) |head| {
                                        if (item.startByte() == head.startByte()) continue;
                                    }
                                    try stack.append(builder.gpa, .{ .visit = .{ .node = item, .nested_callable = false } });
                                }
                                try stack.append(builder.gpa, .taint);
                                if (first) |head| {
                                    try stack.append(builder.gpa, .{ .visit = .{
                                        .node = head,
                                        .nested_callable = false,
                                        .call_fragment = if (call_fragment) |fragment| head.startByte() == fragment.startByte() else false,
                                    } });
                                }
                                continue;
                            },
                        }
                    } else {
                        const first = firstNamed(node);
                        var i = node.namedChildCount();
                        while (i > 0) {
                            i -= 1;
                            const item = node.namedChild(i).?;
                            if (first) |head| {
                                if (item.startByte() == head.startByte()) continue;
                            }
                            try stack.append(builder.gpa, .{ .visit = .{ .node = item, .nested_callable = false } });
                        }
                        try stack.append(builder.gpa, .taint);
                        if (first) |head| {
                            try stack.append(builder.gpa, .{ .visit = .{ .node = head, .nested_callable = false } });
                        }
                        continue;
                    }
                }

                if (kind(node, "number_literal") or kind(node, "float_literal") or
                    kind(node, "character_literal") or kind(node, "escape_sequence"))
                {
                    continue;
                }

                if (kind(node, "type_alias")) {
                    var i = node.namedChildCount();
                    while (i > 0) {
                        i -= 1;
                        try stack.append(builder.gpa, .{ .visit = .{ .node = node.namedChild(i).?, .nested_callable = false, .in_annotation = true } });
                    }
                    continue;
                }

                if (kind(node, "annotated_expression")) {
                    var i = node.namedChildCount();
                    while (i > 0) {
                        i -= 1;
                        const item = node.namedChild(i).?;
                        try stack.append(builder.gpa, .{ .visit = .{
                            .node = item,
                            .nested_callable = false,
                            .in_annotation = kind(item, "annotation"),
                        } });
                    }
                    continue;
                }

                if (kind(node, "string_content")) {
                    // The pinned grammar can split `$ident` interpolations into
                    // `string_content("$")` + `string_content("ident")`, which may
                    // invoke an external extension property getter with a contract.
                    if (std.mem.indexOfScalar(u8, node.text(source), '$') != null) {
                        this_unrefined = false;
                    }
                    continue;
                }

                if (kind(node, "identifier")) {
                    const written = node.text(source);
                    if (eql(u8, written, "true") or eql(u8, written, "false") or eql(u8, written, "null")) continue;
                    if (safe_locals.contains(identifierText(node, source))) continue;
                    this_unrefined = false;
                    continue;
                }

                if (kind(node, "this_expression")) {
                    this_unrefined = false;
                    continue;
                }

                if (kind(node, "block")) {
                    try stack.append(builder.gpa, .{ .pop_locals = safe_locals.history.items.len });
                    var i = node.namedChildCount();
                    while (i > 0) {
                        i -= 1;
                        try stack.append(builder.gpa, .{ .visit = .{ .node = node.namedChild(i).?, .nested_callable = false } });
                    }
                    continue;
                }

                if (kind(node, "function_body") or kind(node, "parenthesized_expression") or
                    kind(node, "throw_expression") or kind(node, "string_literal") or
                    kind(node, "multiline_string_literal") or kind(node, "interpolation") or
                    kind(node, "range_expression") or kind(node, "try_expression") or
                    kind(node, "finally_block"))
                {
                    var i = node.namedChildCount();
                    while (i > 0) {
                        i -= 1;
                        try stack.append(builder.gpa, .{ .visit = .{ .node = node.namedChild(i).?, .nested_callable = false } });
                    }
                    continue;
                }

                if (kind(node, "return_expression")) {
                    const label = node.childByFieldName("label");
                    var i = node.namedChildCount();
                    while (i > 0) {
                        i -= 1;
                        const item = node.namedChild(i).?;
                        if (label) |lbl| {
                            if (item.startByte() == lbl.startByte()) continue;
                        }
                        try stack.append(builder.gpa, .{ .visit = .{ .node = item, .nested_callable = false } });
                    }
                    continue;
                }

                if (kind(node, "labeled_expression")) {
                    var i = node.namedChildCount();
                    while (i > 0) {
                        i -= 1;
                        const item = node.namedChild(i).?;
                        if (kind(item, "label")) continue;
                        try stack.append(builder.gpa, .{ .visit = .{ .node = item, .nested_callable = false } });
                    }
                    continue;
                }

                if (kind(node, "catch_block")) {
                    try stack.append(builder.gpa, .{ .pop_locals = safe_locals.history.items.len });
                    const blk = child(node, "block");
                    if (blk) |block_node| {
                        try stack.append(builder.gpa, .{ .visit = .{ .node = block_node, .nested_callable = false } });
                    }
                    if (child(node, "identifier")) |id| {
                        try stack.append(builder.gpa, .{ .add_local = identifierText(id, source) });
                    }
                    var i = node.namedChildCount();
                    while (i > 0) {
                        i -= 1;
                        const item = node.namedChild(i).?;
                        if (blk) |block_node| {
                            if (item.startByte() >= block_node.startByte()) continue;
                        }
                        try stack.append(builder.gpa, .{ .visit = .{ .node = item, .nested_callable = false, .in_annotation = true } });
                    }
                    continue;
                }

                if (kind(node, "property_declaration")) {
                    const is_plain = child(node, "property_delegate") == null and
                        child(node, "getter") == null and child(node, "setter") == null and
                        child(node, "multi_variable_declaration") == null;
                    if (is_plain) {
                        if (child(node, "variable_declaration")) |vd| {
                            if (child(vd, "identifier")) |id| {
                                try stack.append(builder.gpa, .{ .add_local = identifierText(id, source) });
                            }
                        }
                        const eq = child(node, "=");
                        if (eq) |eq_tok| {
                            var i = node.namedChildCount();
                            while (i > 0) {
                                i -= 1;
                                const item = node.namedChild(i).?;
                                if (item.startByte() >= eq_tok.endByte()) {
                                    try stack.append(builder.gpa, .{ .visit = .{ .node = item, .nested_callable = false } });
                                }
                            }
                        }
                        var i = node.namedChildCount();
                        while (i > 0) {
                            i -= 1;
                            const item = node.namedChild(i).?;
                            if (eq) |eq_tok| {
                                if (item.startByte() >= eq_tok.startByte()) continue;
                            }
                            try stack.append(builder.gpa, .{ .visit = .{ .node = item, .nested_callable = false, .in_annotation = true } });
                        }
                        continue;
                    }
                    this_unrefined = false;
                    var i = node.namedChildCount();
                    while (i > 0) {
                        i -= 1;
                        try stack.append(builder.gpa, .{ .visit = .{ .node = node.namedChild(i).?, .nested_callable = false } });
                    }
                    continue;
                }

                if (kind(node, "assignment")) {
                    const op = node.childByFieldName("operator");
                    const left = node.childByFieldName("left");
                    const right = node.childByFieldName("right");
                    if (op != null and eql(u8, op.?.text(source), "=") and
                        left != null and kind(left.?, "identifier") and
                        safe_locals.contains(identifierText(left.?, source)))
                    {
                        if (right) |rhs| {
                            try stack.append(builder.gpa, .{ .visit = .{ .node = rhs, .nested_callable = false } });
                        }
                        continue;
                    }
                    try stack.append(builder.gpa, .taint);
                    if (right) |rhs| try stack.append(builder.gpa, .{ .visit = .{ .node = rhs, .nested_callable = false } });
                    if (left) |lhs| try stack.append(builder.gpa, .{ .visit = .{ .node = lhs, .nested_callable = false } });
                    continue;
                }

                if (kind(node, "binary_expression")) {
                    if (node.childByFieldName("right")) |rhs| {
                        try stack.append(builder.gpa, .{ .visit = .{ .node = rhs, .nested_callable = false } });
                    }
                    if (node.childByFieldName("left")) |lhs| {
                        try stack.append(builder.gpa, .{ .visit = .{ .node = lhs, .nested_callable = false } });
                    }
                    continue;
                }

                if (kind(node, "unary_expression")) {
                    const op = node.childByFieldName("operator");
                    const safe_op = if (op) |tok| blk: {
                        const text = tok.text(source);
                        break :blk eql(u8, text, "+") or eql(u8, text, "-") or eql(u8, text, "!") or eql(u8, text, "!!");
                    } else false;
                    if (!safe_op) try stack.append(builder.gpa, .taint);
                    if (node.childByFieldName("argument")) |arg| {
                        try stack.append(builder.gpa, .{ .visit = .{ .node = arg, .nested_callable = false } });
                    }
                    continue;
                }

                if (kind(node, "navigation_expression")) {
                    const receiver = firstNamed(node);
                    var i = node.namedChildCount();
                    while (i > 0) {
                        i -= 1;
                        const item = node.namedChild(i).?;
                        if (receiver) |head| {
                            if (item.startByte() == head.startByte()) continue;
                        }
                        if (kind(item, "identifier")) continue;
                        try stack.append(builder.gpa, .{ .visit = .{ .node = item, .nested_callable = false } });
                    }
                    try stack.append(builder.gpa, .taint);
                    if (receiver) |head| {
                        try stack.append(builder.gpa, .{ .visit = .{ .node = head, .nested_callable = false } });
                    }
                    continue;
                }

                if (kind(node, "if_expression")) {
                    const cond = node.childByFieldName("condition") orelse {
                        this_unrefined = false;
                        continue;
                    };
                    const else_tok = child(node, "else");
                    var then_node: ?ts.Node = null;
                    var else_node: ?ts.Node = null;
                    var items = node.namedChildren();
                    while (items.next()) |item| {
                        if (isComment(item) or item.startByte() <= cond.endByte()) continue;
                        if (else_tok) |tok| {
                            if (item.startByte() < tok.startByte()) {
                                if (then_node == null) then_node = item;
                            } else if (item.startByte() >= tok.endByte()) {
                                if (else_node == null) else_node = item;
                            }
                        } else if (then_node == null) {
                            then_node = item;
                        }
                    }
                    try stack.append(builder.gpa, .{ .if_after_cond = .{ .then_node = then_node, .else_node = else_node } });
                    try stack.append(builder.gpa, .{ .visit = .{ .node = cond, .nested_callable = false } });
                    continue;
                }

                if (kind(node, "when_expression")) {
                    try stack.append(builder.gpa, .{ .pop_locals = safe_locals.history.items.len });
                    try stack.append(builder.gpa, .when_end);
                    var i = node.namedChildCount();
                    while (i > 0) {
                        i -= 1;
                        const item = node.namedChild(i).?;
                        if (kind(item, "when_entry")) {
                            try stack.append(builder.gpa, .{ .when_entry = item });
                        }
                    }
                    try stack.append(builder.gpa, .when_start);
                    if (child(node, "when_subject")) |subject| {
                        if (child(subject, "=")) |eq| {
                            if (child(subject, "variable_declaration")) |vd| {
                                if (child(vd, "identifier")) |id| {
                                    try stack.append(builder.gpa, .{ .add_local = identifierText(id, source) });
                                }
                            }
                            var j = subject.namedChildCount();
                            while (j > 0) {
                                j -= 1;
                                const item = subject.namedChild(j).?;
                                if (item.startByte() >= eq.endByte()) {
                                    try stack.append(builder.gpa, .{ .visit = .{ .node = item, .nested_callable = false } });
                                }
                            }
                            j = subject.namedChildCount();
                            while (j > 0) {
                                j -= 1;
                                const item = subject.namedChild(j).?;
                                if (item.startByte() >= eq.startByte()) continue;
                                try stack.append(builder.gpa, .{ .visit = .{ .node = item, .nested_callable = false, .in_annotation = true } });
                            }
                        } else {
                            var j = subject.namedChildCount();
                            while (j > 0) {
                                j -= 1;
                                const item = subject.namedChild(j).?;
                                try stack.append(builder.gpa, .{ .visit = .{
                                    .node = item,
                                    .nested_callable = false,
                                    .in_annotation = kind(item, "annotation"),
                                } });
                            }
                        }
                    }
                    continue;
                }

                // Any remaining construct (`is_expression`, `as_expression`, `in_expression`,
                // `infix_expression`, `type_test`, loops, indexing, etc.) is not proven to
                // leave `this` unrefined.
                this_unrefined = false;
                var i = node.namedChildCount();
                while (i > 0) {
                    i -= 1;
                    try stack.append(builder.gpa, .{ .visit = .{ .node = node.namedChild(i).?, .nested_callable = false } });
                }
            },
        }
    }
}

const testing = std.testing;

fn testBatch(source: []const u8) !contract.BatchBuilder {
    var parser = try ts.Parser.init(.kotlin);
    defer parser.deinit();
    var tree = try parser.parse(source, null);
    defer tree.deinit();
    const unit: contract.SourceUnit = .{ .id = @enumFromInt(1), .path = "Sample.kt", .language = .kotlin, .bytes = source };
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

test "Kotlin records definitions, vararg overloads, labels, and direct containment" {
    var batch = try testBatch(
        \\package p.demo
        \\private class C: Parent() {
        \\    companion object {}
        \\    val property = 1
        \\    suspend fun f(x: List< String? > = emptyList()) = x
        \\    fun f(x: Int) = x
        \\    fun f(vararg x: Int) = x
        \\    fun String.extension() {}
        \\}
        \\interface I {}
        \\object O {}
        \\fun top() {}
        \\enum class E { A }
        \\annotation class A
        \\
    );
    defer batch.deinit();
    try testing.expectEqual(@as(usize, 7), batch.entities.items.len);
    try testing.expectEqual(@as(usize, 7), batch.relationships.items.len);
    const class = batch.entities.items[0];
    try testing.expectEqualStrings("C", class.identity.name.?);
    try testing.expectEqualStrings("class", class.identity.role);
    try testing.expectEqualStrings("private", class.extension.get("kotlin.visibility").?);
    try testing.expectEqualStrings("declared", class.extension.get("kotlin.supertypes").?);
    try testing.expectEqualStrings("p.demo", class.extension.get("kotlin.package").?);
    try testing.expectEqualStrings("f(List<String?>)", batch.entities.items[1].identity.signature.?);
    try testing.expectEqualStrings("true", batch.entities.items[1].extension.get("kotlin.suspend").?);
    try testing.expectEqualStrings("f(Int)", batch.entities.items[2].identity.signature.?);
    try testing.expectEqualStrings("f(vararg Int)", batch.entities.items[3].identity.signature.?);
    for (batch.entities.items[1..4], batch.relationships.items[1..4]) |method, link| {
        try testing.expectEqualStrings("method", method.identity.role);
        try testing.expectEqualStrings("C", method.identity.container_path[0]);
        try testing.expectEqual(model.RelationshipKind.defines, link.kind);
        try testing.expectEqual(@as(u32, 0), link.source.entity);
    }
    try testing.expectEqualStrings("interface", batch.entities.items[4].identity.role);
    try testing.expectEqualStrings("object", batch.entities.items[5].identity.role);
    try testing.expectEqualStrings("function", batch.entities.items[6].identity.role);
    for ([_][]const u8{ "enum class", "annotation class", "companion_object", "extension function", "property_declaration" }) |form| {
        try testing.expectEqual(@as(usize, 1), diagnosticCount(batch, .unsupported_construct, form));
    }
}

test "Kotlin detects signature collisions and distinguishes parse failure from absence" {
    var duplicate = try testBatch("fun f(x: List<Int>) = x\nfun f(y: List< /* gap */ Int >) = y\n");
    defer duplicate.deinit();
    try testing.expectEqual(@as(usize, 0), duplicate.entities.items.len);
    try testing.expectEqual(@as(usize, 1), diagnosticCount(duplicate, .unsupported_construct, "collision"));

    var empty = try testBatch("// no declarations\n");
    defer empty.deinit();
    try testing.expectEqual(@as(usize, 1), diagnosticCount(empty, .confirmed_absence, ""));

    var broken = try testBatch("class Broken { fun m(\n");
    defer broken.deinit();
    try testing.expectEqual(@as(usize, 1), diagnosticCount(broken, .analysis_failed, ""));
    try testing.expectEqual(@as(usize, 0), diagnosticCount(broken, .confirmed_absence, ""));
}

test "Kotlin resolves bare and explicit-this calls across covered owner roles and visibility" {
    for ([_][]const u8{
        "class",
        "open class",
        "abstract class",
        "sealed class",
        "interface",
        "object",
        "private class",
        "private open class",
        "private interface",
        "private object",
    }) |declaration| {
        const source = try std.fmt.allocPrint(testing.allocator, "{s} T {{\n fun m() = 1\n fun run() = m() + this.m(/* trivia */)\n}}\n", .{declaration});
        defer testing.allocator.free(source);
        var batch = try testBatch(source);
        defer batch.deinit();
        try testing.expectEqual(@as(usize, 0), batch.diagnostics.items.len);
        const calls = batch.relationships.items[3..];
        try testing.expectEqual(@as(usize, 2), calls.len);
        for (calls) |call| {
            try testing.expectEqual(model.RelationshipKind.calls, call.kind);
            try testing.expect(call.resolution.isFact());
            try testing.expectEqual(@as(u32, 1), call.target.local);
            try testing.expectEqual(@as(u32, 2), call.source.entity);
        }
    }

    var control_flow = try testBatch(
        \\class SafeControls {
        \\    fun m() = 1
        \\    fun viaIf(flag: Boolean): Int {
        \\        if (flag) {
        \\            return m()
        \\        }
        \\        return this.m()
        \\    }
        \\    fun viaLocals(a: Int, b: Int): Int {
        \\        val x = a + b
        \\        val y = m()
        \\        return x + y + this.m()
        \\    }
        \\    fun viaWhen(n: Int): Int = when (n) {
        \\        1 -> m()
        \\        2 -> this.m()
        \\        else -> 0
        \\    }
        \\    fun viaTemplate(): String = "${m()}|${this.m()}"
        \\}
        \\
    );
    defer control_flow.deinit();
    var call_facts: usize = 0;
    var call_unresolved: usize = 0;
    for (control_flow.relationships.items) |claim| {
        if (claim.kind != .calls) continue;
        if (claim.resolution.isFact()) call_facts += 1 else call_unresolved += 1;
    }
    try testing.expectEqual(@as(usize, 8), call_facts);
    try testing.expectEqual(@as(usize, 0), call_unresolved);
}

test "Kotlin call evidence preserves reasons and designators for ineligible forms" {
    const cases = [_]struct {
        preamble: []const u8 = "",
        owner: []const u8 = "class T",
        members: []const u8 = "fun m() = 0",
        run: []const u8,
        reason: []const u8,
        name: []const u8 = "m",
        count: usize = 1,
        facts: usize = 0,
    }{
        .{ .owner = "private class T", .members = "fun m(x: Int) = x", .run = "fun run() = this.m(\"x\")", .reason = "passes value arguments" },
        .{ .run = "fun run(x: IntArray) = this.m(n = 1) + this.m(*x)", .reason = "passes value arguments", .count = 2 },
        .{ .run = "fun run() = this.m<String>()", .reason = "explicit type arguments" },
        .{ .run = "fun run() = this.m {}", .reason = "trailing lambda" },
        .{ .members = "fun m(n: Int = 1) = n", .run = "fun run() = this.m()", .reason = "declares value parameters" },
        .{ .members = "fun m(vararg n: Int) = n.size", .run = "fun run() = this.m()", .reason = "declares value parameters" },
        .{ .members = "fun <X> m() = 0", .run = "fun run() = this.m()", .reason = "declares type parameters" },
        .{ .members = "@Deprecated(\"x\", level = DeprecationLevel.HIDDEN) fun m() = 0", .run = "fun run() = this.m()", .reason = "has an annotation" },
        .{ .preamble = "import kotlin.Deprecated as D", .members = "@D(\"x\") fun m() = 0", .run = "fun run() = this.m()", .reason = "has an annotation" },
        .{ .members = "suspend fun m() = 0", .run = "fun run() = this.m()", .reason = "method is suspend" },
        .{ .owner = "class T: I", .run = "fun run() = this.m()", .reason = "declares supertypes" },
        .{ .owner = "data class T(val x: Int)", .run = "fun run() = this.m()", .reason = "type is data" },
        .{ .members = "fun m() = 0\ncompanion object {}", .run = "fun run() = this.m()", .reason = "declares a companion" },
        .{ .members = "fun m() = 0\nclass N {}", .run = "fun run() = this.m()", .reason = "declares a nested type" },
        .{ .members = "fun m() = 0\nfun m(n: Int) = n\nfun m(k: Int) = k", .run = "fun run() = this.m()", .reason = "multiple functions" },
        .{ .members = "fun m() = 0\nfun String.m() = length", .run = "fun run() = this.m()", .reason = "multiple functions" },
        .{ .members = "fun String.m() = length", .run = "fun run() = this.m()", .reason = "outside the covered" },
        .{ .members = "fun m() = 0\nval m = { 1 }", .run = "fun run() = this.m()", .reason = "property competes" },
        .{ .owner = "class T(val m: () -> Int)", .run = "fun run() = this.m()", .reason = "property competes" },
        .{ .run = "fun run(m: () -> Int) = m()", .reason = "local Kotlin binding" },
        .{ .run = "fun run() { val `m` = { 1 }; m() }", .reason = "local Kotlin binding" },
        .{ .run = "fun run() { fun m() = 1; m() }", .reason = "local Kotlin binding" },
        .{ .run = "fun run() { class m; m() }", .reason = "local Kotlin binding" },
        .{ .run = "fun run() { val (a, m) = pair; m() }", .reason = "local Kotlin binding" },
        .{ .run = "fun run() { for (m in funcs) { m() } }", .reason = "local Kotlin binding" },
        .{ .run = "fun run() { try {} catch (m: E) { m() } }", .reason = "local Kotlin binding" },
        .{ .run = "fun run() = when (val m = fn) { else -> m() }", .reason = "local Kotlin binding" },
        .{ .preamble = "import a.b.*", .run = "fun run() = m()", .reason = "wildcard import" },
        .{ .preamble = "import a.b.m", .run = "fun run() = m()", .reason = "explicit or aliased import" },
        .{ .preamble = "import a.b.x as m", .run = "fun run() = m()", .reason = "explicit or aliased import" },
        .{ .preamble = "val m = { 1 }", .run = "fun run() = m()", .reason = "top-level Kotlin declaration" },
        .{ .run = "fun run() = this@T.m()", .reason = "labeled this" },
        .{ .run = "fun run(a: Any?) = a?.m()", .reason = "unestablished receiver" },
        .{ .run = "fun run(a: Any) = a.m()", .reason = "unestablished receiver" },
        .{ .run = "fun run() = arr[0]()", .reason = "computed callee", .name = "" },
        .{ .run = "fun run() = m()()", .reason = "computed callee", .name = "", .facts = 1 },
        .{ .run = "fun run() = apply { m(); this.m() }", .reason = "inside a lambda", .count = 2 },
        .{ .run = "fun run() { val f = fun() = m() }", .reason = "inside a lambda" },
        .{ .run = "fun run() { fun helper() = m() }", .reason = "inside a lambda" },
        .{ .run = "fun run(o: Other) { fun Other.helper() = this.m() + m(); o.helper() }", .reason = "inside a lambda", .count = 2 },
        .{ .run = "fun run(o: Other) { fun Other.helper(x: String = this.m() + m()) = x; o.helper() }", .reason = "inside a lambda", .count = 2 },
    };
    for (cases) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "{s}\n{s} {{\n{s}\n{s}\n}}\n", .{ case.preamble, case.owner, case.members, case.run });
        defer testing.allocator.free(source);
        var batch = try testBatch(source);
        defer batch.deinit();
        var found: usize = 0;
        var facts: usize = 0;
        for (batch.relationships.items) |claim| {
            if (claim.kind != .calls) continue;
            if (claim.resolution.isFact()) facts += 1;
            if (claim.resolution != .unresolved) continue;
            if (!eql(u8, claim.target.designator.name, case.name)) continue;
            try testing.expectEqual(@as(?[]const u8, null), claim.target.designator.qualifier);
            if (std.mem.indexOf(u8, claim.resolution.unresolved.explanation, case.reason) != null) found += 1;
        }
        if (found != case.count) std.debug.print("Kotlin case {s}: expected {d} claims for {s}, found {d}\n", .{ case.run, case.count, case.reason, found });
        try testing.expectEqual(case.count, found);
        try testing.expectEqual(case.facts, facts);
    }
}

test "Kotlin keeps a trailing lambda and its arguments in a single call occurrence" {
    for ([_][]const u8{ "m() {}", "this.m() {}", "m(1) {}" }) |expression| {
        const source = try std.fmt.allocPrint(testing.allocator, "class T {{\n fun m() = 1\n fun run() = {s}\n}}\n", .{expression});
        defer testing.allocator.free(source);
        var batch = try testBatch(source);
        defer batch.deinit();
        const calls = batch.relationships.items[3..];
        try testing.expectEqual(@as(usize, 1), calls.len);
        try testing.expectEqual(model.RelationshipKind.calls, calls[0].kind);
        try testing.expectEqual(.unresolved, std.meta.activeTag(calls[0].resolution));
        try testing.expectEqualStrings("m", calls[0].target.designator.name);
        try testing.expect(std.mem.indexOf(u8, calls[0].resolution.unresolved.explanation, "trailing lambda") != null);
    }
}

test "Kotlin never walks local class or object bodies and does not resolve top-level calls" {
    var batch = try testBatch(
        \\fun top() = m()
        \\class T {
        \\    fun m() = 0
        \\    fun run() {
        \\        class Local {
        \\            fun go() = ignoredClass()
        \\        }
        \\        this.m()
        \\        val o = object: I {
        \\            fun go() = ignoredObject()
        \\        }
        \\        this.m()
        \\    }
        \\}
        \\
    );
    defer batch.deinit();
    var facts: usize = 0;
    var top_unresolved: usize = 0;
    var refined_unresolved: usize = 0;
    for (batch.relationships.items) |claim| {
        if (claim.kind != .calls) continue;
        if (claim.resolution.isFact()) {
            facts += 1;
        } else {
            try testing.expectEqualStrings("m", claim.target.designator.name);
            const reason = claim.resolution.unresolved.explanation;
            if (std.mem.indexOf(u8, reason, "top-level function") != null) {
                top_unresolved += 1;
            } else if (std.mem.indexOf(u8, reason, "receiver this may be refined") != null) {
                refined_unresolved += 1;
            } else {
                return error.UnexpectedUnresolvedReason;
            }
        }
    }
    try testing.expectEqual(@as(usize, 1), facts);
    try testing.expectEqual(@as(usize, 1), top_unresolved);
    try testing.expectEqual(@as(usize, 1), refined_unresolved);
    try testing.expectEqual(@as(usize, 1), diagnosticCount(batch, .unsupported_construct, "class_declaration"));
    try testing.expectEqual(@as(usize, 1), diagnosticCount(batch, .unsupported_construct, "object_literal"));
}

test "Kotlin keeps calls unresolved when receiver this may be refined before the call" {
    const cases = [_]struct {
        owner: []const u8 = "class T",
        members: []const u8 = "private fun m(): Any = 1",
        run: []const u8,
        refined: usize = 1,
        facts: usize = 0,
    }{
        // Open class smart cast
        .{ .owner = "open class T", .run = "fun run() = if (this is Sub) m() else \"n/a\"" },
        .{ .owner = "open class T", .run = "fun run() = if (this is Sub) this.m() else \"n/a\"" },
        .{ .owner = "sealed class T", .run = "fun run() = when (this) { is Sub -> m(); else -> 0 }" },
        // External function contract (open class, final class, object)
        .{ .owner = "open class T", .run = "fun run() = if (isSub()) m() else \"n/a\"" },
        .{ .owner = "open class T", .run = "fun run() = if (this.isSub()) this.m() else \"n/a\"" },
        .{ .owner = "class T", .run = "fun run() = if (isI()) m() else \"n/a\"" },
        .{ .owner = "class T", .run = "fun run() = if (this.isI()) this.m() else \"n/a\"" },
        .{ .owner = "class T", .run = "fun run(): Any { ensureI(); return m() }" },
        .{ .owner = "class T", .members = "fun m(): Int = 1", .run = "fun run() = ensureI() + m()" },
        .{ .owner = "class T", .run = "fun run(): Any { assertParam(this); return m() }" },
        .{ .owner = "class T", .run = "fun run(): Any { this checkInfix 1; return m() }" },
        .{ .owner = "object T", .run = "fun run() = if (isI()) m() else \"n/a\"" },
        .{ .owner = "object T", .run = "fun run() = if (this.isI()) this.m() else \"n/a\"" },
        // Final class and object explicit cast (`this as I`)
        .{ .owner = "class T", .run = "fun run(): Any { this as I; return m() }" },
        .{ .owner = "class T", .run = "fun run(): Any { this as I; return this.m() }" },
        .{ .owner = "object T", .run = "fun run(): Any { this as I; return m() }" },
        .{ .owner = "object T", .run = "fun run(): Any { this as I; return this.m() }" },
        // External property getter contracts and lexical scope order
        .{ .owner = "class T", .run = "fun run(): Any = if (propContract) m() else 0" },
        .{ .owner = "class T", .run = "fun run(): Any { val x = propUncond; return m() }" },
        .{ .owner = "class T", .run = "fun run(): String = \"$propUncond${m()}\"" },
        .{ .owner = "class T", .run = "fun run(): Any { val a = propUncond; val propUncond = 1; return m() }" },
        // Operator contracts, equality smart casts, aliases, and local boolean propagation
        .{ .owner = "class T", .run = "fun run(): Any = if (!this) m() else 0" },
        .{ .owner = "class T", .run = "fun run(): Any { this(); return m() }" },
        .{ .owner = "class T", .run = "fun run(): Any = if (1 in this) m() else 0" },
        .{ .owner = "class T", .run = "fun run(i: I): Any = if (this == i) m() else 0" },
        .{ .owner = "open class T", .run = "fun run(s: Sub): Any = if (this === s) m() else 0" },
        .{ .owner = "class T", .run = "fun run(i: I): Any = when (this) { i -> m(); else -> 0 }" },
        .{ .owner = "class T", .run = "fun run(): Any { val s = this; s as I; return m() }" },
        .{ .owner = "class T", .run = "fun run(): Any { val flag = (this as? I) != null; return if (flag) m() else 0 }" },
        // Member contract under -opt-in: first call is a fact, second call after it is unresolved
        .{
            .owner = "open class T",
            .members = "fun m(): Int { contract { returns() implies (this@T is Sub) }; return 1 }",
            .run = "fun run(): Int = m() + this.m()",
            .refined = 1,
            .facts = 1,
        },
        // Order sensitivity and branch isolation
        .{ .owner = "class T", .members = "fun m() = 1\nfun pick(n: Int) = n", .run = "fun run() = this.pick(\"x\") + m()", .refined = 1, .facts = 0 },
        .{ .owner = "class T", .members = "fun m() = 1\nfun pick(n: Int) = n", .run = "fun run() = m() + this.m() + this.pick(\"x\")", .refined = 0, .facts = 2 },
        .{ .owner = "class T", .members = "fun m() = 1", .run = "fun run(flag: Boolean): Int { if (flag) { this as I; return m() } else { return this.m() } }", .refined = 1, .facts = 1 },
        .{ .owner = "class T", .members = "fun m() = 1", .run = "fun run(flag: Boolean): Int { if (flag) { this as I }; return m() }", .refined = 1, .facts = 0 },
    };
    for (cases) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "{s} {{\n{s}\n{s}\n}}\n", .{ case.owner, case.members, case.run });
        defer testing.allocator.free(source);
        var batch = try testBatch(source);
        defer batch.deinit();
        var refined: usize = 0;
        var facts: usize = 0;
        for (batch.relationships.items) |claim| {
            if (claim.kind != .calls) continue;
            if (claim.resolution.isFact()) {
                facts += 1;
            } else if (eql(u8, claim.target.designator.name, "m") and
                std.mem.indexOf(u8, claim.resolution.unresolved.explanation, "receiver this may be refined") != null)
            {
                refined += 1;
            }
        }
        if (refined != case.refined or facts != case.facts) {
            std.debug.print("Kotlin this-refinement case {s}: expected refined={d} facts={d}, got refined={d} facts={d}\n", .{
                case.run, case.refined, case.facts, refined, facts,
            });
        }
        try testing.expectEqual(case.refined, refined);
        try testing.expectEqual(case.facts, facts);
    }
}

test "Kotlin preserves unresolved calls in local declaration annotations without tainting this" {
    const cases = [_]struct {
        run: []const u8,
        unresolved_name: []const u8 = "arrayOf",
        unresolved_count: usize = 1,
        facts: usize = 1,
    }{
        .{ .run = "fun run(): Int { @Marker(arrayOf(\"x\")) val x = 1; return x + m() }" },
        .{ .run = "fun run(): Int = when (@Marker(arrayOf(\"x\")) val x = 1) { 1 -> x + m(); else -> 0 }" },
        .{ .run = "fun run(): Int = try { m() } catch (@Marker(arrayOf(\"x\")) e: RuntimeException) { this.m() }", .facts = 2 },
        .{ .run = "fun run(): Int { @Marker(arrayOf(\"x\")) val x: @TypeMarker(arrayOf(\"y\")) Int = 1; return x + m() }", .unresolved_count = 2 },
        .{ .run = "fun run(): Int = @Marker(arrayOf(\"x\")) m()" },
        // A call inside an annotation never becomes a runtime fact even if named `m`,
        // and does not prevent the following body call from resolving.
        .{ .run = "fun run(): Int { @Marker(m()) val x = 1; return x + this.m() }", .unresolved_name = "m" },
    };
    for (cases) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "class T {{\n fun m() = 1\n {s}\n}}\n", .{case.run});
        defer testing.allocator.free(source);
        var batch = try testBatch(source);
        defer batch.deinit();
        var unresolved: usize = 0;
        var facts: usize = 0;
        for (batch.relationships.items) |claim| {
            if (claim.kind != .calls) continue;
            if (claim.resolution.isFact()) {
                facts += 1;
            } else if (eql(u8, claim.target.designator.name, case.unresolved_name)) {
                unresolved += 1;
            }
        }
        try testing.expectEqual(case.unresolved_count, unresolved);
        try testing.expectEqual(case.facts, facts);
    }
}

test "the pinned Kotlin parser fails closed on modern and legacy context declarations" {
    for ([_][]const u8{
        "class T {\n context(a: Other)\n fun m() = 0\n fun run() = this.m()\n}\n",
        "class T {\n fun m() = 0\n context(a: Other)\n fun run() = this.m()\n}\n",
        "context(Other)\nclass T {\n fun m() = 0\n fun run() = m()\n}\n",
    }) |source| {
        var batch = try testBatch(source);
        defer batch.deinit();
        try testing.expectEqual(@as(usize, 1), diagnosticCount(batch, .analysis_failed, ""));
        try testing.expectEqual(@as(usize, 0), batch.relationships.items.len);
    }
}

test "Kotlin withholds colliding type identities and their method scopes" {
    var batch = try testBatch(
        \\class T {
        \\    fun m() = 1
        \\    fun run() = m()
        \\}
        \\class `T` {
        \\    fun m() = 2
        \\    fun run() = this.m()
        \\}
        \\fun remaining() = 3
        \\
    );
    defer batch.deinit();
    try testing.expectEqual(@as(usize, 1), batch.entities.items.len);
    try testing.expectEqualStrings("remaining", batch.entities.items[0].identity.name.?);
    try testing.expectEqual(@as(usize, 1), batch.relationships.items.len);
    try testing.expectEqual(@as(usize, 1), diagnosticCount(batch, .unsupported_construct, "type name collision"));
}
