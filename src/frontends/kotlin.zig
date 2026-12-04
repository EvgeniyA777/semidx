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
    local: u32,
    unresolved: []const u8,
};

fn resolveCall(
    call: ts.Node,
    callee: Callee,
    member_context: bool,
    nested_callable: bool,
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
    return .{ .local = index };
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
    const Frame = struct { node: ts.Node, nested_callable: bool, call_fragment: bool = false };
    var stack: std.ArrayList(Frame) = .empty;
    defer stack.deinit(builder.gpa);
    try stack.append(builder.gpa, .{ .node = body, .nested_callable = false });
    while (stack.pop()) |frame| {
        const node = frame.node;
        if (isOpaqueBody(node)) {
            try unsupported.note(builder, node.kind());
            continue;
        }
        const nested_callable = frame.nested_callable or kind(node, "lambda_literal") or
            kind(node, "anonymous_function") or kind(node, "function_declaration");
        var call_fragment: ?ts.Node = null;
        if (kind(node, "call_expression") and !frame.call_fragment) {
            // The grammar can wrap `m(args)` in a second call for its trailing
            // lambda. A parenthesized or type-applied callee stays a distinct call.
            if (child(node, "annotated_lambda") != null and
                child(node, "value_arguments") == null and child(node, "type_arguments") == null)
            {
                if (firstNamed(node)) |callee| {
                    if (kind(callee, "call_expression") and child(callee, "value_arguments") != null and
                        child(callee, "annotated_lambda") == null) call_fragment = callee;
                }
            }
            const callee = Callee.of(call_fragment orelse node, source);
            const decision = resolveCall(node, callee, member_context, nested_callable, scope, unit, locals);
            var relationship: contract.DraftRelationship = .{
                .kind = .calls,
                .source = .{ .entity = from.index.? },
                .target = undefined,
                .evidence = evidenceOf(builder.unit, node, try builder.dupe(callee.written)),
                .resolution = undefined,
            };
            switch (decision) {
                .local => |target| {
                    relationship.target = .{ .local = target };
                    relationship.resolution = .{ .fact = .{ .method = "applicable zero-parameter member in the enclosing Kotlin type" } };
                },
                .unresolved => |reason| {
                    relationship.target = .{ .designator = .{ .name = try builder.dupe(callee.name) } };
                    relationship.resolution = .{ .unresolved = .{ .missing = .target_entity, .explanation = reason } };
                },
            }
            try builder.addRelationship(relationship);
        }
        var i = node.namedChildCount();
        while (i > 0) {
            i -= 1;
            const item = node.namedChild(i).?;
            try stack.append(builder.gpa, .{
                .node = item,
                .nested_callable = nested_callable,
                .call_fragment = if (call_fragment) |fragment| item.startByte() == fragment.startByte() else false,
            });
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
    for ([_][]const u8{ "class", "interface", "object", "private class", "private interface", "private object" }) |declaration| {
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
    var unresolved: usize = 0;
    for (batch.relationships.items) |claim| {
        if (claim.kind != .calls) continue;
        if (claim.resolution.isFact()) {
            facts += 1;
        } else {
            unresolved += 1;
            try testing.expectEqualStrings("m", claim.target.designator.name);
            try testing.expect(std.mem.indexOf(u8, claim.resolution.unresolved.explanation, "top-level function") != null);
        }
    }
    try testing.expectEqual(@as(usize, 1), facts);
    try testing.expectEqual(@as(usize, 1), unresolved);
    try testing.expectEqual(@as(usize, 1), diagnosticCount(batch, .unsupported_construct, "class_declaration"));
    try testing.expectEqual(@as(usize, 1), diagnosticCount(batch, .unsupported_construct, "object_literal"));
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
