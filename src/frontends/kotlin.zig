//! Kotlin declarations and single-unit call evidence (ADR 017).

const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("semidx_core");
const ts = @import("semidx_tree_sitter");
const model = core.model;
const contract = core.contract;
const kotlin_scope = @import("kotlin_scope.zig");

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
    .relationship_kinds = &.{ .defines, .references, .calls },
    .coverage_note = "top-level classes, interfaces, objects and non-extension functions, " ++
        "and their direct non-extension methods; body calls resolve only to an applicable " ++
        "zero-parameter member in the same type and unit when receiver and name are established; " ++
        "inside an explicit closed JVM root, simple written signature types resolve to " ++
        "top-level classifiers of the root (ADR 023 rule 1), and a bare zero-argument call " ++
        "in a top-level function resolves to the one eligible zero-parameter top-level " ++
        "function its explicit import or package selects (ADR 023 rule 2), and a zero-argument " ++
        "`r.m()` on an unrefined parameter of such a function with a simple non-null type resolves " ++
        "to the one eligible zero-parameter member of the ordinary final class that type " ++
        "selects (ADR 023 rule 3)",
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
    return signatureKey(builder.gpa, builder.arena.allocator(), node, name, source);
}

/// The normalized signature `name(T1,T2)` that `analyzeScope` compares to
/// detect a collision, allocated with `result`; `gpa` holds the scratch.
fn signatureKey(gpa: Allocator, result: Allocator, node: ts.Node, name: []const u8, source: []const u8) ![]const u8 {
    var types: std.ArrayList(u8) = .empty;
    defer types.deinit(gpa);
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
        if (!first) try types.append(gpa, ',');
        first = false;
        if (is_vararg) try types.appendSlice(gpa, "vararg ");
        is_vararg = false;
        var parameter_children = item.namedChildren();
        while (parameter_children.next()) |part| {
            if (part.startByte() < child(item, ":").?.endByte() or isComment(part)) continue;
            try appendType(&types, gpa, part, source);
            break;
        }
    }
    return std.fmt.allocPrint(result, "{s}({s})", .{ name, types.items });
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

fn canonicalPackageName(gpa: Allocator, root: ts.Node, source: []const u8) Allocator.Error!struct { ok: bool, name: []u8 } {
    const header = child(root, "package_header") orelse return .{ .ok = true, .name = try gpa.dupe(u8, "") };
    const path = child(header, "qualified_identifier") orelse return .{ .ok = false, .name = &.{} };
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);
    var parts = path.namedChildren();
    while (parts.next()) |part| {
        if (isComment(part)) continue;
        if (kind(part, "identifier")) {
            if (buf.items.len > 0) try buf.append(gpa, '.');
            try buf.appendSlice(gpa, identifierText(part, source));
        }
    }
    if (buf.items.len == 0) return .{ .ok = false, .name = &.{} };
    return .{ .ok = true, .name = try buf.toOwnedSlice(gpa) };
}

fn hasModifierWord(node: ts.Node, source: []const u8, word: []const u8) bool {
    const modifiers = child(node, "modifiers") orelse return false;
    var items = modifiers.namedChildren();
    while (items.next()) |item| {
        if (isComment(item) or kind(item, "annotation")) continue;
        if (eql(u8, item.text(source), word)) return true;
    }
    return false;
}

fn visibilityOf(node: ts.Node, source: []const u8) kotlin_scope.Visibility {
    const mods = child(node, "modifiers") orelse return .public;
    const vis = child(mods, "visibility_modifier") orelse return .public;
    const text = vis.text(source);
    if (eql(u8, text, "private")) return .private;
    if (eql(u8, text, "internal")) return .internal;
    if (eql(u8, text, "protected")) return .protected;
    return .public;
}

fn isAnnotated(node: ts.Node) bool {
    const mods = child(node, "modifiers") orelse return false;
    return child(mods, "annotation") != null;
}

fn callableHasValueParams(node: ts.Node) bool {
    const params = child(node, "function_value_parameters") orelse return true;
    return child(params, "parameter") != null;
}

fn recoverableDeclName(node: ts.Node, source: []const u8) ?[]const u8 {
    if (node.childByFieldName("name")) |id| return identifierText(id, source);
    if (node.childByFieldName("type")) |id| return identifierText(id, source);
    if (child(node, "identifier")) |id| return identifierText(id, source);
    return null;
}

/// One explicit, non-wildcard import: `import a.b.C` binds `C`, and
/// `import a.b.C as D` binds `D`, to the declaration `C` of package `a.b`.
pub const ExplicitImport = struct {
    visible: []const u8,
    /// Canonical dotted package; empty for a single-segment path.
    package: []const u8,
    original: []const u8,
};

pub const ImportSet = struct {
    items: []ExplicitImport = &.{},
    wildcard: bool = false,

    /// Frees what `explicitImports` allocated with the same allocator.
    pub fn deinit(self: *ImportSet, gpa: Allocator) void {
        for (self.items) |item| {
            if (item.package.len > 0) gpa.free(item.package);
        }
        if (self.items.len > 0) gpa.free(self.items);
        self.* = .{};
    }

    /// The single import binding `name`, `null` for none, or
    /// `error.Ambiguous` when more than one binds it.
    pub fn binding(self: ImportSet, name: []const u8) error{Ambiguous}!?ExplicitImport {
        var found: ?ExplicitImport = null;
        for (self.items) |item| {
            if (!eql(u8, item.visible, name)) continue;
            if (found != null) return error.Ambiguous;
            found = item;
        }
        return found;
    }

    /// Whether a renaming import `import package.name as other` hides the
    /// declaration `name` of `package` from this file's package and
    /// star-import levels. The Kotlin compiler passes such a declaration
    /// over even when this file declares it, and selects a lower level.
    pub fn hides(self: ImportSet, package: []const u8, name: []const u8) bool {
        for (self.items) |item| {
            if (eql(u8, item.visible, item.original)) continue;
            if (eql(u8, item.package, package) and eql(u8, item.original, name)) return true;
        }
        return false;
    }
};

/// The unit's file-level imports. `visible` and `original` borrow `source`;
/// each non-empty `package` is allocated.
pub fn explicitImports(gpa: Allocator, root: ts.Node, source: []const u8) Allocator.Error!ImportSet {
    var items: std.ArrayList(ExplicitImport) = .empty;
    errdefer {
        for (items.items) |item| {
            if (item.package.len > 0) gpa.free(item.package);
        }
        items.deinit(gpa);
    }
    var wildcard = false;
    var forms = root.namedChildren();
    while (forms.next()) |node| {
        if (!kind(node, "import")) continue;
        if (child(node, "*") != null) {
            wildcard = true;
            continue;
        }
        const path = child(node, "qualified_identifier") orelse continue;
        var segments: std.ArrayList([]const u8) = .empty;
        defer segments.deinit(gpa);
        var parts = path.namedChildren();
        while (parts.next()) |part| {
            if (kind(part, "identifier")) try segments.append(gpa, identifierText(part, source));
        }
        if (segments.items.len == 0) continue;
        const original = segments.items[segments.items.len - 1];
        const visible = if (child(node, "identifier")) |alias| identifierText(alias, source) else original;
        try items.ensureUnusedCapacity(gpa, 1);
        const package: []const u8 = if (segments.items.len == 1)
            ""
        else
            try std.mem.join(gpa, ".", segments.items[0 .. segments.items.len - 1]);
        items.appendAssumeCapacity(.{ .visible = visible, .package = package, .original = original });
    }
    return .{ .items = try items.toOwnedSlice(gpa), .wildcard = wildcard };
}

/// The written name of a simple user type, type arguments allowed: `Base`
/// or `Base<Int>`, not `a.Base` and not an annotated type.
fn userTypeHead(node: ts.Node, source: []const u8) ?[]const u8 {
    if (!kind(node, "user_type")) return null;
    var name: ?[]const u8 = null;
    var parts = node.namedChildren();
    while (parts.next()) |part| {
        if (isComment(part) or kind(part, "type_arguments")) continue;
        if (!kind(part, "identifier") or name != null) return null;
        name = identifierText(part, source);
    }
    return name;
}

fn firstNamedNonComment(node: ts.Node) ?ts.Node {
    var parts = node.namedChildren();
    while (parts.next()) |part| {
        if (!isComment(part)) return part;
    }
    return null;
}

/// The names a declaration's `type_parameters` introduce.
fn addTypeParameterNames(names: *NameSet, gpa: Allocator, declaration: ts.Node, source: []const u8) !void {
    const params = child(declaration, "type_parameters") orelse return;
    var items = params.namedChildren();
    while (items.next()) |item| {
        if (kind(item, "type_parameter")) try addNodeName(names, gpa, child(item, "identifier"), source);
    }
}

/// The name a classifier declaration in a class body introduces, `""` when it
/// declares none, and `null` when its name cannot be recovered.
fn nestedClassifierName(node: ts.Node, source: []const u8) ?[]const u8 {
    if (kind(node, "class_declaration") or kind(node, "object_declaration")) {
        const id = node.childByFieldName("name") orelse return null;
        return identifierText(id, source);
    }
    if (kind(node, "companion_object")) {
        const id = node.childByFieldName("name") orelse return "Companion";
        return identifierText(id, source);
    }
    if (kind(node, "type_alias")) {
        const id = node.childByFieldName("type") orelse child(node, "identifier") orelse return null;
        return identifierText(id, source);
    }
    return "";
}

/// What a subclass of this type inherits for rule 1 lookups: its nested
/// classifier names and its superclass candidates (ADR 023 rule 1).
const ChainData = struct {
    nested: [][]u8 = &.{},
    nested_complete: bool = true,
    supers: []kotlin_scope.SuperRef = &.{},
    supers_known: bool = true,

    fn deinit(self: *ChainData, gpa: Allocator) void {
        for (self.nested) |name| gpa.free(name);
        if (self.nested.len > 0) gpa.free(self.nested);
        for (self.supers) |*super| super.deinit(gpa);
        if (self.supers.len > 0) gpa.free(self.supers);
        self.* = .{};
    }
};

fn extractChainData(
    gpa: Allocator,
    node: ts.Node,
    type_kind: kotlin_scope.TypeKind,
    source: []const u8,
    package: []const u8,
    imports: ImportSet,
) Allocator.Error!ChainData {
    var nested: std.ArrayList([]u8) = .empty;
    errdefer {
        for (nested.items) |name| gpa.free(name);
        nested.deinit(gpa);
    }
    var nested_complete = true;
    var has_secondary = false;
    if (child(node, "class_body")) |body| {
        var items = body.namedChildren();
        while (items.next()) |item| {
            if (kind(item, "secondary_constructor")) has_secondary = true;
            const name = nestedClassifierName(item, source) orelse {
                nested_complete = false;
                continue;
            };
            if (name.len == 0) continue;
            try nested.ensureUnusedCapacity(gpa, 1);
            nested.appendAssumeCapacity(try gpa.dupe(u8, name));
        }
    }

    var supers: std.ArrayList(kotlin_scope.SuperRef) = .empty;
    errdefer {
        for (supers.items) |*super| super.deinit(gpa);
        supers.deinit(gpa);
    }
    var supers_known = true;
    const may_extend = type_kind == .class or type_kind == .object;
    const specifiers_node = if (may_extend) child(node, "delegation_specifiers") else null;
    if (specifiers_node) |specifiers| {
        // A class supertype is invoked as a constructor unless the class
        // declares secondary constructors only; then a bare type may be one.
        const bare_may_be_class = type_kind == .class and
            child(node, "primary_constructor") == null and has_secondary;
        var own_names: NameSet = .empty;
        defer own_names.deinit(gpa);
        try addTypeParameterNames(&own_names, gpa, node, source);
        for (nested.items) |name| try own_names.put(gpa, name, {});

        var items = specifiers.namedChildren();
        while (items.next()) |specifier| {
            if (!kind(specifier, "delegation_specifier")) continue;
            const type_node = if (child(specifier, "constructor_invocation")) |invocation|
                firstNamedNonComment(invocation)
            else if (child(specifier, "explicit_delegation") != null or !bare_may_be_class)
                continue
            else blk: {
                var parts = specifier.namedChildren();
                while (parts.next()) |part| {
                    if (!isComment(part) and !kind(part, "annotation")) break :blk part;
                }
                break :blk null;
            };
            const name = if (type_node) |written| userTypeHead(written, source) else null;
            const head = name orelse {
                supers_known = false;
                continue;
            };
            if (own_names.contains(head)) {
                supers_known = false;
                continue;
            }
            const bound = imports.binding(head) catch {
                supers_known = false;
                continue;
            };
            // An unbound name is looked up in the package, unless a renaming
            // import hides the package's declaration of it.
            if (bound == null and imports.hides(package, head)) {
                supers_known = false;
                continue;
            }
            try supers.ensureUnusedCapacity(gpa, 1);
            var super: kotlin_scope.SuperRef = .{ .name = try gpa.dupe(u8, head) };
            errdefer super.deinit(gpa);
            if (bound) |binding| {
                super.import_package = try gpa.dupe(u8, binding.package);
                super.import_name = try gpa.dupe(u8, binding.original);
            }
            supers.appendAssumeCapacity(super);
        }
    }

    const owned_supers = try supers.toOwnedSlice(gpa);
    errdefer {
        for (owned_supers) |*super| super.deinit(gpa);
        gpa.free(owned_supers);
    }
    return .{
        .nested = try nested.toOwnedSlice(gpa),
        .nested_complete = nested_complete,
        .supers = owned_supers,
        .supers_known = supers_known,
    };
}

