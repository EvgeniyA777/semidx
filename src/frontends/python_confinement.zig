//! Confinement of Python instances and class objects (Plan 029, rule B).
//!
//! `x.m()` has a static target only while nothing can change which function the
//! lookup finds. This module does not list the ways to change it. It classifies
//! every occurrence of a tracked name by its syntactic position and accepts the
//! positions known to keep the object confined. Every other position is an
//! escape, so an unfamiliar construct withholds a fact instead of passing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ts = @import("semidx_tree_sitter");

const eql = std.mem.eql;

/// Names that decide whether a written builtin is the builtin.
pub const Scope = struct {
    source: []const u8,
    binding_counts: *const std.StringHashMapUnmanaged(u32),
    wildcard: bool,
    locals: []const []const u8 = &.{},

    pub fn isBuiltin(self: Scope, node: ts.Node, name: []const u8) bool {
        if (self.wildcard or !kindIs(node, "identifier")) return false;
        if (!eql(u8, node.text(self.source), name)) return false;
        return !self.binding_counts.contains(name) and !contains(self.locals, name);
    }
};

const Subject = enum { instance, class };

const Use = union(enum) {
    /// The position cannot change or leak the subject.
    neutral,
    /// `subject.a` is assigned or deleted.
    write: []const u8,
    /// `subject.a` is read without being called.
    read: []const u8,
    escape,
};

/// `object` methods, or methods of a closed MRO, that a direct call may reach
/// without handing the instance to unknown code. Other dunder names, such as
/// `__setattr__` and `__reduce__`, are escapes.
const callable_dunders = [_][]const u8{
    "__init__", "__init_subclass__", "__post_init__", "__repr__", "__str__",    "__hash__",
    "__eq__",   "__ne__",            "__len__",       "__iter__", "__next__",   "__getitem__",
    "__call__", "__enter__",         "__exit__",      "__bool__", "__format__",
};

const readable_class_dunders = [_][]const u8{ "__name__", "__qualname__", "__module__", "__doc__" };

fn kindIs(node: ts.Node, name: []const u8) bool {
    return eql(u8, node.kind(), name);
}

fn kindIn(node: ts.Node, names: []const []const u8) bool {
    return contains(names, node.kind());
}

pub fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |item| {
        if (eql(u8, item, name)) return true;
    }
    return false;
}

fn appendUnique(gpa: Allocator, list: *std.ArrayList([]const u8), name: []const u8) Allocator.Error!void {
    if (!contains(list.items, name)) try list.append(gpa, name);
}

fn same(a: ts.Node, b: ts.Node) bool {
    return a.startByte() == b.startByte() and a.endByte() == b.endByte() and eql(u8, a.kind(), b.kind());
}

fn isField(parent: ts.Node, field: []const u8, node: ts.Node) bool {
    const found = parent.childByFieldName(field) orelse return false;
    return same(found, node);
}

pub fn isDunder(name: []const u8) bool {
    return name.len > 4 and std.mem.startsWith(u8, name, "__") and std.mem.endsWith(u8, name, "__");
}

/// Whether a written attribute can be `method` once private names are mangled
/// (`__pick` in class `C` is `_C__pick`).
pub fn namesSameAttribute(written: []const u8, method: []const u8) bool {
    return eql(u8, written, method) or mangles(written, method) or mangles(method, written);
}

fn mangles(full: []const u8, private: []const u8) bool {
    return std.mem.startsWith(u8, private, "__") and !isDunder(private) and
        full.len > private.len and full[0] == '_' and std.mem.endsWith(u8, full, private);
}