fn extractClassInventory(
    gpa: Allocator,
    owner_node: ts.Node,
    class_name: []const u8,
    has_supertypes: bool,
    type_eligible: bool,
    source: []const u8,
) Allocator.Error!kotlin_scope.ClassInventory {
    var members: std.ArrayList(kotlin_scope.ClassMember) = .empty;
    errdefer {
        for (members.items) |*m| m.deinit(gpa);
        members.deinit(gpa);
    }

    var fn_name_counts: std.StringHashMapUnmanaged(usize) = .empty;
    defer fn_name_counts.deinit(gpa);
    var sig_counts: std.StringHashMapUnmanaged(usize) = .empty;
    defer {
        var sit = sig_counts.keyIterator();
        while (sit.next()) |k| gpa.free(k.*);
        sig_counts.deinit(gpa);
    }
    var property_names: std.StringHashMapUnmanaged(void) = .empty;
    defer property_names.deinit(gpa);

    var members_complete = true;
    var has_companion = false;
    var has_nested_type = false;

    if (child(owner_node, "primary_constructor")) |constructor| {
        if (child(constructor, "class_parameters")) |params| {
            var nodes = params.namedChildren();
            while (nodes.next()) |param| {
                if (isComment(param) or !kind(param, "class_parameter")) continue;
                if (child(param, "val") != null or child(param, "var") != null) {
                    if (child(param, "identifier")) |id| {
                        const prop_name = identifierText(id, source);
                        try property_names.put(gpa, prop_name, {});
                        try members.ensureUnusedCapacity(gpa, 1);
                        members.appendAssumeCapacity(.{
                            .name = try gpa.dupe(u8, prop_name),
                            .kind = .property,
                            .visibility = visibilityOf(param, source),
                            .annotated = isAnnotated(param),
                        });
                    } else {
                        members_complete = false;
                    }
                }
            }
        }
    }

    if (child(owner_node, "class_body")) |body| {
        var nodes = body.namedChildren();
        while (nodes.next()) |node| {
            if (isComment(node) or kind(node, "secondary_constructor") or kind(node, "anonymous_initializer")) continue;
            if (kind(node, "companion_object")) {
                has_companion = true;
                continue;
            }
            if (kind(node, "class_declaration") or kind(node, "object_declaration")) {
                has_nested_type = true;
                continue;
            }
            if (kind(node, "function_declaration")) {
                const name_node = node.childByFieldName("name") orelse {
                    members_complete = false;
                    continue;
                };
                const mname = identifierText(name_node, source);
                const vis = visibilityOf(node, source);
                const ann = isAnnotated(node);
                const has_val_params = callableHasValueParams(node);
                const has_type_params = child(node, "type_parameters") != null;
                const is_suspend = hasModifierWord(node, source, "suspend");
                if (isExtension(node, name_node)) {
                    try members.ensureUnusedCapacity(gpa, 1);
                    members.appendAssumeCapacity(.{
                        .name = try gpa.dupe(u8, mname),
                        .kind = .extension,
                        .visibility = vis,
                        .annotated = ann,
                        .has_value_params = has_val_params,
                        .has_type_params = has_type_params,
                        .is_suspend = is_suspend,
                    });
                    continue;
                }
                const cnt = try fn_name_counts.getOrPut(gpa, mname);
                if (!cnt.found_existing) cnt.value_ptr.* = 0;
                cnt.value_ptr.* += 1;

                const sig = try signatureAlloc(gpa, node, mname, source);
                const sig_entry = sig_counts.getOrPut(gpa, sig) catch |err| {
                    gpa.free(sig);
                    return err;
                };
                if (sig_entry.found_existing) {
                    gpa.free(sig);
                    sig_entry.value_ptr.* += 1;
                } else {
                    sig_entry.value_ptr.* = 1;
                }

                try members.ensureUnusedCapacity(gpa, 1);
                const member_name = try gpa.dupe(u8, mname);
                errdefer gpa.free(member_name);
                members.appendAssumeCapacity(.{
                    .name = member_name,
                    .signature = try gpa.dupe(u8, sig_entry.key_ptr.*),
                    .kind = .method,
                    .visibility = vis,
                    .annotated = ann,
                    .has_value_params = has_val_params,
                    .has_type_params = has_type_params,
                    .is_suspend = is_suspend,
                    // Provisional eligibility; refined after scanning all members.
                    .eligible = !hasModifierWord(node, source, "expect") and
                        !hasModifierWord(node, source, "actual") and
                        !hasModifierWord(node, source, "external"),
                });
                continue;
            }
            if (kind(node, "property_declaration")) {
                var pnames: NameSet = .empty;
                defer pnames.deinit(gpa);
                try addVariableNames(&pnames, gpa, node, source);
                if (pnames.count() == 0) {
                    members_complete = false;
                } else {
                    var pit = pnames.keyIterator();
                    while (pit.next()) |p| {
                        try property_names.put(gpa, p.*, {});
                        try members.ensureUnusedCapacity(gpa, 1);
                        members.appendAssumeCapacity(.{
                            .name = try gpa.dupe(u8, p.*),
                            .kind = .property,
                            .visibility = visibilityOf(node, source),
                            .annotated = isAnnotated(node),
                        });
                    }
                }
                continue;
            }
            if (recoverableDeclName(node, source)) |bname| {
                try members.ensureUnusedCapacity(gpa, 1);
                members.appendAssumeCapacity(.{
                    .name = try gpa.dupe(u8, bname),
                    .kind = .unclassified,
                });
            } else {
                members_complete = false;
            }
        }
    }

    for (members.items) |*m| {
        if (m.kind != .method) {
            m.eligible = false;
            continue;
        }
        const name_count = fn_name_counts.get(m.name) orelse 0;
        const sig_count = if (m.signature) |sig| (sig_counts.get(sig) orelse 0) else 0;
        const vis_ok = m.visibility == .public or m.visibility == .internal;
        m.eligible = m.eligible and
            vis_ok and
            !m.annotated and
            !m.has_value_params and
            !m.has_type_params and
            !m.is_suspend and
            name_count == 1 and
            sig_count == 1 and
            !property_names.contains(m.name);
    }

    const ordinary_final = type_eligible and
        members_complete and
        !has_supertypes and
        !has_companion and
        !has_nested_type and
        !hasModifierWord(owner_node, source, "open") and
        !hasModifierWord(owner_node, source, "abstract") and
        !hasModifierWord(owner_node, source, "sealed") and
        !hasModifierWord(owner_node, source, "inner") and
        !hasModifierWord(owner_node, source, "data") and
        !hasModifierWord(owner_node, source, "value") and
        !hasModifierWord(owner_node, source, "inline") and
        !hasModifierWord(owner_node, source, "expect") and
        !hasModifierWord(owner_node, source, "actual") and
        !hasModifierWord(owner_node, source, "external");

    const owned_name = try gpa.dupe(u8, class_name);
    errdefer gpa.free(owned_name);
    return .{
        .name = owned_name,
        .ordinary_final_class = ordinary_final,
        .members_complete = members_complete,
        .has_companion = has_companion,
        .has_nested_type = has_nested_type,
        .has_supertypes = has_supertypes,
        .members = try members.toOwnedSlice(gpa),
    };
}

fn signatureAlloc(gpa: Allocator, node: ts.Node, name: []const u8, source: []const u8) Allocator.Error![]u8 {
    var types: std.ArrayList(u8) = .empty;
    defer types.deinit(gpa);
    var first = true;
    var is_vararg = false;
    const parameters = child(node, "function_value_parameters") orelse return std.fmt.allocPrint(gpa, "{s}()", .{name});
    var items = parameters.namedChildren();
    while (items.next()) |item| {
        if (kind(item, "parameter_modifiers")) {
            var mods = item.namedChildren();
            while (mods.next()) |mod| {
                if (kind(mod, "parameter_modifier") and eql(u8, mod.text(source), "vararg")) is_vararg = true;
            }
        }
        if (!kind(item, "parameter")) continue;
        if (!first) try types.append(gpa, ',');
        first = false;
        if (is_vararg) try types.appendSlice(gpa, "vararg ");
        is_vararg = false;
        var parameter_children = item.namedChildren();
        while (parameter_children.next()) |part| {
            if (part.startByte() < child(item, ":").?.endByte() or isComment(part)) continue;
            try appendType(&types, gpa, part, source);
            break;
        }
    }
    return std.fmt.allocPrint(gpa, "{s}({s})", .{ name, types.items });
}