/// Depth-first walk that keeps the ancestors of the current node.
const Walk = struct {
    const Item = struct { node: ts.Node, depth: usize };

    gpa: Allocator,
    stack: std.ArrayList(Item) = .empty,
    path: std.ArrayList(ts.Node) = .empty,

    fn init(gpa: Allocator, root: ts.Node) Allocator.Error!Walk {
        var self: Walk = .{ .gpa = gpa };
        try self.stack.append(gpa, .{ .node = root, .depth = 0 });
        return self;
    }

    fn deinit(self: *Walk) void {
        self.stack.deinit(self.gpa);
        self.path.deinit(self.gpa);
    }

    fn next(self: *Walk) Allocator.Error!?ts.Node {
        const item = self.stack.pop() orelse return null;
        self.path.shrinkRetainingCapacity(item.depth);
        try self.path.append(self.gpa, item.node);
        return item.node;
    }

    fn push(self: *Walk, node: ts.Node) Allocator.Error!void {
        try self.stack.append(self.gpa, .{ .node = node, .depth = self.path.items.len });
    }

    fn descend(self: *Walk, node: ts.Node) Allocator.Error!void {
        var index = node.namedChildCount();
        while (index > 0) {
            index -= 1;
            if (node.namedChild(index)) |child| try self.push(child);
        }
    }

    /// Enters a nested function whose parameter hides the tracked name: only the
    /// default values still see the outer binding.
    fn descendDefaults(self: *Walk, node: ts.Node) Allocator.Error!void {
        const parameters = node.childByFieldName("parameters") orelse return;
        var children = parameters.namedChildren();
        while (children.next()) |parameter| {
            if (parameter.childByFieldName("value")) |value| try self.push(value);
        }
    }
};

fn isFunction(node: ts.Node) bool {
    return kindIn(node, &.{ "function_definition", "lambda" });
}

fn parameterName(parameter: ts.Node) ?ts.Node {
    if (kindIs(parameter, "identifier")) return parameter;
    if (parameter.childByFieldName("name")) |name| return name;
    return parameter.namedChild(0);
}

fn bindsParameter(source: []const u8, function: ts.Node, name: []const u8) bool {
    const parameters = function.childByFieldName("parameters") orelse return false;
    var children = parameters.namedChildren();
    while (children.next()) |parameter| {
        var bound = parameterName(parameter) orelse continue;
        while (kindIn(bound, &.{ "list_splat_pattern", "dictionary_splat_pattern" })) {
            bound = bound.namedChild(0) orelse break;
        }
        if (kindIs(bound, "identifier") and eql(u8, bound.text(source), name)) return true;
    }
    return false;
}

/// An identifier that names an attribute or a keyword, not a variable.
fn isLabel(path: []const ts.Node) bool {
    if (path.len < 2) return false;
    const node = path[path.len - 1];
    const parent = path[path.len - 2];
    if (kindIs(parent, "attribute")) return isField(parent, "attribute", node);
    if (kindIs(parent, "keyword_argument")) return isField(parent, "name", node);
    return false;
}

/// Index of the nearest ancestor of `path[at]` that is not a parenthesis.
fn parentIndex(path: []const ts.Node, at: usize) ?usize {
    var index = at;
    while (index > 0) {
        index -= 1;
        if (!kindIs(path[index], "parenthesized_expression")) return index;
    }
    return null;
}

/// Whether `path[at]` is (part of) the target of an assignment, loop, `with`,
/// or `del`.
fn isWriteTarget(path: []const ts.Node, at: usize) bool {
    var index = at;
    while (index > 0) {
        index -= 1;
        const parent = path[index];
        const child = path[index + 1];
        if (kindIn(parent, &.{
            "parenthesized_expression", "pattern_list",      "tuple_pattern", "list_pattern",
            "list_splat_pattern",       "list_splat",        "tuple",         "list",
            "expression_list",          "as_pattern_target",
        })) continue;
        if (kindIn(parent, &.{ "assignment", "augmented_assignment", "for_statement", "for_in_clause" })) {
            return isField(parent, "left", child);
        }
        if (kindIs(parent, "delete_statement")) return true;
        if (kindIs(parent, "as_pattern")) return isField(parent, "alias", child);
        return false;
    }
    return false;
}

/// Whether the operators of a comparison are all in `allowed`.
fn comparesOnlyWith(node: ts.Node, allowed: []const []const u8) bool {
    var index: u32 = 0;
    while (node.childAt(index)) |item| : (index += 1) {
        if (item.isNamed()) continue;
        if (!kindIn(item, allowed)) return false;
    }
    return true;
}

/// Positional arguments of a call that has no star or keyword argument.
fn plainArguments(arguments: ts.Node, count: u32) bool {
    if (!kindIs(arguments, "argument_list") or arguments.namedChildCount() != count) return false;
    var children = arguments.namedChildren();
    while (children.next()) |item| {
        if (kindIn(item, &.{ "list_splat", "dictionary_splat", "keyword_argument", "comment" })) return false;
    }
    return true;
}