/// Extracts top-level declarations, blockers, and class member surfaces for a
/// parsed Kotlin unit (ADR 023). Pure read of `root` and `source`.
pub fn extractUnitInventory(
    gpa: Allocator,
    root: ts.Node,
    source: []const u8,
) Allocator.Error!kotlin_scope.UnitInventory {
    if (root.hasError()) return .{ .parse_clean = false, .opens_scope = true };

    const pkg_res = try canonicalPackageName(gpa, root, source);
    if (!pkg_res.ok) return .{ .parse_clean = false, .opens_scope = true };
    errdefer gpa.free(pkg_res.name);

    var bindings = try UnitBindings.collect(gpa, root, source);
    defer bindings.deinit(gpa);
    if (bindings.unsupported_context) {
        gpa.free(pkg_res.name);
        return .{ .parse_clean = false, .opens_scope = true };
    }
    var imports = try explicitImports(gpa, root, source);
    defer imports.deinit(gpa);

    var types: std.ArrayList(kotlin_scope.TopLevelType) = .empty;
    errdefer {
        for (types.items) |*t| t.deinit(gpa);
        types.deinit(gpa);
    }
    var callables: std.ArrayList(kotlin_scope.TopLevelCallable) = .empty;
    errdefer {
        for (callables.items) |*c| c.deinit(gpa);
        callables.deinit(gpa);
    }
    var classes: std.ArrayList(kotlin_scope.ClassInventory) = .empty;
    errdefer {
        for (classes.items) |*cl| cl.deinit(gpa);
        classes.deinit(gpa);
    }

    var type_counts: std.StringHashMapUnmanaged(usize) = .empty;
    defer type_counts.deinit(gpa);
    var fn_name_counts: std.StringHashMapUnmanaged(usize) = .empty;
    defer fn_name_counts.deinit(gpa);
    var sig_counts: std.StringHashMapUnmanaged(usize) = .empty;
    defer {
        var sit = sig_counts.keyIterator();
        while (sit.next()) |k| gpa.free(k.*);
        sig_counts.deinit(gpa);
    }

    var opens_package = false;

    // First pass: count top-level type and function names so collisions enter
    // both blocker and eligibility flags accurately.
    var forms = root.namedChildren();
    while (forms.next()) |node| {
        if (isComment(node) or kind(node, "shebang_line") or kind(node, "file_annotation") or
            kind(node, "package_header") or kind(node, "import")) continue;
        if (kind(node, "class_declaration") or kind(node, "object_declaration")) {
            if (node.childByFieldName("name")) |id| {
                const name = identifierText(id, source);
                const e = try type_counts.getOrPut(gpa, name);
                if (!e.found_existing) e.value_ptr.* = 0;
                e.value_ptr.* += 1;
            }
        } else if (kind(node, "type_alias")) {
            const id = node.childByFieldName("type") orelse child(node, "identifier");
            if (id) |tid| {
                const name = identifierText(tid, source);
                const e = try type_counts.getOrPut(gpa, name);
                if (!e.found_existing) e.value_ptr.* = 0;
                e.value_ptr.* += 1;
            }
        } else if (kind(node, "function_declaration")) {
            if (node.childByFieldName("name")) |id| {
                if (!isExtension(node, id)) {
                    const name = identifierText(id, source);
                    const e = try fn_name_counts.getOrPut(gpa, name);
                    if (!e.found_existing) e.value_ptr.* = 0;
                    e.value_ptr.* += 1;

                    const sig = try signatureAlloc(gpa, node, name, source);
                    const se = sig_counts.getOrPut(gpa, sig) catch |err| {
                        gpa.free(sig);
                        return err;
                    };
                    if (se.found_existing) {
                        gpa.free(sig);
                        se.value_ptr.* += 1;
                    } else {
                        se.value_ptr.* = 1;
                    }
                }
            }
        }
    }

    // Second pass: inventory all declarations and blockers.
    forms = root.namedChildren();
    while (forms.next()) |node| {
        if (isComment(node) or kind(node, "shebang_line") or kind(node, "file_annotation") or
            kind(node, "package_header") or kind(node, "import")) continue;

        if (kind(node, "class_declaration") or kind(node, "object_declaration")) {
            const id = node.childByFieldName("name") orelse {
                opens_package = true;
                continue;
            };
            const name = identifierText(id, source);
            const vis = visibilityOf(node, source);
            const ann = isAnnotated(node);
            const has_supertypes = child(node, "delegation_specifiers") != null;
            const tkind: kotlin_scope.TypeKind = if (kind(node, "object_declaration"))
                .object
            else if (child(node, "interface") != null)
                .interface
            else if (hasModifierWord(node, source, "enum"))
                .enum_class
            else if (hasModifierWord(node, source, "annotation"))
                .annotation_class
            else
                .class;

            const covered_role = tkind == .class or tkind == .interface or tkind == .object;
            const vis_ok = vis == .public or vis == .internal;
            const tcount = type_counts.get(name) orelse 0;
            const eligible = covered_role and
                vis_ok and
                !ann and
                tcount == 1 and
                !hasModifierWord(node, source, "expect") and
                !hasModifierWord(node, source, "actual") and
                !hasModifierWord(node, source, "external");

            var ordinary_final = false;
            if (tkind == .class and tcount == 1) {
                try classes.ensureUnusedCapacity(gpa, 1);
                const cinv = try extractClassInventory(gpa, node, name, has_supertypes, eligible, source);
                ordinary_final = cinv.ordinary_final_class;
                classes.appendAssumeCapacity(cinv);
            }

            try types.ensureUnusedCapacity(gpa, 1);
            {
                var chain = try extractChainData(gpa, node, tkind, source, pkg_res.name, imports);
                errdefer chain.deinit(gpa);
                const type_name = try gpa.dupe(u8, name);
                types.appendAssumeCapacity(.{
                    .name = type_name,
                    .kind = tkind,
                    .visibility = vis,
                    .annotated = ann,
                    .has_supertypes = has_supertypes,
                    .eligible = eligible,
                    .ordinary_final_class = ordinary_final,
                    .nested_names = chain.nested,
                    .nested_complete = chain.nested_complete,
                    .superclasses = chain.supers,
                    .superclasses_known = chain.supers_known,
                });
            }
            // Classifier also competes as a bare callable (constructor / invoke).
            try callables.ensureUnusedCapacity(gpa, 1);
            callables.appendAssumeCapacity(.{
                .name = try gpa.dupe(u8, name),
                .kind = .constructor,
                .visibility = vis,
                .annotated = ann,
                .eligible = false,
            });
            continue;
        }

        if (kind(node, "type_alias")) {
            const id = node.childByFieldName("type") orelse child(node, "identifier") orelse {
                opens_package = true;
                continue;
            };
            const name = identifierText(id, source);
            const vis = visibilityOf(node, source);
            const ann = isAnnotated(node);
            try types.ensureUnusedCapacity(gpa, 1);
            types.appendAssumeCapacity(.{
                .name = try gpa.dupe(u8, name),
                .kind = .type_alias,
                .visibility = vis,
                .annotated = ann,
                .eligible = false,
            });
            try callables.ensureUnusedCapacity(gpa, 1);
            callables.appendAssumeCapacity(.{
                .name = try gpa.dupe(u8, name),
                .kind = .type_alias,
                .visibility = vis,
                .annotated = ann,
                .eligible = false,
            });
            continue;
        }

        if (kind(node, "function_declaration")) {
            const id = node.childByFieldName("name") orelse {
                opens_package = true;
                continue;
            };
            const name = identifierText(id, source);
            const vis = visibilityOf(node, source);
            const ann = isAnnotated(node);
            const has_val_params = callableHasValueParams(node);
            const has_type_params = child(node, "type_parameters") != null;
            const is_suspend = hasModifierWord(node, source, "suspend");

            if (isExtension(node, id)) {
                try callables.ensureUnusedCapacity(gpa, 1);
                callables.appendAssumeCapacity(.{
                    .name = try gpa.dupe(u8, name),
                    .kind = .extension,
                    .visibility = vis,
                    .annotated = ann,
                    .has_value_params = has_val_params,
                    .has_type_params = has_type_params,
                    .is_suspend = is_suspend,
                    .eligible = false,
                });
                continue;
            }

            const sig = try signatureAlloc(gpa, node, name, source);
            errdefer gpa.free(sig);
            const ncount = fn_name_counts.get(name) orelse 0;
            const scount = sig_counts.get(sig) orelse 0;
            const vis_ok = vis == .public or vis == .internal;
            const eligible = vis_ok and
                !ann and
                !has_val_params and
                !has_type_params and
                !is_suspend and
                ncount == 1 and
                scount == 1 and
                !hasModifierWord(node, source, "expect") and
                !hasModifierWord(node, source, "actual") and
                !hasModifierWord(node, source, "external");

            try callables.ensureUnusedCapacity(gpa, 1);
            callables.appendAssumeCapacity(.{
                .name = try gpa.dupe(u8, name),
                .signature = sig,
                .kind = .function,
                .visibility = vis,
                .annotated = ann,
                .has_value_params = has_val_params,
                .has_type_params = has_type_params,
                .is_suspend = is_suspend,
                .eligible = eligible,
            });
            continue;
        }

        if (kind(node, "property_declaration")) {
            var pnames: NameSet = .empty;
            defer pnames.deinit(gpa);
            try addVariableNames(&pnames, gpa, node, source);
            if (pnames.count() == 0) {
                opens_package = true;
                continue;
            }
            const vis = visibilityOf(node, source);
            const ann = isAnnotated(node);
            var pit = pnames.keyIterator();
            while (pit.next()) |p| {
                try callables.ensureUnusedCapacity(gpa, 1);
                callables.appendAssumeCapacity(.{
                    .name = try gpa.dupe(u8, p.*),
                    .kind = .property,
                    .visibility = vis,
                    .annotated = ann,
                    .eligible = false,
                });
            }
            continue;
        }

        if (recoverableDeclName(node, source)) |bname| {
            try types.ensureUnusedCapacity(gpa, 1);
            types.appendAssumeCapacity(.{
                .name = try gpa.dupe(u8, bname),
                .kind = .unclassified,
                .eligible = false,
            });
            try callables.ensureUnusedCapacity(gpa, 1);
            callables.appendAssumeCapacity(.{
                .name = try gpa.dupe(u8, bname),
                .kind = .unclassified,
                .eligible = false,
            });
        } else {
            opens_package = true;
        }
    }

    // Each slice is owned by `inventory` as soon as it leaves its list; the
    // package joins last, because the errdefer above still owns it.
    var inventory: kotlin_scope.UnitInventory = .{
        .parse_clean = true,
        .opens_scope = false,
        .opens_package = opens_package,
    };
    errdefer inventory.deinit(gpa);
    inventory.types = try types.toOwnedSlice(gpa);
    inventory.callables = try callables.toOwnedSlice(gpa);
    inventory.classes = try classes.toOwnedSlice(gpa);
    inventory.package = pkg_res.name;
    return inventory;
}

/// What the analysis context settled for one written type name, as a
/// top-level function (`owner` empty) or a method of the top-level type
/// `owner` sees it (ADR 023 rule 1).
pub const TypeAnswer = union(enum) {
    /// The name of the top-level type, declared in the analyzed unit, that
    /// the lookup selected. An import alias is written under another name,
    /// so the target is found by this name and never by the spelling.
    local: []const u8,
    external: contract.ExternalTarget,
    unresolved: []const u8,
};

pub const TypeQuery = struct {
    owner: []const u8,
    name: []const u8,
};

pub const TypeResolution = struct {
    owner: []const u8,
    name: []const u8,
    answer: TypeAnswer,
};

/// What the analysis context settled for a bare call `name()` written in a
/// top-level function, after the frontend has ruled out the call's own
/// syntax and the caller's local bindings (ADR 023 rule 2).
pub const CallAnswer = union(enum) {
    /// The name of the top-level function, declared in the analyzed unit,
    /// that the lookup selected. An import alias is written under another
    /// name, so the target is found by this name and never by the spelling.
    local: []const u8,
    external: contract.ExternalTarget,
    unresolved: []const u8,
};

pub const CallResolution = struct {
    name: []const u8,
    answer: CallAnswer,
};

/// A call `r.m()` on a parameter `r` of a covered top-level function that
/// the frontend has proven unrefined (ADR 023 rule 3): the simple type name
/// written for `r` and the member name.
pub const ReceiverQuery = struct {
    type_name: []const u8,
    member: []const u8,
};

/// What the analysis context settled for a `ReceiverQuery`.
pub const ReceiverAnswer = union(enum) {
    /// The member of a class the analyzed unit declares, by the declared
    /// names the lookup selected, never by the spelling.
    local: struct { owner: []const u8, member: []const u8 },
    external: contract.ExternalTarget,
    unresolved: []const u8,
};

pub const ReceiverResolution = struct {
    query: ReceiverQuery,
    answer: ReceiverAnswer,
};

/// Repository context for one Kotlin unit. Only a unit of an explicit closed
/// JVM root is `scoped`; any other unit keeps ADR 017 behavior and records
/// neither signature type claims nor top-level call targets.
pub const Context = struct {
    scoped: bool = false,
    types: []const TypeResolution = &.{},
    calls: []const CallResolution = &.{},
    receiver_calls: []const ReceiverResolution = &.{},
    /// Units the answers read: every external target's provider.
    dependencies: []const contract.DraftDependency = &.{},

    pub const empty: Context = .{};

    fn answer(self: Context, owner: []const u8, name: []const u8) ?TypeAnswer {
        for (self.types) |entry| {
            if (eql(u8, entry.owner, owner) and eql(u8, entry.name, name)) return entry.answer;
        }
        return null;
    }

    fn callAnswer(self: Context, name: []const u8) ?CallAnswer {
        for (self.calls) |entry| {
            if (eql(u8, entry.name, name)) return entry.answer;
        }
        return null;
    }

    fn receiverAnswer(self: Context, query: ReceiverQuery) ?ReceiverAnswer {
        for (self.receiver_calls) |entry| {
            if (eql(u8, entry.query.type_name, query.type_name) and eql(u8, entry.query.member, query.member)) return entry.answer;
        }
        return null;
    }

    /// Whether some rule 3 answer names a member of a class the analyzed
    /// unit declares: only then can a call need the unit's method index.
    fn hasLocalReceiverAnswer(self: Context) bool {
        if (!self.scoped) return false;
        for (self.receiver_calls) |entry| {
            if (entry.answer == .local) return true;
        }
        return false;
    }
};

/// The non-extension functions declared directly in one scope that
/// `analyzeScope` covers: those whose normalized signature no other function
/// of the scope shares. It withholds the rest, so a context query made for
/// one of them would make the unit read a provider for a callable it never
/// records (Plan 026 Stage 3 independent review P2).
const CoveredFunctions = struct {
    /// Start bytes of the covered declarations.
    starts: std.AutoHashMapUnmanaged(u32, void) = .empty,

    fn collect(gpa: Allocator, scope: ts.Node, source: []const u8) !CoveredFunctions {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const scratch = arena.allocator();
        const Declared = struct { start: u32, key: []const u8 };
        var declared: std.ArrayList(Declared) = .empty;
        var counts: std.StringHashMapUnmanaged(usize) = .empty;
        var declarations = scope.namedChildren();
        while (declarations.next()) |node| {
            if (!kind(node, "function_declaration")) continue;
            const name_node = node.childByFieldName("name") orelse continue;
            if (isExtension(node, name_node)) continue;
            const key = try signatureKey(scratch, scratch, node, identifierText(name_node, source), source);
            const entry = try counts.getOrPut(scratch, key);
            entry.value_ptr.* = if (entry.found_existing) entry.value_ptr.* + 1 else 1;
            try declared.append(scratch, .{ .start = node.startByte(), .key = key });
        }
        var result: CoveredFunctions = .{};
        errdefer result.deinit(gpa);
        for (declared.items) |item| {
            if (counts.get(item.key).? == 1) try result.starts.put(gpa, item.start, {});
        }
        return result;
    }

    fn contains(self: CoveredFunctions, node: ts.Node) bool {
        return self.starts.contains(node.startByte());
    }

    fn deinit(self: *CoveredFunctions, gpa: Allocator) void {
        self.starts.deinit(gpa);
    }
};

/// The callee names of the bare calls in the bodies of the unit's covered
/// top-level non-extension functions that consult the context: those
/// `recordCalls` visits outside nested callables, declarations and
/// annotations, whose syntax `topLevelCallBlocker` admits and whose name no
/// local binding of the caller takes. Each name the context settles becomes
/// a lookup and a possible provider dependency, so a call the frontend leaves
/// unresolved on its own, or never records, must not contribute one.
pub fn topLevelCallQueries(gpa: Allocator, root: ts.Node, source: []const u8) ![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    errdefer names.deinit(gpa);
    const Visit = struct { node: ts.Node, call_fragment: bool };
    var stack: std.ArrayList(Visit) = .empty;
    defer stack.deinit(gpa);
    var covered = try CoveredFunctions.collect(gpa, root, source);
    defer covered.deinit(gpa);
    var forms = root.namedChildren();
    while (forms.next()) |node| {
        if (!kind(node, "function_declaration") or !covered.contains(node)) continue;
        const body = child(node, "function_body") orelse continue;
        var locals = try collectLocalBindings(gpa, node, source);
        defer locals.deinit(gpa);
        stack.clearRetainingCapacity();
        try stack.append(gpa, .{ .node = body, .call_fragment = false });
        while (stack.pop()) |visit| {
            const item = visit.node;
            // `recordCalls` leaves every call in these unresolved without
            // asking the context.
            if (isComment(item) or isOpaqueBody(item) or kind(item, "lambda_literal") or
                kind(item, "anonymous_function") or kind(item, "function_declaration") or
                kind(item, "annotation") or kind(item, "type_alias")) continue;
            var fragment: ?ts.Node = null;
            if (kind(item, "call_expression") and !visit.call_fragment) {
                fragment = trailingLambdaFragment(item);
                const callee = Callee.of(fragment orelse item, source);
                if (callee.shape == .bare and topLevelCallBlocker(item) == null and
                    !locals.contains(callee.name))
                {
                    for (names.items) |seen| {
                        if (eql(u8, seen, callee.name)) break;
                    } else try names.append(gpa, callee.name);
                }
            }
            var parts = item.namedChildren();
            while (parts.next()) |part| {
                const is_fragment = if (fragment) |inner| part.startByte() == inner.startByte() and kind(part, "call_expression") else false;
                try stack.append(gpa, .{ .node = part, .call_fragment = is_fragment });
            }
        }
    }
    return names.toOwnedSlice(gpa);
}

/// The type and member names of the calls `r.m()` in the unit's covered
/// top-level functions that consult the context (ADR 023 rule 3). Each is a
/// lookup and a possible provider dependency, so this runs the walk
/// `recordCalls` makes, with the same receiver and refinement checks, and
/// records a query exactly where that walk would read an answer.
pub fn receiverCallQueries(gpa: Allocator, root: ts.Node, source: []const u8) ![]const ReceiverQuery {
    var queries: std.ArrayList(ReceiverQuery) = .empty;
    errdefer queries.deinit(gpa);
    var bindings = try UnitBindings.collect(gpa, root, source);
    defer bindings.deinit(gpa);
    // `analyze` records nothing for such a unit.
    if (bindings.unsupported_context) return queries.toOwnedSlice(gpa);
    var covered = try CoveredFunctions.collect(gpa, root, source);
    defer covered.deinit(gpa);

    // The walk reports into a scratch batch that is discarded.
    var scratch = contract.BatchBuilder.init(gpa, @fromBackingInt(0), capabilities);
    defer scratch.deinit();
    var unsupported: Unsupported = .{};
    defer unsupported.seen.deinit(gpa);
    var functions: std.StringHashMapUnmanaged(?u32) = .empty;
    var methods: MethodIndex = .{};
    const top: TopLevelCalls = .{ .context = .{ .scoped = true }, .functions = &functions, .methods = &methods };
    var scope_calls: ScopeCalls = .{};
    var forms = root.namedChildren();
    while (forms.next()) |node| {
        if (!kind(node, "function_declaration") or !covered.contains(node)) continue;
        const name = identifierText(node.childByFieldName("name").?, source);
        const callable: Callable = .{ .node = node, .name = name, .key = "", .index = 0 };
        try recordCalls(&scratch, callable, false, top, &scope_calls, &bindings, source, &unsupported, &queries);
    }
    return queries.toOwnedSlice(gpa);
}

/// The parameters of a top-level function on which a call `r.m()` may be
/// admitted under ADR 023 rule 3, by name, with the simple type name written
/// for each: an unmodified parameter with a non-null `T` that is not a type
/// parameter of the function and that no other binding of the declaration
/// shadows. A function with a default value admits none, because the value
/// is evaluated before the body and may read and refine a parameter.
const ReceiverParams = struct {
    types: std.StringHashMapUnmanaged([]const u8) = .empty,

    fn collect(gpa: Allocator, function: ts.Node, source: []const u8) !ReceiverParams {
        var result: ReceiverParams = .{};
        errdefer result.deinit(gpa);
        const parameters = child(function, "function_value_parameters") orelse return result;
        var items = parameters.namedChildren();
        while (items.next()) |item| {
            if (isComment(item) or kind(item, "parameter") or kind(item, "parameter_modifiers")) continue;
            return result;
        }
        var type_parameters: NameSet = .empty;
        defer type_parameters.deinit(gpa);
        try addTypeParameterNames(&type_parameters, gpa, function, source);
        var bindings = try countLocalBindings(gpa, function, source);
        defer bindings.deinit(gpa);

        var modified = false;
        items = parameters.namedChildren();
        while (items.next()) |item| {
            if (isComment(item)) continue;
            if (kind(item, "parameter_modifiers")) {
                modified = true;
                continue;
            }
            defer modified = false;
            if (modified) continue;
            const name = identifierText(child(item, "identifier") orelse continue, source);
            const type_node = parameterTypeNode(item) orelse continue;
            if (!kind(type_node, "user_type")) continue;
            const written = simpleWrittenType(type_node, source) orelse continue;
            if (type_parameters.contains(written.name)) continue;
            if ((bindings.get(name) orelse 0) != 1) continue;
            try result.types.put(gpa, name, written.name);
        }
        return result;
    }

    fn deinit(self: *ReceiverParams, gpa: Allocator) void {
        self.types.deinit(gpa);
    }
};

/// How many bindings of each name the declaration introduces, its own
/// parameters included: the names `collectLocalBindings` gathers, counted.
fn countLocalBindings(gpa: Allocator, declaration: ts.Node, source: []const u8) !std.StringHashMapUnmanaged(usize) {
    var counts: std.StringHashMapUnmanaged(usize) = .empty;
    errdefer counts.deinit(gpa);
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try appendChildren(&stack, gpa, declaration);
    while (stack.pop()) |node| {
        const bound: ?ts.Node = if (isOpaqueBody(node) or kind(node, "function_declaration"))
            node.childByFieldName("name")
        else if (kind(node, "variable_declaration") or kind(node, "parameter") or kind(node, "catch_block"))
            child(node, "identifier")
        else if (kind(node, "type_alias"))
            node.childByFieldName("type")
        else
            null;
        if (bound) |name_node| {
            const entry = try counts.getOrPut(gpa, identifierText(name_node, source));
            entry.value_ptr.* = if (entry.found_existing) entry.value_ptr.* + 1 else 1;
        }
        if (isOpaqueBody(node)) continue;
        try appendChildren(&stack, gpa, node);
    }
    return counts;
}

/// The covered methods of the unit's top-level types, so that a rule 3
/// answer naming a member of a class this unit declares finds its index.
/// Keyed by owner and member, so building it costs one hash insertion per
/// method (Plan 026 Stage 4 independent review P2). A name two methods of
/// one owner share maps to null: it has no single target.
const MethodIndex = struct {
    const Key = struct { owner: []const u8, member: []const u8 };
    const KeyContext = struct {
        pub fn hash(_: KeyContext, key: Key) u64 {
            var hasher = std.hash.Wyhash.init(0);
            hasher.update(key.owner);
            // Kotlin names never contain NUL, so the separator keeps
            // `ab`/`c` and `a`/`bc` apart; `eql` decides either way.
            hasher.update(&.{0});
            hasher.update(key.member);
            return hasher.final();
        }
        pub fn eql(_: KeyContext, a: Key, b: Key) bool {
            return std.mem.eql(u8, a.owner, b.owner) and std.mem.eql(u8, a.member, b.member);
        }
    };
    /// Set only when some rule 3 answer names a member of a class the unit
    /// declares; otherwise nothing reads the index and `add` enters nothing.
    enabled: bool = false,
    entries: std.HashMapUnmanaged(Key, ?u32, KeyContext, std.hash_map.default_max_load_percentage) = .empty,

    fn add(self: *MethodIndex, gpa: Allocator, owner: []const u8, member: []const u8, index: ?u32) !void {
        if (!self.enabled) return;
        const entry = try self.entries.getOrPut(gpa, .{ .owner = owner, .member = member });
        entry.value_ptr.* = if (entry.found_existing) null else index;
    }

    fn find(self: *const MethodIndex, owner: []const u8, member: []const u8) ?u32 {
        return self.entries.get(.{ .owner = owner, .member = member }) orelse null;
    }

    fn deinit(self: *MethodIndex, gpa: Allocator) void {
        self.entries.deinit(gpa);
    }
};

/// A parameter or return type written as one simple name, `T` or `T?`.
const WrittenType = struct {
    name: []const u8,
    /// The whole written type, nullability marker included.
    node: ts.Node,
};

fn simpleWrittenType(node: ts.Node, source: []const u8) ?WrittenType {
    const inner = if (kind(node, "nullable_type")) blk: {
        var single: ?ts.Node = null;
        var parts = node.namedChildren();
        while (parts.next()) |part| {
            if (isComment(part)) continue;
            if (single != null) return null;
            single = part;
        }
        break :blk single orelse return null;
    } else node;
    if (!kind(inner, "user_type")) return null;
    var name: ?[]const u8 = null;
    var parts = inner.namedChildren();
    while (parts.next()) |part| {
        if (isComment(part)) continue;
        if (!kind(part, "identifier") or name != null) return null;
        name = identifierText(part, source);
    }
    return .{ .name = name orelse return null, .node = node };
}

fn parameterTypeNode(parameter: ts.Node) ?ts.Node {
    const colon = child(parameter, ":") orelse return null;
    var parts = parameter.namedChildren();
    while (parts.next()) |part| {
        if (part.startByte() < colon.endByte() or isComment(part)) continue;
        return part;
    }
    return null;
}

fn returnTypeNode(function: ts.Node) ?ts.Node {
    var after_parameters = false;
    var after_colon = false;
    var i: u32 = 0;
    while (function.childAt(i)) |item| : (i += 1) {
        if (kind(item, "function_value_parameters")) {
            after_parameters = true;
            continue;
        }
        if (!after_parameters) continue;
        if (!after_colon) {
            if (kind(item, ":")) after_colon = true;
            if (kind(item, "function_body")) return null;
            continue;
        }
        if (item.isNamed() and !isComment(item)) return item;
    }
    return null;
}

/// The parameter and return types of `function`, in source order.
fn signatureTypeNodes(function: ts.Node, out: *std.ArrayList(ts.Node), gpa: Allocator) !void {
    if (child(function, "function_value_parameters")) |parameters| {
        var items = parameters.namedChildren();
        while (items.next()) |item| {
            if (!kind(item, "parameter")) continue;
            if (parameterTypeNode(item)) |written| try out.append(gpa, written);
        }
    }
    if (returnTypeNode(function)) |written| try out.append(gpa, written);
}

/// Every simple written type name in a signature of a function this unit
/// covers, with the top-level type it is written in. A callable a signature
/// or type name collision withholds asks nothing, so it reads no provider.
/// A superset otherwise: the analysis context settles each, and the frontend
/// asks only for the names its own scopes do not shadow.
pub fn signatureTypeQueries(gpa: Allocator, root: ts.Node, source: []const u8) ![]TypeQuery {
    var queries: std.ArrayList(TypeQuery) = .empty;
    errdefer queries.deinit(gpa);
    var written: std.ArrayList(ts.Node) = .empty;
    defer written.deinit(gpa);
    var covered = try CoveredFunctions.collect(gpa, root, source);
    defer covered.deinit(gpa);
    // `analyzeUnit` withholds a type, with its method scope, when another
    // top-level type of the unit has its name.
    var type_counts: std.StringHashMapUnmanaged(usize) = .empty;
    defer type_counts.deinit(gpa);
    var forms = root.namedChildren();
    while (forms.next()) |node| {
        if (typeRole(node, source) == null) continue;
        const name = identifierText(node.childByFieldName("name") orelse continue, source);
        const entry = try type_counts.getOrPut(gpa, name);
        entry.value_ptr.* = if (entry.found_existing) entry.value_ptr.* + 1 else 1;
    }
    forms = root.namedChildren();
    while (forms.next()) |node| {
        if (kind(node, "function_declaration")) {
            if (covered.contains(node)) try appendQueries(&queries, &written, gpa, node, "", source);
            continue;
        }
        if (typeRole(node, source) == null) continue;
        const owner = identifierText(node.childByFieldName("name") orelse continue, source);
        if (type_counts.get(owner).? != 1) continue;
        const body = child(node, "class_body") orelse continue;
        var members_covered = try CoveredFunctions.collect(gpa, body, source);
        defer members_covered.deinit(gpa);
        var members = body.namedChildren();
        while (members.next()) |member| {
            if (kind(member, "function_declaration") and members_covered.contains(member)) {
                try appendQueries(&queries, &written, gpa, member, owner, source);
            }
        }
    }
    return queries.toOwnedSlice(gpa);
}

fn appendQueries(
    queries: *std.ArrayList(TypeQuery),
    written: *std.ArrayList(ts.Node),
    gpa: Allocator,
    function: ts.Node,
    owner: []const u8,
    source: []const u8,
) !void {
    const name_node = function.childByFieldName("name") orelse return;
    if (isExtension(function, name_node)) return;
    written.clearRetainingCapacity();
    try signatureTypeNodes(function, written, gpa);
    outer: for (written.items) |node| {
        const simple = simpleWrittenType(node, source) orelse continue;
        for (queries.items) |seen| {
            if (eql(u8, seen.owner, owner) and eql(u8, seen.name, simple.name)) continue :outer;
        }
        try queries.append(gpa, .{ .owner = owner, .name = simple.name });
    }
}