fn plainStringValue(source: []const u8, node: ts.Node) ?[]const u8 {
    if (!kindIs(node, "string")) return null;
    const raw = node.text(source);
    if (raw.len < 2) return null;
    const quote = raw[0];
    if ((quote != '"' and quote != '\'') or raw[raw.len - 1] != quote) return null;
    const inner = raw[1 .. raw.len - 1];
    for (inner) |byte| {
        if (byte == quote or byte == '\\') return null;
    }
    return inner;
}

/// `vars(x)` or `x.__dict__` at `path[at]` used only to read one entry.
fn isReadOnlyDict(scope: Scope, path: []const ts.Node, at: usize) bool {
    const index = parentIndex(path, at) orelse return false;
    const parent = path[index];
    const child = path[index + 1];
    if (kindIs(parent, "attribute")) {
        const name = parent.childByFieldName("attribute") orelse return false;
        if (!isField(parent, "object", child) or !eql(u8, name.text(scope.source), "get")) return false;
        const call = parentIndex(path, index) orelse return false;
        return kindIs(path[call], "call") and isField(path[call], "function", path[call + 1]);
    }
    if (kindIs(parent, "subscript")) {
        return isField(parent, "value", child) and !isWriteTarget(path, index);
    }
    if (kindIs(parent, "comparison_operator")) {
        const first = parent.namedChild(0) orelse return false;
        return !same(first, child) and comparesOnlyWith(parent, &.{ "in", "not in" });
    }
    if (kindIs(parent, "argument_list") and index > 0 and plainArguments(parent, 1)) {
        const callee = path[index - 1].childByFieldName("function") orelse return false;
        return kindIs(path[index - 1], "call") and scope.isBuiltin(callee, "len");
    }
    return false;
}

/// `super(...)` at `path[at]` used only as the receiver of a direct call.
fn isDirectSuperCall(scope: Scope, path: []const ts.Node, at: usize) bool {
    const index = parentIndex(path, at) orelse return false;
    const attribute = path[index];
    if (!kindIs(attribute, "attribute") or !isField(attribute, "object", path[index + 1])) return false;
    const name = (attribute.childByFieldName("attribute") orelse return false).text(scope.source);
    if (isDunder(name) and !contains(&callable_dunders, name)) return false;
    const call = parentIndex(path, index) orelse return false;
    return kindIs(path[call], "call") and isField(path[call], "function", path[call + 1]);
}

/// Whether the name at the end of `path` is itself rebound. That drops the
/// object without leaking it. An augmented assignment is not a plain rebind,
/// because it hands the object to an operator method.
fn isPlainRebind(path: []const ts.Node) bool {
    if (!isWriteTarget(path, path.len - 1)) return false;
    for (path) |ancestor| {
        if (kindIs(ancestor, "augmented_assignment")) return false;
    }
    return true;
}

/// The grammar reads `type(x).a = value` as a PEP 695 alias named `(x).a`.
fn isMisreadTypeCall(path: []const ts.Node) bool {
    for (path[0 .. path.len - 1], 0..) |ancestor, index| {
        if (!kindIs(ancestor, "type_alias_statement")) continue;
        if (isField(ancestor, "left", path[index + 1])) return true;
        const left = ancestor.childByFieldName("left") orelse return true;
        const name = left.namedChild(0) orelse return true;
        return !kindIn(name, &.{ "identifier", "generic_type" });
    }
    return false;
}

/// Classifies the subject expression at the end of `path`.
fn classify(scope: Scope, subject: Subject, path: []const ts.Node) Use {
    if (isMisreadTypeCall(path)) return .escape;
    const index = parentIndex(path, path.len - 1) orelse return .escape;
    const parent = path[index];
    const child = path[index + 1];

    if (kindIs(parent, "attribute") and isField(parent, "object", child)) {
        const name = (parent.childByFieldName("attribute") orelse return .escape).text(scope.source);
        if (isWriteTarget(path, index)) return if (isDunder(name)) .escape else .{ .write = name };
        if (parentIndex(path, index)) |outer| {
            if (kindIs(path[outer], "call") and isField(path[outer], "function", path[outer + 1])) {
                return if (isDunder(name) and !contains(&callable_dunders, name)) .escape else .neutral;
            }
        }
        if (!isDunder(name)) return .{ .read = name };
        if (subject == .class) return if (contains(&readable_class_dunders, name)) .neutral else .escape;
        return if (eql(u8, name, "__dict__") and isReadOnlyDict(scope, path, index)) .neutral else .escape;
    }
    // Calling an instance runs `__call__` of its MRO; calling a class constructs.
    if (kindIs(parent, "call") and isField(parent, "function", child)) return .neutral;

    if (kindIs(parent, "argument_list") and index > 0) {
        const owner = path[index - 1];
        if (subject == .class and kindIs(owner, "class_definition")) return .neutral;
        if (!kindIs(owner, "call")) return .escape;
        return classifyArgument(scope, subject, path, index, child);
    }
    return if (subject == .class) classifyClass(scope, path, index) else .escape;
}

fn classifyArgument(scope: Scope, subject: Subject, path: []const ts.Node, at: usize, child: ts.Node) Use {
    const arguments = path[at];
    const callee = path[at - 1].childByFieldName("function") orelse return .escape;
    const is_first = same(arguments.namedChild(0).?, child);
    if (scope.isBuiltin(callee, "super") and plainArguments(arguments, 2)) {
        if (subject == .class or !is_first) {
            return if (isDirectSuperCall(scope, path, at - 1)) .neutral else .escape;
        }
        return .escape;
    }
    if (is_first) {
        const named = (scope.isBuiltin(callee, "setattr") and plainArguments(arguments, 3)) or
            (scope.isBuiltin(callee, "delattr") and plainArguments(arguments, 2));
        if (named) {
            const name = plainStringValue(scope.source, arguments.namedChild(1).?) orelse return .escape;
            return if (isDunder(name)) .escape else .{ .write = name };
        }
        if (subject == .instance and scope.isBuiltin(callee, "vars") and plainArguments(arguments, 1)) {
            return if (isReadOnlyDict(scope, path, at - 1)) .neutral else .escape;
        }
        return .escape;
    }
    return if (subject == .class and isInstanceCheck(scope, callee, arguments)) .neutral else .escape;
}

fn isInstanceCheck(scope: Scope, callee: ts.Node, arguments: ts.Node) bool {
    return (scope.isBuiltin(callee, "isinstance") or scope.isBuiltin(callee, "issubclass")) and
        plainArguments(arguments, 2);
}

/// Positions where naming a class neither stores nor passes it to unknown code.
fn classifyClass(scope: Scope, path: []const ts.Node, at: usize) Use {
    const parent = path[at];
    if (kindIn(parent, &.{ "decorator", "except_clause", "raise_statement" })) return .neutral;
    if (kindIs(parent, "subscript") and isField(parent, "value", path[at + 1])) return .neutral;
    if (kindIs(parent, "comparison_operator")) {
        return if (comparesOnlyWith(parent, &.{ "is", "is not" })) .neutral else .escape;
    }
    if (kindIs(parent, "tuple") and at > 0) {
        if (kindIs(path[at - 1], "except_clause")) return .neutral;
        if (kindIs(path[at - 1], "as_pattern") and at > 1 and kindIs(path[at - 2], "except_clause")) return .neutral;
        if (kindIs(path[at - 1], "argument_list") and at > 1 and kindIs(path[at - 2], "call")) {
            const callee = path[at - 2].childByFieldName("function") orelse return .escape;
            return if (isInstanceCheck(scope, callee, path[at - 1])) .neutral else .escape;
        }
    }
    if (kindIs(parent, "as_pattern") and at > 0 and kindIs(path[at - 1], "except_clause")) {
        return if (isField(parent, "alias", path[at + 1])) .escape else .neutral;
    }
    var index = at + 1;
    while (index > 0) {
        index -= 1;
        if (kindIs(path[index], "type")) return .neutral;
        if (!kindIn(path[index], &.{
            "generic_type",    "type_parameter", "union_type", "subscript",
            "binary_operator", "tuple",          "list",       "member_type",
        })) return .escape;
    }
    return .escape;
}