/// The names that shadow a top-level type inside a covered type's methods:
/// its type parameters, and the classifiers it and its companion object
/// declare (ADR 023 rule 1). Inherited ones are the context's to settle.
const OwnerScope = struct {
    name: []const u8,
    type_parameters: NameSet = .empty,
    nested: NameSet = .empty,

    fn collect(gpa: Allocator, node: ts.Node, name: []const u8, source: []const u8) !OwnerScope {
        var result: OwnerScope = .{ .name = name };
        errdefer result.deinit(gpa);
        try addTypeParameterNames(&result.type_parameters, gpa, node, source);
        const body = child(node, "class_body") orelse return result;
        var items = body.namedChildren();
        while (items.next()) |item| {
            const nested = nestedClassifierName(item, source) orelse continue;
            if (nested.len > 0) try result.nested.put(gpa, nested, {});
            if (!kind(item, "companion_object")) continue;
            const companion_body = child(item, "class_body") orelse continue;
            var companion_items = companion_body.namedChildren();
            while (companion_items.next()) |companion_item| {
                const inner = nestedClassifierName(companion_item, source) orelse continue;
                if (inner.len > 0) try result.nested.put(gpa, inner, {});
            }
        }
        return result;
    }

    fn deinit(self: *OwnerScope, gpa: Allocator) void {
        self.type_parameters.deinit(gpa);
        self.nested.deinit(gpa);
    }
};

const signature_type_fact = "the written signature type names a top-level Kotlin classifier of the explicit closed JVM root (ADR 023 rule 1)";

/// `REFERENCES` from a covered callable to each simple written type in its
/// signature, settled locally for shadowing names and by the context otherwise.
fn recordSignatureTypes(
    builder: *contract.BatchBuilder,
    from: Callable,
    owner: ?*const OwnerScope,
    context: Context,
    type_indices: *const std.StringHashMapUnmanaged(u32),
    source: []const u8,
) !void {
    if (!context.scoped) return;
    const from_index = from.index orelse return;
    var callable_parameters: NameSet = .empty;
    defer callable_parameters.deinit(builder.gpa);
    try addTypeParameterNames(&callable_parameters, builder.gpa, from.node, source);
    var written: std.ArrayList(ts.Node) = .empty;
    defer written.deinit(builder.gpa);
    try signatureTypeNodes(from.node, &written, builder.gpa);

    for (written.items) |node| {
        const simple = simpleWrittenType(node, source) orelse continue;
        const answer: TypeAnswer = blk: {
            if (callable_parameters.contains(simple.name)) {
                break :blk .{ .unresolved = "a type parameter of this Kotlin callable shadows the written type name" };
            }
            if (owner) |scope| {
                if (scope.type_parameters.contains(simple.name)) {
                    break :blk .{ .unresolved = "a type parameter of the enclosing Kotlin type shadows the written type name" };
                }
                if (scope.nested.contains(simple.name)) {
                    break :blk .{ .unresolved = "a classifier nested in the enclosing Kotlin type or its companion object shadows the written type name" };
                }
            }
            break :blk context.answer(if (owner) |scope| scope.name else "", simple.name) orelse
                .{ .unresolved = "the analysis context did not settle this Kotlin type name" };
        };
        var relationship: contract.DraftRelationship = .{
            .kind = .references,
            .source = .{ .entity = from_index },
            .target = undefined,
            .evidence = evidenceOf(builder.unit, node, try builder.dupe(node.text(source))),
            .resolution = .{ .fact = .{ .method = signature_type_fact } },
        };
        switch (answer) {
            .local => |declared| if (type_indices.get(declared)) |index| {
                relationship.target = .{ .local = index };
            } else {
                relationship.target = .{ .designator = .{ .name = try builder.dupe(simple.name) } };
                relationship.resolution = .{ .unresolved = .{
                    .missing = .target_entity,
                    .explanation = "the Kotlin type this unit declares under the name is outside the covered declaration slice",
                } };
            },
            .external => |target| relationship.target = .{ .external = target },
            .unresolved => |reason| {
                relationship.target = .{ .designator = .{ .name = try builder.dupe(simple.name) } };
                relationship.resolution = .{ .unresolved = .{ .missing = .target_entity, .explanation = reason } };
            },
        }
        try builder.addRelationship(relationship);
    }
}

pub fn analyze(
    builder: *contract.BatchBuilder,
    input: contract.FrontendInput,
    tree: ts.Tree,
    context: Context,
) !void {
    const root = tree.root();
    if (root.hasError()) {
        try builder.addDiagnostic(.analysis_failed, "the Kotlin source unit does not parse cleanly");
        return;
    }
    for (context.dependencies) |dependency| {
        try builder.addDependency(dependency.provider, dependency.reason);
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
    var type_indices: std.StringHashMapUnmanaged(u32) = .empty;
    defer type_indices.deinit(builder.gpa);
    var sites: std.ArrayList(SignatureSite) = .empty;
    defer sites.deinit(builder.gpa);
    var methods: MethodIndex = .{ .enabled = context.hasLocalReceiverAnswer() };
    defer methods.deinit(builder.gpa);
    types = root.namedChildren();
    while (types.next()) |node| {
        const role = typeRole(node, source) orelse continue;
        const name = identifierText(node.childByFieldName("name").?, source);
        if (type_counts.get(name).? != 1) continue;
        const index = try addDefinition(builder, node, name, role, null, null, package, source);
        try type_indices.put(builder.gpa, name, index);
        if (child(node, "primary_constructor") != null) try unsupported.note(builder, "primary_constructor");
        if (child(node, "class_body")) |body| {
            try analyzeScope(builder, body, .{ .name = name, .index = index, .node = node }, package, source, &unsupported, &bindings, &sites, context, &methods);
        }
    }
    try analyzeScope(builder, root, null, package, source, &unsupported, &bindings, &sites, context, &methods);

    // Signatures are read once every covered type has its index, so a
    // method can reference a type the unit declares further down.
    for (sites.items) |site| {
        if (site.owner) |owner_node| {
            var owner = try OwnerScope.collect(builder.gpa, owner_node.node, owner_node.name, source);
            defer owner.deinit(builder.gpa);
            try recordSignatureTypes(builder, site.callable, &owner, context, &type_indices, source);
        } else {
            try recordSignatureTypes(builder, site.callable, null, context, &type_indices, source);
        }
    }
    if (builder.entities.items.len == 0) {
        try builder.addDiagnostic(.confirmed_absence, "the parsed unit declares no covered Kotlin definition");
    }
}

/// A covered callable whose signature types are recorded after the unit's
/// definitions, with the top-level type it is declared in.
const SignatureSite = struct {
    callable: Callable,
    owner: ?Container,
};

fn analyzeScope(
    builder: *contract.BatchBuilder,
    scope: ts.Node,
    container: ?Container,
    package: ?[]const u8,
    source: []const u8,
    unsupported: *Unsupported,
    bindings: *const UnitBindings,
    sites: *std.ArrayList(SignatureSite),
    context: Context,
    methods: *MethodIndex,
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
    // A rule 3 answer can name a method of a type this unit declares. The
    // types are analyzed before the file scope, so the index is complete
    // when a top-level function reads it. A disabled index enters nothing.
    if (container) |owner| {
        for (callables.items) |callable| try methods.add(builder.gpa, owner.name, callable.name, callable.index);
    }
    var scope_calls: ScopeCalls = .{};
    defer scope_calls.deinit(builder.gpa);
    if (container) |owner| try scope_calls.collect(builder.gpa, owner.node, scope, callables.items, source);

    // A bare call in a top-level function of a closed root reads the context
    // (ADR 023 rule 2); a local answer names one of these functions. A name
    // two of them share has no single target.
    var functions: std.StringHashMapUnmanaged(?u32) = .empty;
    defer functions.deinit(builder.gpa);
    const top_level: ?TopLevelCalls = if (container == null and context.scoped) blk: {
        for (callables.items) |callable| {
            const entry = try functions.getOrPut(builder.gpa, callable.name);
            entry.value_ptr.* = if (entry.found_existing) null else callable.index;
        }
        break :blk .{ .context = context, .functions = &functions, .methods = methods };
    } else null;

    for (callables.items) |callable| {
        if (callable.index == null) continue;
        try sites.append(builder.gpa, .{ .callable = callable, .owner = container });
        try recordCalls(builder, callable, container != null, top_level, &scope_calls, bindings, source, unsupported, null);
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
    /// For `r.m` written with a plain `.`: the name `r`.
    receiver: ?[]const u8 = null,

    fn of(call: ts.Node, source: []const u8) Callee {
        const callee = firstNamed(call) orelse return .{ .shape = .computed, .written = call.text(source) };
        if (kind(callee, "identifier")) return .{ .shape = .bare, .name = identifierText(callee, source), .written = callee.text(source) };
        const computed: Callee = .{ .shape = .computed, .written = callee.text(source) };
        if (!kind(callee, "navigation_expression")) return computed;
        var parts = callee.namedChildren();
        const receiver = firstNamed(callee) orelse return computed;
        var last = receiver;
        var count: usize = 0;
        while (parts.next()) |part| {
            if (isComment(part)) continue;
            last = part;
            count += 1;
        }
        if (!kind(last, "identifier")) return computed;
        const name = identifierText(last, source);
        if (kind(receiver, "this_expression") and child(callee, ".") != null) {
            return .{ .shape = if (child(receiver, "this") != null) .self else .labeled_self, .name = name, .written = last.text(source) };
        }
        const plain = count == 2 and kind(receiver, "identifier") and child(callee, ".") != null;
        return .{
            .shape = .navigation,
            .name = name,
            .written = last.text(source),
            .receiver = if (plain) identifierText(receiver, source) else null,
        };
    }
};

const CallDecision = union(enum) {
    local: struct { index: u32, may_have_contract: bool },
    /// A top-level function the context selected (ADR 023 rule 2).
    top_level: contract.DraftTarget,
    /// A call on an unrefined parameter whose answer the context holds
    /// (ADR 023 rule 3); `settleReceiver` replaces it before it is used.
    receiver_query: ReceiverQuery,
    /// The member a call on an unrefined parameter selects (ADR 023 rule 3).
    receiver: contract.DraftTarget,
    unresolved: []const u8,
};

/// What a call in a covered top-level function of an explicit closed JVM
/// root reads (ADR 023 rules 2 and 3).
const TopLevelCalls = struct {
    context: Context,
    /// The unit's top-level non-extension functions by name, with the index
    /// of the covered one, or `null` when the name has no single definition.
    functions: *const std.StringHashMapUnmanaged(?u32),
    /// The covered methods of the unit's own top-level types.
    methods: *const MethodIndex,
};

const top_level_call_fact = "the bare call names the one eligible top-level Kotlin function its explicit import or package selects in the explicit closed JVM root (ADR 023 rule 2)";
const receiver_call_fact = "the call on an unrefined parameter names the one eligible zero-parameter member of the ordinary final Kotlin class its explicitly written type selects in the explicit closed JVM root, with no runtime dispatch claim (ADR 023 rule 3)";

fn resolveCall(
    call: ts.Node,
    callee: Callee,
    member_context: bool,
    top_level: ?TopLevelCalls,
    nested_callable: bool,
    this_unrefined: bool,
    scope: *const ScopeCalls,
    unit: *const UnitBindings,
    locals: NameSet,
    receivers: *const ReceiverParams,
) CallDecision {
    switch (callee.shape) {
        .navigation => {
            if (!member_context and !nested_callable and top_level != null) {
                if (callee.receiver) |name| {
                    if (receivers.types.get(name)) |type_name| return resolveReceiverCall(call, callee, type_name, this_unrefined);
                }
            }
            return .{ .unresolved = "Kotlin navigation or safe call has an unestablished receiver" };
        },
        .computed => return .{ .unresolved = "Kotlin call has a computed callee" },
        .labeled_self => return .{ .unresolved = "Kotlin call uses a labeled this receiver" },
        .bare, .self => {},
    }
    if (nested_callable) return .{ .unresolved = "Kotlin call is inside a lambda, anonymous function, or local function declaration" };
    if (!member_context) {
        const top = top_level orelse return .{ .unresolved = "Kotlin call in a top-level function has no established member receiver" };
        if (callee.shape != .bare) return .{ .unresolved = "Kotlin call in a top-level function has no established member receiver" };
        return resolveTopLevelCall(call, callee, top, locals);
    }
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

/// ADR 023 rule 2 for bare `f()` directly in a covered top-level function's
/// body: the call's own syntax and the caller's local bindings are settled
/// here, and the explicit-import and package levels by the context.
fn resolveTopLevelCall(call: ts.Node, callee: Callee, top: TopLevelCalls, locals: NameSet) CallDecision {
    if (topLevelCallBlocker(call)) |reason| return .{ .unresolved = reason };
    if (locals.contains(callee.name)) return .{ .unresolved = "a local Kotlin binding competes for this name" };
    const answer = top.context.callAnswer(callee.name) orelse
        return .{ .unresolved = "the analysis context did not settle this Kotlin call name" };
    return switch (answer) {
        .local => |declared| if (top.functions.get(declared)) |found|
            if (found) |index| .{ .top_level = .{ .local = index } } else .{ .unresolved = "the Kotlin function this unit declares under the name is outside the covered declaration slice" }
        else
            .{ .unresolved = "the Kotlin function this unit declares under the name is outside the covered declaration slice" },
        .external => |target| .{ .top_level = .{ .external = target } },
        .unresolved => |reason| .{ .unresolved = reason },
    };
}

/// ADR 023 rule 3 for `r.m()` directly in a covered top-level function's
/// body, where `r` is one of its `ReceiverParams`: the call's syntax and
/// the receiver's refinement are settled here, the type and member by the
/// context.
fn resolveReceiverCall(call: ts.Node, callee: Callee, type_name: []const u8, unrefined: bool) CallDecision {
    if (topLevelCallBlocker(call)) |reason| return .{ .unresolved = reason };
    if (!unrefined) return .{ .unresolved = "the Kotlin parameter receiver may be refined or read before this call" };
    return .{ .receiver_query = .{ .type_name = type_name, .member = callee.name } };
}

/// Replaces a `receiver_query` with the context's answer, or, while
/// `receiverCallQueries` collects, records the query.
fn settleReceiver(
    decision: CallDecision,
    top: TopLevelCalls,
    collector: ?*std.ArrayList(ReceiverQuery),
    gpa: Allocator,
) !CallDecision {
    const query = switch (decision) {
        .receiver_query => |query| query,
        else => return decision,
    };
    if (collector) |queries| {
        for (queries.items) |seen| {
            if (eql(u8, seen.type_name, query.type_name) and eql(u8, seen.member, query.member)) break;
        } else try queries.append(gpa, query);
        return .{ .unresolved = "collected for the analysis context" };
    }
    const answer = top.context.receiverAnswer(query) orelse
        return .{ .unresolved = "the analysis context did not settle this Kotlin call on a parameter" };
    return switch (answer) {
        .local => |declared| if (top.methods.find(declared.owner, declared.member)) |index|
            .{ .receiver = .{ .local = index } }
        else
            .{ .unresolved = "the Kotlin method this unit declares under the name is outside the covered declaration slice" },
        .external => |target| .{ .receiver = .{ .external = target } },
        .unresolved => |reason| .{ .unresolved = reason },
    };
}

/// Why the syntax of the bare call `call` keeps it out of ADR 023 rule 2,
/// or `null` when only its name is left to settle. `topLevelCallQueries`
/// asks the context only about the calls this admits.
fn topLevelCallBlocker(call: ts.Node) ?[]const u8 {
    if (child(call, "type_arguments") != null) return "Kotlin call passes explicit type arguments";
    if (child(call, "annotated_lambda") != null) return "Kotlin call passes a trailing lambda";
    if (child(call, "value_arguments")) |args| {
        if (child(args, "value_argument") != null) return "Kotlin call passes value arguments whose types are unverified";
    }
    return null;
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
        .top_level => |target| {
            relationship.target = target;
            relationship.resolution = .{ .fact = .{ .method = top_level_call_fact } };
        },
        .receiver => |target| {
            relationship.target = target;
            relationship.resolution = .{ .fact = .{ .method = receiver_call_fact } };
        },
        .receiver_query => unreachable,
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
    top_level: ?TopLevelCalls,
    scope: *const ScopeCalls,
    unit: *const UnitBindings,
    source: []const u8,
    unsupported: *Unsupported,
    /// Set by `receiverCallQueries`: the walk then records the rule 3
    /// queries it reaches and emits nothing.
    collector: ?*std.ArrayList(ReceiverQuery),
) !void {
    const body = child(from.node, "function_body") orelse return;
    var locals = if (member_context or top_level != null) try collectLocalBindings(builder.gpa, from.node, source) else NameSet.empty;
    defer locals.deinit(builder.gpa);
    var receivers = if (!member_context and top_level != null) try ReceiverParams.collect(builder.gpa, from.node, source) else ReceiverParams{};
    defer receivers.deinit(builder.gpa);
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

    // In a method, whether `this` is proven unrefined (ADR 017 condition 7).
    // In a top-level function with rule 3 receivers, whether every parameter
    // is (ADR 023 rule 3): its parameters are not safe locals, so reading
    // any of them, as `r == other`, `r as T` or `f(r)` do, ends the proof,
    // and so does every call, with or without an answer, so the walk never
    // depends on what the context settled.
    var this_unrefined = member_context or receivers.types.count() > 0;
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
                        const decision = resolveCall(node, callee, member_context, null, frame.nested_callable, false, scope, unit, locals, &receivers);
                        if (collector == null) try emitCall(builder, from.index.?, node, callee, decision);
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
                        const decision = resolveCall(node, callee, member_context, null, true, false, scope, unit, locals, &receivers);
                        if (collector == null) try emitCall(builder, from.index.?, node, callee, decision);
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
                        const decision = if (top_level) |top|
                            try settleReceiver(resolveCall(node, callee, member_context, top_level, false, this_unrefined, scope, unit, locals, &receivers), top, collector, builder.gpa)
                        else
                            resolveCall(node, callee, member_context, top_level, false, this_unrefined, scope, unit, locals, &receivers);
                        if (collector == null) try emitCall(builder, from.index.?, node, callee, decision);
                        switch (decision) {
                            .local => |target| {
                                if (target.may_have_contract) this_unrefined = false;
                                continue;
                            },
                            // A zero-argument call without a lambda has
                            // nothing left to visit. Whether or not the
                            // context settled it, the call ends a rule 3
                            // proof, so the walk is the same either way.
                            .top_level => {
                                this_unrefined = false;
                                continue;
                            },
                            .receiver_query => unreachable,
                            // Walked as the unresolved navigation it would
                            // otherwise be: the receiver is read after it.
                            .receiver, .unresolved => {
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
    const unit: contract.SourceUnit = .{ .id = @fromBackingInt(@intCast(1)), .path = "Sample.kt", .language = .kotlin, .bytes = source };
    var builder = contract.BatchBuilder.init(testing.allocator, unit.id, capabilities);
    errdefer builder.deinit();
    try analyze(&builder, .{ .unit = unit }, tree, .empty);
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

fn testInventory(source: []const u8) !kotlin_scope.UnitInventory {
    var parser = try ts.Parser.init(grammar);
    defer parser.deinit();
    var tree = try parser.parse(source, null);
    defer tree.deinit();
    return extractUnitInventory(testing.allocator, tree.root(), source);
}

test "Kotlin inventory captures empty surfaces, blockers, and final-class eligibility" {
    var empty_inv = try testInventory("/* header comment */\npackage sample.empty\n");
    defer empty_inv.deinit(testing.allocator);
    try testing.expect(empty_inv.parse_clean);
    try testing.expect(!empty_inv.opens_scope);
    try testing.expect(!empty_inv.opens_package);
    try testing.expectEqualStrings("sample.empty", empty_inv.package);
    try testing.expect(empty_inv.isEmptySurface());

    var file_annot_inv = try testInventory("@file:Suppress(\"UNUSED\")\npackage sample.annot\n");
    defer file_annot_inv.deinit(testing.allocator);
    try testing.expect(file_annot_inv.parse_clean);
    try testing.expect(!file_annot_inv.opens_package);
    try testing.expect(file_annot_inv.isEmptySurface());

    var broken_inv = try testInventory("package sample.broken\nclass {\n");
    defer broken_inv.deinit(testing.allocator);
    try testing.expect(!broken_inv.parse_clean);
    try testing.expect(broken_inv.opens_scope);

    var lib_inv = try testInventory(
        \\package sample.lib
        \\final class Token {
        \\    fun value(): String = "ok"
        \\    internal fun internalValue(): String = "int"
        \\    private fun secret(): String = "priv"
        \\    fun dup(): String = "0"
        \\    fun dup(x: Int): String = "1"
        \\    suspend fun susp(): String = "s"
        \\    fun <X> gen(): String = "g"
        \\    @Deprecated("x") fun ann(): String = "a"
        \\}
        \\open class OpenBox {
        \\    fun value(): String = "open"
        \\}
        \\data class DataBox(val x: Int) {
        \\    fun value(): String = "data"
        \\}
        \\class WithCompanion {
        \\    companion object {
        \\        fun h() = "h"
        \\    }
        \\    fun value() = "c"
        \\}
        \\class WithNested {
        \\    class Inner
        \\    fun value() = "n"
        \\}
        \\class WithSuper : Iface {
        \\    fun value() = "s"
        \\}
        \\private class HiddenType {
        \\    fun value() = "p"
        \\}
        \\interface Iface
        \\object Obj
        \\enum class Kind { A }
        \\annotation class Marker
        \\typealias TokenAlias = Token
        \\fun top(): String = "t"
        \\internal fun internalTop(): String = "it"
        \\private fun privTop(): String = "pt"
        \\fun ov(): String = "o0"
        \\fun ov(x: Int): String = "o1"
        \\val compProp: Int = 1
        \\fun Token.ext(): String = "ext"
        \\
    );
    defer lib_inv.deinit(testing.allocator);
    try testing.expect(lib_inv.parse_clean);
    try testing.expect(!lib_inv.opens_scope);
    try testing.expect(!lib_inv.opens_package);
    try testing.expectEqualStrings("sample.lib", lib_inv.package);

    const token_type = lib_inv.findType("Token").?;
    try testing.expect(token_type.eligible);
    try testing.expect(token_type.ordinary_final_class);

    const token_class = lib_inv.findClass("Token").?;
    try testing.expect(token_class.ordinary_final_class);
    try testing.expect(token_class.members_complete);
    try testing.expect(token_class.findMember("value").?.eligible);
    try testing.expect(token_class.findMember("internalValue").?.eligible);
    try testing.expect(!token_class.findMember("secret").?.eligible);
    try testing.expect(!token_class.findMember("dup").?.eligible);
    try testing.expect(!token_class.findMember("susp").?.eligible);
    try testing.expect(!token_class.findMember("gen").?.eligible);
    try testing.expect(!token_class.findMember("ann").?.eligible);

    try testing.expect(!lib_inv.findType("OpenBox").?.ordinary_final_class);
    try testing.expect(lib_inv.findType("OpenBox").?.eligible);
    try testing.expect(!lib_inv.findType("DataBox").?.ordinary_final_class);
    try testing.expect(!lib_inv.findType("WithCompanion").?.ordinary_final_class);
    try testing.expect(!lib_inv.findType("WithNested").?.ordinary_final_class);
    try testing.expect(!lib_inv.findType("WithSuper").?.ordinary_final_class);
    try testing.expect(!lib_inv.findType("HiddenType").?.eligible);
    try testing.expect(lib_inv.findType("Iface").?.eligible);
    try testing.expect(lib_inv.findType("Obj").?.eligible);
    try testing.expect(!lib_inv.findType("Kind").?.eligible);
    try testing.expect(!lib_inv.findType("Marker").?.eligible);
    try testing.expect(!lib_inv.findType("TokenAlias").?.eligible);

    var seen_top = false;
    var seen_ov = false;
    var seen_priv = false;
    var seen_prop = false;
    var seen_ext = false;
    for (lib_inv.callables) |c| {
        if (eql(u8, c.name, "top")) {
            seen_top = true;
            try testing.expect(c.eligible);
        } else if (eql(u8, c.name, "ov")) {
            seen_ov = true;
            try testing.expect(!c.eligible);
        } else if (eql(u8, c.name, "privTop")) {
            seen_priv = true;
            try testing.expect(!c.eligible);
        } else if (eql(u8, c.name, "compProp")) {
            seen_prop = true;
            try testing.expect(!c.eligible);
        } else if (eql(u8, c.name, "ext")) {
            seen_ext = true;
            try testing.expect(!c.eligible);
        }
    }
    try testing.expect(seen_top and seen_ov and seen_priv and seen_prop and seen_ext);
}

fn testScopedBatch(source: []const u8, context: Context) !contract.BatchBuilder {
    var parser = try ts.Parser.init(.kotlin);
    defer parser.deinit();
    var tree = try parser.parse(source, null);
    defer tree.deinit();
    const unit: contract.SourceUnit = .{ .id = @fromBackingInt(@intCast(1)), .path = "Sample.kt", .language = .kotlin, .bytes = source };
    var builder = contract.BatchBuilder.init(testing.allocator, unit.id, capabilities);
    errdefer builder.deinit();
    try analyze(&builder, .{ .unit = unit }, tree, context);
    return builder;
}

/// The `REFERENCES` drafts whose evidence text is `written`.
fn referencesWritten(builder: contract.BatchBuilder, written: []const u8, out: *std.ArrayList(contract.DraftRelationship)) !void {
    for (builder.relationships.items) |relationship| {
        if (relationship.kind != .references) continue;
        if (eql(u8, relationship.evidence.text, written)) try out.append(testing.allocator, relationship);
    }
}

test "Kotlin signature types resolve T and T? alike and leave shadowing names to local syntax" {
    const source =
        \\package app
        \\
        \\fun plain(p: Pixel): Pixel? = p
        \\
        \\fun <Pixel> shadowed(p: Pixel?): Pixel = p!!
        \\
        \\fun skipped(a: List<Pixel>, b: lib.Pixel, c: Pixel??, d: () -> Pixel) {}
        \\
        \\class Holder<Q> {
        \\    class Nested
        \\    companion object {
        \\        class FromCompanion
        \\    }
        \\    fun owned(a: Q, b: Nested, c: FromCompanion?, d: Local): Pixel = Pixel()
        \\}
        \\
        \\class Local
    ;
    const pixel: contract.ExternalTarget = .{ .entity = @fromBackingInt(@intCast(41)), .provider = @fromBackingInt(@intCast(7)) };
    const answers = [_]TypeResolution{
        .{ .owner = "", .name = "Pixel", .answer = .{ .external = pixel } },
        .{ .owner = "Holder", .name = "Pixel", .answer = .{ .external = pixel } },
        .{ .owner = "Holder", .name = "Local", .answer = .{ .local = "Local" } },
        // Local syntax must win even where the context would answer.
        .{ .owner = "Holder", .name = "Nested", .answer = .{ .external = pixel } },
        .{ .owner = "Holder", .name = "Q", .answer = .{ .external = pixel } },
    };
    var batch = try testScopedBatch(source, .{
        .scoped = true,
        .types = &answers,
        .dependencies = &.{.{ .provider = @fromBackingInt(@intCast(7)), .reason = "test provider" }},
    });
    defer batch.deinit();

    var found: std.ArrayList(contract.DraftRelationship) = .empty;
    defer found.deinit(testing.allocator);

    // `Pixel` and `Pixel?` reach one declaration; the evidence keeps `?`.
    try referencesWritten(batch, "Pixel", &found);
    try referencesWritten(batch, "Pixel?", &found);
    var external: usize = 0;
    var shadowed: usize = 0;
    for (found.items) |relationship| switch (relationship.target) {
        .external => |target| {
            try testing.expectEqual(pixel.entity, target.entity);
            try testing.expect(relationship.resolution.isFact());
            external += 1;
        },
        .designator => |designator| {
            try testing.expectEqualStrings("Pixel", designator.name);
            try testing.expect(std.mem.indexOf(u8, relationship.resolution.unresolved.explanation, "type parameter of this Kotlin callable") != null);
            shadowed += 1;
        },
        .local => return error.TestUnexpectedResult,
    };
    // plain: `Pixel`, `Pixel?`; owned: return `Pixel`.
    try testing.expectEqual(@as(usize, 3), external);
    // shadowed: `Pixel?` and `Pixel`, both the type parameter.
    try testing.expectEqual(@as(usize, 2), shadowed);

    found.clearRetainingCapacity();
    try referencesWritten(batch, "Nested", &found);
    try referencesWritten(batch, "FromCompanion?", &found);
    try testing.expectEqual(@as(usize, 2), found.items.len);
    for (found.items) |relationship| {
        try testing.expect(std.mem.indexOf(u8, relationship.resolution.unresolved.explanation, "nested in the enclosing Kotlin type or its companion") != null);
    }
    found.clearRetainingCapacity();
    try referencesWritten(batch, "Q", &found);
    try testing.expectEqual(@as(usize, 1), found.items.len);
    try testing.expect(std.mem.indexOf(u8, found.items[0].resolution.unresolved.explanation, "type parameter of the enclosing Kotlin type") != null);

    // A type the unit declares is a local target.
    found.clearRetainingCapacity();
    try referencesWritten(batch, "Local", &found);
    try testing.expectEqual(@as(usize, 1), found.items.len);
    try testing.expect(found.items[0].target == .local);

    // Generic, qualified, doubly nullable and function types record nothing.
    for ([_][]const u8{ "List<Pixel>", "lib.Pixel", "Pixel??", "() -> Pixel" }) |written| {
        found.clearRetainingCapacity();
        try referencesWritten(batch, written, &found);
        try testing.expectEqual(@as(usize, 0), found.items.len);
    }
    try testing.expectEqual(@as(usize, 1), batch.dependencies.items.len);

    // Outside an explicit closed root nothing is recorded.
    var unscoped = try testBatch(source);
    defer unscoped.deinit();
    for (unscoped.relationships.items) |relationship| {
        try testing.expect(relationship.kind != .references);
    }
}

test "Kotlin inventory records nested classifiers and the superclass candidates a subclass inherits from" {
    var inv = try testInventory(
        \\package app
        \\
        \\import lib.Base as Root
        \\import lib.Other
        \\import lib.Other
        \\
        \\open class Holder : Root(), Iface {
        \\    class Nested
        \\    object Single
        \\    interface Shape
        \\    companion object Named {
        \\        class Hidden
        \\    }
        \\}
        \\
        \\class Secondary : Plain, Iface by impl {
        \\    constructor() : super()
        \\}
        \\
        \\class Ambiguous : Other()
        \\
        \\class Qualified : lib.Base()
        \\
        \\object Single : Plain()
        \\
        \\interface Iface : Root
    );
    defer inv.deinit(testing.allocator);

    const holder = inv.findType("Holder").?;
    try testing.expectEqual(@as(usize, 4), holder.nested_names.len);
    for ([_][]const u8{ "Nested", "Single", "Shape", "Named" }) |name| try testing.expect(holder.declaresNested(name));
    // A companion's own nested classifiers are not inherited.
    try testing.expect(!holder.declaresNested("Hidden"));
    try testing.expect(holder.superclasses_known);
    try testing.expectEqual(@as(usize, 1), holder.superclasses.len);
    try testing.expectEqualStrings("Root", holder.superclasses[0].name);
    try testing.expectEqualStrings("lib", holder.superclasses[0].import_package.?);
    try testing.expectEqualStrings("Base", holder.superclasses[0].import_name.?);

    // Secondary constructors only: a bare supertype may be the superclass.
    const secondary = inv.findType("Secondary").?;
    try testing.expectEqual(@as(usize, 1), secondary.superclasses.len);
    try testing.expectEqualStrings("Plain", secondary.superclasses[0].name);
    try testing.expect(secondary.superclasses[0].import_package == null);

    try testing.expect(!inv.findType("Ambiguous").?.superclasses_known);
    try testing.expect(!inv.findType("Qualified").?.superclasses_known);
    try testing.expectEqual(@as(usize, 0), inv.findType("Iface").?.superclasses.len);
}

test "Kotlin records a same-unit alias target by the selected declaration, not by the spelling" {
    // `kotlinc-jvm 2.4.21` selects `demo.Pixel` for both types, with or
    // without the class `Alias` (Plan 026 Stage 2 review P1).
    const source =
        \\package demo
        \\
        \\import demo.Pixel as Alias
        \\
        \\class Pixel
        \\class Alias
        \\
        \\fun aliased(x: Alias?): Alias? = x
    ;
    const answers = [_]TypeResolution{.{ .owner = "", .name = "Alias", .answer = .{ .local = "Pixel" } }};
    var batch = try testScopedBatch(source, .{ .scoped = true, .types = &answers });
    defer batch.deinit();

    var pixel: ?u32 = null;
    for (batch.entities.items, 0..) |entity, index| {
        if (eql(u8, entity.identity.name.?, "Pixel")) pixel = @intCast(index);
    }
    var found: std.ArrayList(contract.DraftRelationship) = .empty;
    defer found.deinit(testing.allocator);
    try referencesWritten(batch, "Alias?", &found);
    try testing.expectEqual(@as(usize, 2), found.items.len);
    for (found.items) |relationship| {
        try testing.expect(relationship.resolution.isFact());
        try testing.expectEqual(pixel.?, relationship.target.local);
    }
}

/// The `CALLS` drafts from the definition named `from` whose evidence text is
/// `written`.
fn callsWritten(builder: contract.BatchBuilder, from: []const u8, written: []const u8, out: *std.ArrayList(contract.DraftRelationship)) !void {
    for (builder.relationships.items) |relationship| {
        if (relationship.kind != .calls) continue;
        if (!eql(u8, relationship.evidence.text, written)) continue;
        const source = builder.entities.items[relationship.source.entity];
        if (eql(u8, source.identity.name.?, from)) try out.append(testing.allocator, relationship);
    }
}

fn expectOneCall(builder: contract.BatchBuilder, from: []const u8, written: []const u8, reason: ?[]const u8) !contract.DraftRelationship {
    var found: std.ArrayList(contract.DraftRelationship) = .empty;
    defer found.deinit(testing.allocator);
    try callsWritten(builder, from, written, &found);
    errdefer std.debug.print("call {s} in {s}\n", .{ written, from });
    try testing.expectEqual(@as(usize, 1), found.items.len);
    const relationship = found.items[0];
    if (reason) |fragment| {
        try testing.expect(relationship.target == .designator);
        const explanation = relationship.resolution.unresolved.explanation;
        if (std.mem.indexOf(u8, explanation, fragment) == null) {
            std.debug.print("reason: {s}\n", .{explanation});
            return error.TestUnexpectedResult;
        }
    }
    return relationship;
}

test "Kotlin top-level calls take a context answer only for a bare zero-argument call in the function body" {
    const source =
        \\package app
        \\
        \\fun direct() = work()
        \\fun typed() = work<Int>()
        \\fun trailing() = work { }
        \\fun argued() = work(1)
        \\fun nested() = run { work() }
        \\fun localFun(): String {
        \\    fun work() = "inner"
        \\    return work()
        \\}
        \\fun param(work: () -> String) = work()
        \\fun same() = helper()
        \\fun helper() = "h"
        \\fun unsettled() = other()
        \\class Box {
        \\    fun member() = work()
        \\}
    ;
    const work: contract.ExternalTarget = .{ .entity = @fromBackingInt(@intCast(41)), .provider = @fromBackingInt(@intCast(7)) };
    const answers = [_]CallResolution{
        .{ .name = "work", .answer = .{ .external = work } },
        .{ .name = "helper", .answer = .{ .local = "helper" } },
        .{ .name = "run", .answer = .{ .unresolved = "test: the library may supply run" } },
    };
    var batch = try testScopedBatch(source, .{
        .scoped = true,
        .calls = &answers,
        .dependencies = &.{.{ .provider = @fromBackingInt(@intCast(7)), .reason = "test provider" }},
    });
    defer batch.deinit();

    const direct = try expectOneCall(batch, "direct", "work", null);
    try testing.expectEqual(work.entity, direct.target.external.entity);
    try testing.expect(std.mem.indexOf(u8, direct.resolution.fact.method, "ADR 023 rule 2") != null);
    _ = try expectOneCall(batch, "typed", "work", "explicit type arguments");
    _ = try expectOneCall(batch, "trailing", "work", "trailing lambda");
    _ = try expectOneCall(batch, "argued", "work", "value arguments");
    _ = try expectOneCall(batch, "nested", "work", "inside a lambda");
    // The call's own syntax is checked before any context answer.
    _ = try expectOneCall(batch, "nested", "run", "trailing lambda");
    _ = try expectOneCall(batch, "localFun", "work", "local Kotlin binding competes");
    _ = try expectOneCall(batch, "param", "work", "local Kotlin binding competes");
    const same = try expectOneCall(batch, "same", "helper", null);
    try testing.expect(same.target == .local);
    try testing.expectEqualStrings("helper", batch.entities.items[same.target.local].identity.name.?);
    _ = try expectOneCall(batch, "unsettled", "other", "did not settle");
    // A method keeps the ADR 017 member rule.
    const member = try expectOneCall(batch, "member", "work", null);
    try testing.expect(member.target == .designator);

    // Outside a closed root every top-level call keeps the ADR 017 reason.
    var plain = try testScopedBatch(source, Context.empty);
    defer plain.deinit();
    for ([_][2][]const u8{ .{ "direct", "work" }, .{ "typed", "work" }, .{ "same", "helper" }, .{ "localFun", "work" } }) |site| {
        _ = try expectOneCall(plain, site[0], site[1], "no established member receiver");
    }
    try testing.expectEqual(@as(usize, 0), plain.dependencies.items.len);
}

test "Kotlin top-level call queries name only the calls rule 2 consults" {
    // Each name the context settles is a lookup and may become a provider
    // dependency (Plan 026 Stage 3 review P2), so a call the frontend
    // leaves unresolved on its own syntax or scope contributes none.
    const source =
        \\package app
        \\
        \\fun direct() = work()
        \\fun typed() = typedCall<Int>()
        \\fun trailing() = trailingCall { }
        \\fun fragment() = fragmentCall() { }
        \\fun curried() = maker()() { }
        \\fun argued() = arguedCall(inner())
        \\fun nested() = run { lambdaCall() }
        \\fun anonymous() = fun() = anonCall()
        \\fun localFun(): String {
        \\    fun shadowed() = "inner"
        \\    return shadowed()
        \\}
        \\fun param(byParam: () -> String) = byParam()
        \\fun obj() = object {
        \\    fun m() = objectCall()
        \\}
        \\fun annotated() = @Tag(annotationCall()) tagged()
        \\fun same() = helper()
        \\fun helper() = "h"
        \\fun String.ext() = extensionCall()
        \\class Box {
        \\    fun member() = memberCall()
        \\}
    ;
    var parser = try ts.Parser.init(.kotlin);
    defer parser.deinit();
    var tree = try parser.parse(source, null);
    defer tree.deinit();
    try testing.expect(!tree.root().hasError());
    const names = try topLevelCallQueries(testing.allocator, tree.root(), source);
    defer testing.allocator.free(names);
    // `maker()()` with a trailing lambda: the frontend asks about `maker`.
    const expected = [_][]const u8{ "work", "maker", "inner", "tagged", "helper" };
    errdefer for (names) |name| std.debug.print("query: {s}\n", .{name});
    try testing.expectEqual(expected.len, names.len);
    for (expected) |name| {
        for (names) |query| {
            if (eql(u8, query, name)) break;
        } else return error.TestUnexpectedResult;
    }

    // The frontend asks about exactly these: with an answer for each, no
    // covered call falls back to "did not settle".
    const work: contract.ExternalTarget = .{ .entity = @fromBackingInt(@intCast(41)), .provider = @fromBackingInt(@intCast(7)) };
    var answers: [expected.len]CallResolution = undefined;
    for (expected, &answers) |name, *answer| answer.* = .{ .name = name, .answer = .{ .external = work } };
    var batch = try testScopedBatch(source, .{ .scoped = true, .calls = &answers });
    defer batch.deinit();
    for (batch.relationships.items) |relationship| {
        if (relationship.kind != .calls or relationship.target != .designator) continue;
        errdefer std.debug.print("unsettled: {s}\n", .{relationship.evidence.text});
        try testing.expect(std.mem.indexOf(u8, relationship.resolution.unresolved.explanation, "did not settle") == null);
    }
    for ([_][2][]const u8{ .{ "direct", "work" }, .{ "argued", "inner" }, .{ "annotated", "tagged" } }) |site| {
        const call = try expectOneCall(batch, site[0], site[1], null);
        try testing.expect(call.target == .external);
    }
}

test "Kotlin context queries skip the callables a collision withholds" {
    // Plan 026 Stage 3 independent review P2: `analyzeScope` withholds
    // callables whose normalized signatures collide, and types whose names
    // collide with their methods, so none of them may ask the context and
    // become a provider dependency. Their covered neighbors still ask.
    const source =
        \\package app
        \\
        \\open class Left
        \\open class Right
        \\fun <T : Left> routed(value: T, token: Hidden): String = withheldCall()
        \\fun <T : Right> routed(value: T, token: Hidden): String = withheldCall()
        \\fun direct(token: Shown): String = coveredCall()
        \\class Holder {
        \\    fun <T : Left> m(value: T, token: MemberHidden) = 1
        \\    fun <T : Right> m(value: T, token: MemberHidden) = 2
        \\    fun fine(token: MemberShown) = 3
        \\}
        \\class Twin {
        \\    fun twin(token: TwinType) = 4
        \\}
        \\class Twin
    ;
    var parser = try ts.Parser.init(.kotlin);
    defer parser.deinit();
    var tree = try parser.parse(source, null);
    defer tree.deinit();
    try testing.expect(!tree.root().hasError());

    const calls = try topLevelCallQueries(testing.allocator, tree.root(), source);
    defer testing.allocator.free(calls);
    errdefer for (calls) |name| std.debug.print("call query: {s}\n", .{name});
    try testing.expectEqual(@as(usize, 1), calls.len);
    try testing.expectEqualStrings("coveredCall", calls[0]);

    const types = try signatureTypeQueries(testing.allocator, tree.root(), source);
    defer testing.allocator.free(types);
    errdefer for (types) |query| std.debug.print("type query: {s}.{s}\n", .{ query.owner, query.name });
    for (types) |query| {
        for ([_][]const u8{ "Hidden", "MemberHidden", "TwinType" }) |withheld| {
            try testing.expect(!eql(u8, query.name, withheld));
        }
    }
    for ([_][2][]const u8{ .{ "", "Shown" }, .{ "Holder", "MemberShown" } }) |covered| {
        for (types) |query| {
            if (eql(u8, query.owner, covered[0]) and eql(u8, query.name, covered[1])) break;
        } else return error.TestUnexpectedResult;
    }
}

test "Kotlin rule 3 asks about and settles a call only on an unrefined typed parameter" {
    // ADR 023 rule 3: each case writes its own member name, so the query
    // set shows which calls reach the context.
    const source =
        \\package app
        \\
        \\import lib.Token
        \\
        \\class Local {
        \\    fun ping(): String = "p"
        \\}
        \\
        \\fun direct(t: Token): String = t.value()
        \\fun local(l: Local): String = l.ping()
        \\fun nullable(t: Token?): String? = t?.nul()
        \\fun shadowed(t: Token): String {
        \\    val t = Local()
        \\    return t.shadow()
        \\}
        \\fun <T> generic(t: T): String = t.gen()
        \\fun vararged(vararg t: Token): String = t.vary()
        \\fun annotatedParam(@Tag t: Token): String = t.tagged()
        \\fun defaulted(t: Token, n: Int = 1): String = t.dflt()
        \\fun cast(t: Token): String {
        \\    t as Any
        \\    return t.cast()
        \\}
        \\fun equality(t: Token, o: Any): String = if (t == o) t.eq() else ""
        \\fun second(t: Token): String = t.first() + t.second()
        \\fun afterCall(t: Token): String {
        \\    helper()
        \\    return t.after()
        \\}
        \\fun lambda(t: Token): String = run { t.lam() }
        \\fun typed(t: Token): String = t.typed<String>()
        \\fun trailing(t: Token): String = t.trail() { }
        \\fun argued(t: Token): String = t.arg(1)
        \\fun branch(t: Token, flag: Boolean): String {
        \\    if (flag) { }
        \\    return t.branch()
        \\}
        \\fun branchSafe(t: Token): String {
        \\    val ok = true
        \\    if (ok) { } else { }
        \\    return t.safe()
        \\}
        \\fun looped(t: Token): String {
        \\    while (false) { }
        \\    return t.loop()
        \\}
        \\fun helper() {}
    ;
    var parser = try ts.Parser.init(.kotlin);
    defer parser.deinit();
    var tree = try parser.parse(source, null);
    defer tree.deinit();
    try testing.expect(!tree.root().hasError());

    const queries = try receiverCallQueries(testing.allocator, tree.root(), source);
    defer testing.allocator.free(queries);
    errdefer for (queries) |query| std.debug.print("query: {s}.{s}\n", .{ query.type_name, query.member });
    const expected = [_]ReceiverQuery{
        .{ .type_name = "Token", .member = "value" },
        .{ .type_name = "Local", .member = "ping" },
        .{ .type_name = "Token", .member = "first" },
        .{ .type_name = "Token", .member = "safe" },
    };
    try testing.expectEqual(expected.len, queries.len);
    for (expected) |want| {
        for (queries) |query| {
            if (eql(u8, query.type_name, want.type_name) and eql(u8, query.member, want.member)) break;
        } else return error.TestUnexpectedResult;
    }

    // The frontend reads exactly these answers: none of its calls on a
    // parameter falls back to "did not settle". (`Local()` is a rule 2 name
    // this test leaves unanswered.)
    const value: contract.ExternalTarget = .{ .entity = @fromBackingInt(@intCast(41)), .provider = @fromBackingInt(@intCast(7)) };
    const answers = [_]ReceiverResolution{
        .{ .query = expected[0], .answer = .{ .external = value } },
        .{ .query = expected[1], .answer = .{ .local = .{ .owner = "Local", .member = "ping" } } },
        .{ .query = expected[2], .answer = .{ .external = value } },
        .{ .query = expected[3], .answer = .{ .unresolved = "settled as unresolved by the context" } },
    };
    // `helper()` settles under rule 2, and still ends the proof for `after`.
    const helper = [_]CallResolution{.{ .name = "helper", .answer = .{ .local = "helper" } }};
    var batch = try testScopedBatch(source, .{ .scoped = true, .calls = &helper, .receiver_calls = &answers });
    defer batch.deinit();
    for (batch.relationships.items) |relationship| {
        if (relationship.kind != .calls or relationship.target != .designator) continue;
        errdefer std.debug.print("unsettled: {s}\n", .{relationship.evidence.text});
        try testing.expect(std.mem.indexOf(u8, relationship.resolution.unresolved.explanation, "did not settle this Kotlin call on a parameter") == null);
    }

    const direct = try expectOneCall(batch, "direct", "value", null);
    try testing.expect(direct.target == .external);
    try testing.expectEqualStrings(receiver_call_fact, direct.resolution.fact.method);
    const first = try expectOneCall(batch, "second", "first", null);
    try testing.expect(first.target == .external);
    const local = try expectOneCall(batch, "local", "ping", null);
    try testing.expect(local.target == .local);
    const ping = batch.entities.items[local.target.local];
    try testing.expectEqualStrings("ping", ping.identity.name.?);
    try testing.expectEqualStrings("Local", ping.identity.container_path[0]);
    _ = try expectOneCall(batch, "branchSafe", "safe", "settled as unresolved by the context");

    for ([_][3][]const u8{
        .{ "nullable", "nul", "unestablished receiver" },
        .{ "shadowed", "shadow", "unestablished receiver" },
        .{ "generic", "gen", "unestablished receiver" },
        .{ "vararged", "vary", "unestablished receiver" },
        .{ "annotatedParam", "tagged", "unestablished receiver" },
        .{ "defaulted", "dflt", "unestablished receiver" },
        .{ "cast", "cast", "may be refined or read before this call" },
        .{ "equality", "eq", "may be refined or read before this call" },
        .{ "second", "second", "may be refined or read before this call" },
        .{ "afterCall", "after", "may be refined or read before this call" },
        .{ "lambda", "lam", "unestablished receiver" },
        .{ "typed", "typed", "passes explicit type arguments" },
        .{ "trailing", "trail", "passes a trailing lambda" },
        .{ "argued", "arg", "passes value arguments" },
        .{ "branch", "branch", "may be refined or read before this call" },
        .{ "looped", "loop", "may be refined or read before this call" },
    }) |case| _ = try expectOneCall(batch, case[0], case[1], case[2]);

    // Without a closed root every one of these keeps the ADR 017 reason.
    var plain = try testBatch(source);
    defer plain.deinit();
    _ = try expectOneCall(plain, "direct", "value", "unestablished receiver");
    _ = try expectOneCall(plain, "local", "ping", "unestablished receiver");
}

test "the Kotlin method index is built only for a same-file answer and costs one entry per method" {
    const external: ReceiverAnswer = .{ .external = .{ .entity = @fromBackingInt(@intCast(1)), .provider = @fromBackingInt(@intCast(2)) } };
    const local: ReceiverAnswer = .{ .local = .{ .owner = "Local", .member = "ping" } };
    const query: ReceiverQuery = .{ .type_name = "Local", .member = "ping" };
    const only_external = [_]ReceiverResolution{.{ .query = query, .answer = external }};
    const with_local = [_]ReceiverResolution{ .{ .query = query, .answer = external }, .{ .query = query, .answer = local } };
    // Default indexing, and a closed root whose answers all name another
    // unit, never read the index.
    try testing.expect(!Context.empty.hasLocalReceiverAnswer());
    try testing.expect(!(Context{ .scoped = true, .receiver_calls = &only_external }).hasLocalReceiverAnswer());
    try testing.expect(!(Context{ .receiver_calls = &with_local }).hasLocalReceiverAnswer());
    try testing.expect((Context{ .scoped = true, .receiver_calls = &with_local }).hasLocalReceiverAnswer());

    var names: std.ArrayList([]const u8) = .empty;
    defer {
        for (names.items) |name| testing.allocator.free(name);
        names.deinit(testing.allocator);
    }
    const owners = 240;
    const members = 100;
    for (0..owners) |owner| try names.append(testing.allocator, try std.fmt.allocPrint(testing.allocator, "C{d:0>4}", .{owner}));
    for (0..members) |member| try names.append(testing.allocator, try std.fmt.allocPrint(testing.allocator, "m{d:0>3}", .{member}));

    var disabled: MethodIndex = .{};
    defer disabled.deinit(testing.allocator);
    for (names.items[0..owners]) |owner| {
        for (names.items[owners..], 0..) |member, index| try disabled.add(testing.allocator, owner, member, @intCast(index));
    }
    try testing.expectEqual(0, disabled.entries.count());
    try testing.expectEqual(0, disabled.entries.capacity());

    // One entry per owner and member pair: the same member name under
    // another owner is a separate key, and a second method of one owner
    // under a name leaves that name without a target.
    var enabled: MethodIndex = .{ .enabled = true };
    defer enabled.deinit(testing.allocator);
    for (names.items[0..owners], 0..) |owner, owner_index| {
        for (names.items[owners..], 0..) |member, member_index| {
            try enabled.add(testing.allocator, owner, member, @intCast(owner_index * members + member_index));
        }
    }
    try testing.expectEqual(owners * members, enabled.entries.count());
    try testing.expectEqual(@as(?u32, 0), enabled.find("C0000", "m000"));
    try testing.expectEqual(@as(?u32, 239 * members + 99), enabled.find("C0239", "m099"));
    try testing.expectEqual(@as(?u32, null), enabled.find("C0240", "m000"));
    try testing.expectEqual(@as(?u32, null), enabled.find("C0000m", "000"));
    try enabled.add(testing.allocator, "C0007", "m042", 1);
    try testing.expectEqual(owners * members, enabled.entries.count());
    try testing.expectEqual(@as(?u32, null), enabled.find("C0007", "m042"));
    try testing.expectEqual(@as(?u32, 8 * members + 42), enabled.find("C0008", "m042"));
}