/// A name that reaches local variables or the class without naming them.
fn isFrameAccess(scope: Scope, path: []const ts.Node) bool {
    const node = path[path.len - 1];
    const name = node.text(scope.source);
    if (contains(&.{ "locals", "eval", "exec", "__class__" }, name)) return true;
    const parent = if (path.len > 1) path[path.len - 2] else return false;
    const is_callee = kindIs(parent, "call") and isField(parent, "function", node);
    if (eql(u8, name, "vars")) {
        const arguments = parent.childByFieldName("arguments");
        return !is_callee or arguments == null or !plainArguments(arguments.?, 1);
    }
    if (eql(u8, name, "super")) {
        if (!is_callee or !scope.isBuiltin(node, "super")) return true;
        const arguments = parent.childByFieldName("arguments") orelse return true;
        if (!plainArguments(arguments, 0) and !plainArguments(arguments, 2)) return true;
        return !isDirectSuperCall(scope, path, path.len - 2);
    }
    return false;
}

/// What a class body and its methods do with instances and with the class.
pub const ClassSummary = struct {
    /// An instance or the class object reaches code this analysis cannot follow.
    open: bool = false,
    /// Attributes assigned or deleted on an instance.
    assigned: std.ArrayList([]const u8) = .empty,
    /// Attributes read without a call. A method read this way is a bound method
    /// that carries the instance.
    reads: std.ArrayList([]const u8) = .empty,

    pub fn deinit(self: *ClassSummary, gpa: Allocator) void {
        self.assigned.deinit(gpa);
        self.reads.deinit(gpa);
    }

    /// Drops reads of plain instance data: names this class assigns and does not
    /// also define as methods.
    pub fn dropDataReads(self: *ClassSummary, methods: []const []const u8) void {
        var kept: usize = 0;
        for (self.reads.items) |name| {
            if (contains(self.assigned.items, name) and !contains(methods, name)) continue;
            self.reads.items[kept] = name;
            kept += 1;
        }
        self.reads.shrinkRetainingCapacity(kept);
    }
};

pub const Receiver = enum { instance, class, none };

/// Adds what one method does with its receiver. `parameter` is null when the
/// method takes no plain first parameter.
pub fn addMethod(
    gpa: Allocator,
    scope: Scope,
    definition: ts.Node,
    receiver: Receiver,
    parameter: ?[]const u8,
    out: *ClassSummary,
) Allocator.Error!void {
    const body = definition.childByFieldName("body") orelse return;
    if (receiver != .none and parameter == null) {
        // `def m(*args)` receives the instance inside `args`.
        if (definition.childByFieldName("parameters")) |parameters| {
            if (parameters.namedChildCount() > 0) out.open = true;
        }
    }
    const tracked = if (receiver == .none) null else parameter;
    var walk = try Walk.init(gpa, body);
    defer walk.deinit();
    while (try walk.next()) |node| {
        if (isFunction(node) and tracked != null and bindsParameter(scope.source, node, tracked.?)) {
            try walk.descendDefaults(node);
            continue;
        }
        if (!kindIs(node, "identifier")) {
            try walk.descend(node);
            continue;
        }
        if (isLabel(walk.path.items)) continue;
        if (isFrameAccess(scope, walk.path.items)) out.open = true;
        if (tracked == null or !eql(u8, node.text(scope.source), tracked.?)) continue;
        if (isPlainRebind(walk.path.items)) continue;
        switch (classify(scope, if (receiver == .class) .class else .instance, walk.path.items)) {
            .neutral => {},
            .escape => out.open = true,
            .read => |name| try appendUnique(gpa, &out.reads, name),
            // A function or descriptor stored on the class receives instances.
            .write => |name| if (receiver == .class) {
                out.open = true;
            } else try appendUnique(gpa, &out.assigned, name),
        }
    }
}

/// A class attribute value that can neither observe the class nor bind to an
/// instance.
pub fn isInertValue(source: []const u8, node: ts.Node) bool {
    return isInertDepth(source, node, 0);
}

fn isInertDepth(source: []const u8, node: ts.Node, depth: usize) bool {
    if (depth >= 8) return false;
    if (kindIn(node, &.{ "integer", "float", "true", "false", "none", "ellipsis", "comment" })) return true;
    if (kindIs(node, "string")) {
        var children = node.namedChildren();
        while (children.next()) |child| {
            if (kindIs(child, "interpolation")) return false;
        }
        return true;
    }
    if (kindIn(node, &.{
        "parenthesized_expression", "tuple",          "list",
        "set",                      "dictionary",     "pair",
        "concatenated_string",      "unary_operator", "expression_list",
    })) {
        var children = node.namedChildren();
        while (children.next()) |child| {
            if (!isInertDepth(source, child, depth + 1)) return false;
        }
        return true;
    }
    return false;
}

/// One occurrence that can leak a local instance, or leaks it when `attribute`
/// turns out to be a method of its class.
pub const Leak = struct {
    byte: u32,
    attribute: ?[]const u8 = null,
    /// Outermost loop around the occurrence.
    loop: ?Span = null,
    /// Inside a nested function, which may run at any time.
    nested: bool = false,
};

pub const Span = struct {
    start: u32,
    end: u32,

    pub fn holds(self: Span, byte: u32) bool {
        return byte >= self.start and byte < self.end;
    }
};

/// What a calling body does with one local instance.
pub const LocalSummary = struct {
    assigned: std.ArrayList([]const u8) = .empty,
    leaks: std.ArrayList(Leak) = .empty,
    functions: std.ArrayList(Span) = .empty,

    pub fn deinit(self: *LocalSummary, gpa: Allocator) void {
        self.assigned.deinit(gpa);
        self.leaks.deinit(gpa);
        self.functions.deinit(gpa);
    }

    /// Whether `leak` can run before the lookup at `byte`.
    pub fn precedes(self: *const LocalSummary, leak: Leak, byte: u32) bool {
        if (leak.byte < byte or leak.nested) return true;
        if (leak.loop) |loop| {
            if (loop.holds(byte)) return true;
        }
        for (self.functions.items) |function| {
            if (function.holds(byte)) return true;
        }
        return false;
    }
};

/// `binding` is the assignment that constructs the instance.
pub fn summarizeLocal(
    gpa: Allocator,
    scope: Scope,
    body: ts.Node,
    name: []const u8,
    binding: ts.Node,
) Allocator.Error!LocalSummary {
    var out: LocalSummary = .{};
    errdefer out.deinit(gpa);
    const bound = binding.childByFieldName("left");
    var walk = try Walk.init(gpa, body);
    defer walk.deinit();
    while (try walk.next()) |node| {
        if (isFunction(node)) {
            try out.functions.append(gpa, .{ .start = node.startByte(), .end = node.endByte() });
            if (bindsParameter(scope.source, node, name)) {
                try walk.descendDefaults(node);
                continue;
            }
        }
        if (!kindIs(node, "identifier")) {
            try walk.descend(node);
            continue;
        }
        const path = walk.path.items;
        if (isLabel(path)) continue;
        if (bound) |left| {
            if (same(left, node)) continue;
        }
        var leak: Leak = .{ .byte = node.startByte() };
        if (eql(u8, node.text(scope.source), name)) {
            if (isPlainRebind(path)) continue;
            switch (classify(scope, .instance, path)) {
                .neutral => continue,
                .write => |attribute| {
                    try appendUnique(gpa, &out.assigned, attribute);
                    continue;
                },
                .read => |attribute| leak.attribute = attribute,
                .escape => {},
            }
        } else if (!isFrameAccess(scope, path) or contains(&.{ "super", "__class__" }, node.text(scope.source))) {
            continue;
        }
        for (path) |ancestor| {
            if (isFunction(ancestor)) leak.nested = true;
            if (leak.loop == null and kindIn(ancestor, &.{
                "for_statement",            "while_statement",      "list_comprehension", "set_comprehension",
                "dictionary_comprehension", "generator_expression",
            })) leak.loop = .{ .start = ancestor.startByte(), .end = ancestor.endByte() };
        }
        try out.leaks.append(gpa, leak);
    }
    return out;
}

/// An expression of a unit that may name a class and changes or leaks it.
pub const ClassLeak = struct { expression: ts.Node };

/// Every use in `root` of a name in `tracked` (or an attribute of one) that
/// writes to it or is not a known confined position. A local class is reported
/// by its identifier, and a class reached through a module by `module.Class`.
pub fn collectClassLeaks(
    gpa: Allocator,
    scope: Scope,
    root: ts.Node,
    tracked: *const std.StringHashMapUnmanaged(void),
    out: *std.ArrayList(ClassLeak),
) Allocator.Error!void {
    var walk = try Walk.init(gpa, root);
    defer walk.deinit();
    while (try walk.next()) |node| {
        if (kindIn(node, &.{ "import_statement", "import_from_statement", "future_import_statement" })) continue;
        if (!kindIs(node, "identifier")) {
            try walk.descend(node);
            continue;
        }
        const path = walk.path.items;
        const name = node.text(scope.source);
        if (isLabel(path) or !tracked.contains(name)) continue;
        if (path.len > 1 and kindIn(path[path.len - 2], &.{ "class_definition", "function_definition" }) and
            isField(path[path.len - 2], "name", node)) continue;
        if (isHiddenByParameter(scope.source, path, name)) continue;

        // Check the name and each `name.a`, `name.a.b` it starts.
        var end = path.len;
        while (true) {
            switch (classify(scope, .class, path[0..end])) {
                .neutral, .read => {},
                .write, .escape => try out.append(gpa, .{ .expression = path[end - 1] }),
            }
            if (end < 2) break;
            const parent = path[end - 2];
            if (!kindIs(parent, "attribute") or !isField(parent, "object", path[end - 1])) break;
            end -= 1;
        }
    }
}

/// Attributes that lead from a class to others the source does not name. Any use
/// counts, because most of them hold several classes.
const class_navigation = [_][]const u8{
    "__base__", "__bases__", "__mro__", "__thisclass__", "__self_class__", "__subclasses__", "__objclass__",
};

/// Whether the unit changes or leaks a class it reaches without naming it, such
/// as `type(x).m = f` or `C.__mro__[1].m = f`. That class can be any of them.
pub fn reachesUnnamedClass(gpa: Allocator, scope: Scope, root: ts.Node) Allocator.Error!bool {
    var walk = try Walk.init(gpa, root);
    defer walk.deinit();
    while (try walk.next()) |node| {
        const path = walk.path.items;
        if (kindIs(node, "type_alias_statement")) {
            const left = node.childByFieldName("left") orelse return true;
            const name = left.namedChild(0) orelse return true;
            if (!kindIn(name, &.{ "identifier", "generic_type" })) return true;
        }
        if (kindIs(node, "attribute")) {
            const name = node.childByFieldName("attribute") orelse return true;
            if (contains(&class_navigation, name.text(scope.source))) return true;
        }
        if (namesClassOf(scope, node)) {
            // Assigning `x.__class__` changes one instance, not a class.
            const on_instance = kindIs(node, "attribute") and isWriteTarget(path, path.len - 1);
            if (!on_instance) switch (classify(scope, .class, path)) {
                .neutral, .read => {},
                .write, .escape => return true,
            };
        }
        try walk.descend(node);
    }
    return false;
}

fn namesClassOf(scope: Scope, node: ts.Node) bool {
    if (kindIs(node, "attribute")) {
        const name = node.childByFieldName("attribute") orelse return false;
        return eql(u8, name.text(scope.source), "__class__");
    }
    if (!kindIs(node, "call")) return false;
    const callee = node.childByFieldName("function") orelse return false;
    const arguments = node.childByFieldName("arguments") orelse return false;
    return kindIs(callee, "identifier") and eql(u8, callee.text(scope.source), "type") and plainArguments(arguments, 1);
}

/// A parameter of an enclosing function hides the module-level name in its body.
fn isHiddenByParameter(source: []const u8, path: []const ts.Node, name: []const u8) bool {
    for (path[0 .. path.len - 1], 0..) |ancestor, index| {
        if (!isFunction(ancestor) or !bindsParameter(source, ancestor, name)) continue;
        const inside = path[index + 1];
        if (isField(ancestor, "body", inside)) return true;
        // The parameter's own name, as opposed to a default or an annotation.
        if (isField(ancestor, "parameters", inside) and index + 2 < path.len) {
            const parameter = path[index + 2];
            const node = path[path.len - 1];
            const bound = parameterName(parameter) orelse continue;
            if (node.startByte() >= bound.startByte() and node.endByte() <= bound.endByte()) return true;
        }
    }
    return false;
}

test "written attribute names match private methods after mangling" {
    const testing = std.testing;
    try testing.expect(namesSameAttribute("pick", "pick"));
    try testing.expect(namesSameAttribute("_C__pick", "__pick"));
    try testing.expect(namesSameAttribute("__pick", "_C__pick"));
    try testing.expect(!namesSameAttribute("other", "pick"));
    try testing.expect(!namesSameAttribute("_C__init__", "__init__"));
}
