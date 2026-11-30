//! The tree-sitter boundary.
//!
//! This is the only module that sees the tree-sitter C ABI. It exposes a small
//! Zig surface over parsing and node traversal and nothing else: no semantic
//! model types, no assertions, no graph. Language frontends sit above it and
//! translate parse nodes into shared-core terms, so a parse node type never
//! reaches the graph.
//!
//! Grammar C sources and the tree-sitter runtime are resolved by `build.zig`
//! from local paths. Nothing here reaches the network.

const std = @import("std");

const c = @cImport({
    @cInclude("tree_sitter/api.h");
});

extern fn tree_sitter_java() callconv(.c) *const c.TSLanguage;
extern fn tree_sitter_clojure() callconv(.c) *const c.TSLanguage;
extern fn tree_sitter_zig() callconv(.c) *const c.TSLanguage;
extern fn tree_sitter_python() callconv(.c) *const c.TSLanguage;
extern fn tree_sitter_elixir() callconv(.c) *const c.TSLanguage;
extern fn tree_sitter_kotlin() callconv(.c) *const c.TSLanguage;
extern fn tree_sitter_swift() callconv(.c) *const c.TSLanguage;

pub const Error = error{
    /// The grammar could not be assigned, which in practice means the grammar
    /// and the runtime disagree about the parser ABI.
    GrammarUnavailable,
    /// The runtime returned no tree: the parse was cancelled by the byte
    /// budget, or the parser had no grammar.
    ParseFailed,
};

pub const Grammar = enum {
    java,
    clojure,
    zig,
    python,
    elixir,
    kotlin,
    swift,

    fn language(self: Grammar) *const c.TSLanguage {
        return switch (self) {
            .java => tree_sitter_java(),
            .clojure => tree_sitter_clojure(),
            .zig => tree_sitter_zig(),
            .python => tree_sitter_python(),
            .elixir => tree_sitter_elixir(),
            .kotlin => tree_sitter_kotlin(),
            .swift => tree_sitter_swift(),
        };
    }

    pub fn abiVersion(self: Grammar) u32 {
        return c.ts_language_abi_version(self.language());
    }
};

/// The parser ABI this runtime was built against. Recorded in frontend
/// provenance so an assertion can be traced to the producer that made it.
pub const runtime_abi_version: u32 = c.TREE_SITTER_LANGUAGE_VERSION;

pub const Point = struct { row: u32, column: u32 };

pub const Range = struct {
    start_byte: u32,
    end_byte: u32,
    start_row: u32,
    start_column: u32,
    end_row: u32,
    end_column: u32,
};

/// A simple guard against pathological input. It is a local budget, not a
/// performance feature: exceeding it cancels the parse and is reported as
/// failed analysis rather than as an empty result.
pub const Budget = struct {
    max_bytes: u32,
};

pub const Parser = struct {
    ptr: *c.TSParser,

    pub fn init(grammar: Grammar) Error!Parser {
        const ptr = c.ts_parser_new() orelse return error.GrammarUnavailable;
        errdefer c.ts_parser_delete(ptr);
        if (!c.ts_parser_set_language(ptr, grammar.language())) return error.GrammarUnavailable;
        return .{ .ptr = ptr };
    }

    pub fn deinit(self: *Parser) void {
        c.ts_parser_delete(self.ptr);
        self.* = undefined;
    }

    /// Parses `source` from scratch.
    ///
    /// There is deliberately no previous-tree parameter. tree-sitter can reuse
    /// a tree only if that tree has been told, through `ts_tree_edit`, exactly
    /// which byte ranges changed; handing it an unedited tree makes it conclude
    /// the text is unchanged and return the old parse. Nothing upstream tracks
    /// edit ranges — this pipeline receives replacement contents — so the
    /// parameter could only ever be misused. `contract.PreviousParse` is where
    /// an adapter that does track edits would carry one, and adding it here is
    /// that adapter's job, together with the `ts_tree_edit` calls that make it
    /// correct.
    pub fn parse(self: *Parser, source: []const u8, budget: ?Budget) Error!Tree {
        const tree = blk: {
            if (budget) |limit| {
                var state: ProgressState = .{ .max_bytes = limit.max_bytes };
                break :blk c.ts_parser_parse_with_options(
                    self.ptr,
                    null,
                    sliceInput(&source),
                    .{ .payload = &state, .progress_callback = progressCallback },
                );
            }
            break :blk c.ts_parser_parse_string(
                self.ptr,
                null,
                source.ptr,
                @intCast(source.len),
            );
        } orelse return error.ParseFailed;

        return .{ .ptr = tree };
    }
};

const ProgressState = struct {
    max_bytes: u32,
};

fn progressCallback(state: [*c]c.TSParseState) callconv(.c) bool {
    const payload: *ProgressState = @ptrCast(@alignCast(state.*.payload.?));
    return state.*.current_byte_offset > payload.max_bytes;
}

fn sliceInput(source: *const []const u8) c.TSInput {
    return .{
        .payload = @ptrCast(@constCast(source)),
        .read = readSlice,
        .encoding = c.TSInputEncodingUTF8,
        .decode = null,
    };
}

fn readSlice(
    payload: ?*anyopaque,
    byte_index: u32,
    position: c.TSPoint,
    bytes_read: [*c]u32,
) callconv(.c) [*c]const u8 {
    _ = position;
    const source: *const []const u8 = @ptrCast(@alignCast(payload.?));
    if (byte_index >= source.len) {
        bytes_read.* = 0;
        return "";
    }
    bytes_read.* = @intCast(source.len - byte_index);
    return source.ptr + byte_index;
}

pub const Tree = struct {
    ptr: *c.TSTree,

    pub fn deinit(self: *Tree) void {
        c.ts_tree_delete(self.ptr);
        self.* = undefined;
    }

    pub fn root(self: Tree) Node {
        return .{ .raw = c.ts_tree_root_node(self.ptr) };
    }
};

pub const Node = struct {
    raw: c.TSNode,

    pub fn isNull(self: Node) bool {
        return c.ts_node_is_null(self.raw);
    }

    pub fn isNamed(self: Node) bool {
        return c.ts_node_is_named(self.raw);
    }

    pub fn kind(self: Node) []const u8 {
        return std.mem.span(c.ts_node_type(self.raw));
    }

    pub fn hasError(self: Node) bool {
        return c.ts_node_has_error(self.raw);
    }

    pub fn namedChildCount(self: Node) u32 {
        return c.ts_node_named_child_count(self.raw);
    }

    pub fn namedChild(self: Node, index: u32) ?Node {
        const child: Node = .{ .raw = c.ts_node_named_child(self.raw, index) };
        return if (child.isNull()) null else child;
    }

    /// Every child, anonymous tokens included. Keywords such as `const` are
    /// anonymous in most grammars, so a frontend that needs one reads it here.
    pub fn childCount(self: Node) u32 {
        return c.ts_node_child_count(self.raw);
    }

    pub fn childAt(self: Node, index: u32) ?Node {
        const found: Node = .{ .raw = c.ts_node_child(self.raw, index) };
        return if (found.isNull()) null else found;
    }

    pub fn childByFieldName(self: Node, name: []const u8) ?Node {
        const child: Node = .{
            .raw = c.ts_node_child_by_field_name(self.raw, name.ptr, @intCast(name.len)),
        };
        return if (child.isNull()) null else child;
    }

    pub fn startByte(self: Node) u32 {
        return c.ts_node_start_byte(self.raw);
    }

    pub fn endByte(self: Node) u32 {
        return c.ts_node_end_byte(self.raw);
    }

    pub fn range(self: Node) Range {
        const start = c.ts_node_start_point(self.raw);
        const end = c.ts_node_end_point(self.raw);
        return .{
            .start_byte = self.startByte(),
            .end_byte = self.endByte(),
            .start_row = start.row,
            .start_column = start.column,
            .end_row = end.row,
            .end_column = end.column,
        };
    }

    pub fn text(self: Node, source: []const u8) []const u8 {
        const start = self.startByte();
        const end = self.endByte();
        if (start > source.len or end > source.len or start > end) return "";
        return source[start..end];
    }

    pub const NamedChildIterator = struct {
        parent: Node,
        index: u32,
        count: u32,

        pub fn next(self: *NamedChildIterator) ?Node {
            while (self.index < self.count) {
                const child = self.parent.namedChild(self.index);
                self.index += 1;
                if (child) |found| return found;
            }
            return null;
        }
    };

    pub fn namedChildren(self: Node) NamedChildIterator {
        return .{ .parent = self, .index = 0, .count = self.namedChildCount() };
    }
};

const testing = std.testing;

test "the local java grammar parses through the adapter" {
    var parser = try Parser.init(.java);
    defer parser.deinit();

    const source = "class Greeter { String greet() { return greeting(); } }";
    var tree = try parser.parse(source, null);
    defer tree.deinit();

    const root = tree.root();
    try testing.expect(!root.hasError());
    try testing.expectEqualStrings("program", root.kind());

    const class = root.namedChild(0).?;
    try testing.expectEqualStrings("class_declaration", class.kind());
    try testing.expectEqualStrings("Greeter", class.childByFieldName("name").?.text(source));
}

test "the local clojure grammar parses through the adapter" {
    var parser = try Parser.init(.clojure);
    defer parser.deinit();

    const source = "(ns demo.greeter)\n(defn greet [] (str \"hi\"))\n";
    var tree = try parser.parse(source, null);
    defer tree.deinit();

    const root = tree.root();
    try testing.expect(!root.hasError());
    try testing.expectEqualStrings("source", root.kind());

    const first = root.namedChild(0).?;
    try testing.expectEqualStrings("list_lit", first.kind());
    try testing.expectEqualStrings("(ns demo.greeter)", first.text(source));
}

test "the local zig grammar parses through the adapter" {
    var parser = try Parser.init(.zig);
    defer parser.deinit();

    const source = "fn greet() void {}\n";
    var tree = try parser.parse(source, null);
    defer tree.deinit();

    const root = tree.root();
    try testing.expect(!root.hasError());
    try testing.expectEqualStrings("source_file", root.kind());

    const function = root.namedChild(0).?;
    try testing.expectEqualStrings("function_declaration", function.kind());
    try testing.expectEqualStrings("greet", function.childByFieldName("name").?.text(source));
}

test "the local python grammar parses indentation through its external scanner" {
    var parser = try Parser.init(.python);
    defer parser.deinit();

    // Only the external scanner emits the indent and dedent tokens that close
    // `greet`'s body before `salute`; without it this source does not parse.
    const source = "class Greeter:\n    def greet(self):\n        return 1\n\n    def salute(self):\n        pass\n";
    var tree = try parser.parse(source, null);
    defer tree.deinit();

    const root = tree.root();
    try testing.expect(!root.hasError());
    try testing.expectEqualStrings("module", root.kind());

    const class = root.namedChild(0).?;
    try testing.expectEqualStrings("class_definition", class.kind());
    const body = class.childByFieldName("body").?;
    try testing.expectEqual(@as(u32, 2), body.namedChildCount());
    try testing.expectEqualStrings("salute", body.namedChild(1).?.childByFieldName("name").?.text(source));
}

test "anonymous tokens are reachable where named children skip them" {
    var parser = try Parser.init(.zig);
    defer parser.deinit();

    const source = "pub const Greeter = struct {};\n";
    var tree = try parser.parse(source, null);
    defer tree.deinit();

    const declaration = tree.root().namedChild(0).?;
    try testing.expectEqualStrings("variable_declaration", declaration.kind());
    // Named children see the name and the value, not the keywords.
    try testing.expectEqual(@as(u32, 2), declaration.namedChildCount());

    var kinds: [8][]const u8 = undefined;
    var named: [8]bool = undefined;
    const count = declaration.childCount();
    try testing.expect(count <= kinds.len);
    for (0..count) |index| {
        const token = declaration.childAt(@intCast(index)).?;
        kinds[index] = token.kind();
        named[index] = token.isNamed();
    }
    try testing.expectEqual(@as(u32, 6), count);
    try testing.expectEqualStrings("pub", kinds[0]);
    try testing.expectEqualStrings("const", kinds[1]);
    try testing.expect(!named[1]);
    try testing.expectEqualStrings("identifier", kinds[2]);
    try testing.expectEqualStrings("=", kinds[3]);
    try testing.expectEqualStrings("struct_declaration", kinds[4]);
    try testing.expectEqualStrings(";", kinds[5]);
    try testing.expect(declaration.childAt(count) == null);
}

test "a syntax error is visible on the tree rather than silently dropped" {
    var parser = try Parser.init(.java);
    defer parser.deinit();

    var tree = try parser.parse("class Greeter { String greet( ", null);
    defer tree.deinit();
    try testing.expect(tree.root().hasError());
}

test "an exceeded byte budget fails the parse instead of returning a short tree" {
    var parser = try Parser.init(.java);
    defer parser.deinit();

    // The runtime reports progress periodically rather than per byte, so the
    // budget is only observable on input large enough to be reported on.
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(testing.allocator);
    try source.appendSlice(testing.allocator, "class Greeter {\n");
    for (0..4000) |index| {
        try source.print(testing.allocator, "  String m{d}() {{ return \"x\"; }}\n", .{index});
    }
    try source.appendSlice(testing.allocator, "}\n");

    try testing.expectError(
        error.ParseFailed,
        parser.parse(source.items, .{ .max_bytes = 0 }),
    );

    // The same parser still works once the budget is large enough, so the
    // failure is the budget and not a broken parser.
    var tree = try parser.parse(source.items, .{ .max_bytes = 1 << 30 });
    defer tree.deinit();
    try testing.expect(!tree.root().hasError());
}

test "one parser parses successive contents of the same unit independently" {
    var parser = try Parser.init(.java);
    defer parser.deinit();

    var first = try parser.parse("class Greeter { String greet() { return \"a\"; } }", null);
    defer first.deinit();
    var second = try parser.parse("class Greeter { String salute() { return \"b\"; } }", null);
    defer second.deinit();

    // The second parse reflects the second source, not the first. This is the
    // property that reusing an unedited tree would quietly break.
    const first_name = first.root().namedChild(0).?
        .childByFieldName("body").?.namedChild(0).?
        .childByFieldName("name").?;
    const second_name = second.root().namedChild(0).?
        .childByFieldName("body").?.namedChild(0).?
        .childByFieldName("name").?;
    try testing.expectEqualStrings(
        "greet",
        first_name.text("class Greeter { String greet() { return \"a\"; } }"),
    );
    try testing.expectEqualStrings(
        "salute",
        second_name.text("class Greeter { String salute() { return \"b\"; } }"),
    );
}

test "the local elixir grammar parses heredocs, sigils, and expected node shapes through its external scanner" {
    var parser = try Parser.init(.elixir);
    defer parser.deinit();

    // Heredocs and sigil content are scanned by `src/scanner.c`; without it
    // this source fails to parse. This also pins the node shapes the Elixir
    // frontend relies on (Plan 019 Stage 1).
    const source =
        \\defmodule Demo do
        \\  @doc """
        \\  heredoc line
        \\  """
        \\  def run(a, b \\ 1) when is_integer(a) do
        \\    _ = ~c"sigil"
        \\    _ = a |> inc()
        \\    _ = Mod.fun
        \\    _ = Mod.fun()
        \\    _ = f.(a)
        \\    _ = &inc(&1)
        \\    opts[:key]
        \\  end
        \\end
        \\
    ;
    var tree = try parser.parse(source, null);
    defer tree.deinit();

    const root = tree.root();
    try testing.expect(!root.hasError());
    try testing.expectEqualStrings("source", root.kind());

    const module_call = root.namedChild(0).?;
    try testing.expectEqualStrings("call", module_call.kind());
    try testing.expectEqualStrings("defmodule", module_call.childByFieldName("target").?.text(source));
    const module_args = module_call.namedChild(1).?;
    try testing.expectEqualStrings("arguments", module_args.kind());
    try testing.expectEqualStrings("alias", module_args.namedChild(0).?.kind());
    const do_block = module_call.namedChild(2).?;
    try testing.expectEqualStrings("do_block", do_block.kind());

    // `@doc """..."""` is a unary_operator with `@` and a string heredoc inside.
    const doc_attr = do_block.namedChild(0).?;
    try testing.expectEqualStrings("unary_operator", doc_attr.kind());
    try testing.expectEqualStrings("@", doc_attr.childByFieldName("operator").?.text(source));

    // `def run(a, b \\ 1) when is_integer(a) do ... end`
    const def_call = do_block.namedChild(1).?;
    try testing.expectEqualStrings("call", def_call.kind());
    const def_args = def_call.namedChild(1).?;
    const guard_op = def_args.namedChild(0).?;
    try testing.expectEqualStrings("binary_operator", guard_op.kind());
    try testing.expectEqualStrings("when", guard_op.childByFieldName("operator").?.text(source));
    const head_call = guard_op.childByFieldName("left").?;
    try testing.expectEqualStrings("call", head_call.kind());
    const head_args = head_call.namedChild(1).?;
    const default_op = head_args.namedChild(1).?;
    try testing.expectEqualStrings("binary_operator", default_op.kind());
    try testing.expectEqualStrings("\\\\", default_op.childByFieldName("operator").?.text(source));

    const body = def_call.namedChild(2).?;
    try testing.expectEqualStrings("do_block", body.kind());
    // `_ = ~c"sigil"` -> right is `sigil`
    try testing.expectEqualStrings("sigil", body.namedChild(0).?.childByFieldName("right").?.kind());
    // `_ = a |> inc()` -> right is `binary_operator` with `|>`
    const pipe_op = body.namedChild(1).?.childByFieldName("right").?;
    try testing.expectEqualStrings("binary_operator", pipe_op.kind());
    try testing.expectEqualStrings("|>", pipe_op.childByFieldName("operator").?.text(source));
    // `_ = Mod.fun` -> call with dot target and no arguments child
    const remote_no_parens = body.namedChild(2).?.childByFieldName("right").?;
    try testing.expectEqualStrings("call", remote_no_parens.kind());
    try testing.expectEqual(@as(u32, 1), remote_no_parens.namedChildCount());
    try testing.expectEqualStrings("dot", remote_no_parens.childByFieldName("target").?.kind());
    // `_ = Mod.fun()` -> call with dot target and an arguments child
    const remote_parens = body.namedChild(3).?.childByFieldName("right").?;
    try testing.expectEqualStrings("call", remote_parens.kind());
    try testing.expectEqual(@as(u32, 2), remote_parens.namedChildCount());
    try testing.expectEqualStrings("arguments", remote_parens.namedChild(1).?.kind());
    // `_ = f.(a)` -> anonymous call whose dot target has left only
    const anon_call = body.namedChild(4).?.childByFieldName("right").?;
    try testing.expectEqualStrings("call", anon_call.kind());
    const anon_dot = anon_call.childByFieldName("target").?;
    try testing.expectEqualStrings("dot", anon_dot.kind());
    try testing.expect(anon_dot.childByFieldName("right") == null);
    // `_ = &inc(&1)` -> unary_operator `&`
    const capture = body.namedChild(5).?.childByFieldName("right").?;
    try testing.expectEqualStrings("unary_operator", capture.kind());
    try testing.expectEqualStrings("&", capture.childByFieldName("operator").?.text(source));
    // `opts[:key]` -> access_call
    try testing.expectEqualStrings("access_call", body.namedChild(6).?.kind());
}

test "the grammars and the runtime agree on the parser ABI" {
    try testing.expect(Grammar.java.abiVersion() <= runtime_abi_version);
    try testing.expect(Grammar.clojure.abiVersion() <= runtime_abi_version);
    try testing.expect(Grammar.zig.abiVersion() <= runtime_abi_version);
    try testing.expect(Grammar.python.abiVersion() <= runtime_abi_version);
    try testing.expect(Grammar.elixir.abiVersion() <= runtime_abi_version);
    try testing.expectEqual(@as(u32, 14), Grammar.kotlin.abiVersion());
}

test "the pinned Kotlin grammar loads its scanner and exposes the declaration and call shapes" {
    var parser = try Parser.init(.kotlin);
    defer parser.deinit();

    const source =
        \\package p.demo
        \\import a.b.*
        \\interface Face {
        \\    fun ping(): Int
        \\}
        \\@Marker
        \\fun String.render(vararg n: Int) = """one
        \\two ${this.ping<Int>()}"""
        \\val anon = object {}
        \\
    ;
    var tree = try parser.parse(source, null);
    defer tree.deinit();
    const root = tree.root();
    try testing.expect(!root.hasError());
    try testing.expectEqualStrings("source_file", root.kind());
    try testing.expectEqualStrings("qualified_identifier", root.namedChild(0).?.namedChild(0).?.kind());
    const import = root.namedChild(1).?;
    try testing.expectEqualStrings("import", import.kind());
    try testing.expectEqualStrings("*", import.childAt(3).?.kind());
    const interface = root.namedChild(2).?;
    try testing.expectEqualStrings("class_declaration", interface.kind());
    try testing.expectEqualStrings("interface", interface.childAt(0).?.kind());
    try testing.expectEqualStrings("class_body", interface.namedChild(1).?.kind());
    const function = root.namedChild(3).?;
    try testing.expectEqualStrings("annotation", function.namedChild(0).?.namedChild(0).?.kind());
    try testing.expectEqualStrings("String", function.namedChild(1).?.text(source));
    try testing.expectEqualStrings("render", function.childByFieldName("name").?.text(source));
    const params = function.namedChild(3).?;
    try testing.expectEqualStrings("function_value_parameters", params.kind());
    try testing.expectEqualStrings("vararg", params.namedChild(0).?.text(source));
    try testing.expectEqualStrings("parameter", params.namedChild(1).?.kind());
    const body = function.namedChild(4).?;
    try testing.expectEqualStrings("function_body", body.kind());
    const multiline = body.namedChild(0).?;
    try testing.expectEqualStrings("multiline_string_literal", multiline.kind());
    const call = multiline.namedChild(1).?.namedChild(0).?;
    try testing.expectEqualStrings("call_expression", call.kind());
    try testing.expectEqualStrings("navigation_expression", call.namedChild(0).?.kind());
    try testing.expectEqualStrings("type_arguments", call.namedChild(1).?.kind());
    try testing.expectEqualStrings("value_arguments", call.namedChild(2).?.kind());
    try testing.expectEqualStrings("object_literal", root.namedChild(4).?.namedChild(1).?.kind());

    // v1.1.0 cannot parse context parameter clauses into function declarations.
    var context_tree = try parser.parse("class T {\n context(a: Other)\n fun m() = Unit\n}\n", null);
    defer context_tree.deinit();
    try testing.expect(context_tree.root().hasError());
}

test "the pinned Swift grammar loads its scanner and exposes the declaration and call shapes" {
    try testing.expectEqual(@as(u32, 14), Grammar.swift.abiVersion());
    var parser = try Parser.init(.swift);
    defer parser.deinit();

    const source =
        \\/* outer /* nested */ still outer */
        \\@Marker private struct Box: P {
        \\    static func make(_ x: Int, label y: String) async -> Box { Box() }
        \\    class func shared() {}
        \\    func run() -> String {
        \\        let s = """
        \\        line \(self.make(1, label: ""))
        \\        """
        \\        return pick(1)
        \\    }
        \\}
        \\extension Box {}
        \\enum E { case a }
        \\actor A {}
        \\protocol Q { func req() -> Int }
        \\
    ;
    var tree = try parser.parse(source, null);
    defer tree.deinit();
    const root = tree.root();
    try testing.expect(!root.hasError());
    try testing.expectEqualStrings("source_file", root.kind());
    try testing.expectEqualStrings("multiline_comment", root.namedChild(0).?.kind());

    const box = root.namedChild(1).?;
    try testing.expectEqualStrings("class_declaration", box.kind());
    try testing.expectEqualStrings("struct", box.childByFieldName("declaration_kind").?.kind());
    const modifiers = box.namedChild(0).?;
    try testing.expectEqualStrings("attribute", modifiers.namedChild(0).?.kind());
    try testing.expectEqualStrings("visibility_modifier", modifiers.namedChild(1).?.kind());
    try testing.expectEqualStrings("inheritance_specifier", box.namedChild(2).?.kind());
    const body = box.childByFieldName("body").?;
    try testing.expectEqualStrings("class_body", body.kind());

    // `name` is the field of both the function's identifier and its return
    // type; the first child with that field is the identifier.
    const make = body.namedChild(0).?;
    try testing.expectEqualStrings("function_declaration", make.kind());
    try testing.expectEqualStrings("property_modifier", make.namedChild(0).?.namedChild(0).?.kind());
    try testing.expectEqualStrings("make", make.childByFieldName("name").?.text(source));
    const parameter = make.namedChild(2).?;
    try testing.expectEqualStrings("parameter", parameter.kind());
    try testing.expectEqualStrings("_", parameter.childByFieldName("external_name").?.text(source));
    try testing.expectEqualStrings("x", parameter.childByFieldName("name").?.text(source));
    var saw_async = false;
    var return_type: ?Node = null;
    var i: u32 = 0;
    while (make.childAt(i)) |item| : (i += 1) {
        if (std.mem.eql(u8, item.kind(), "async")) saw_async = true;
        if (std.mem.eql(u8, item.kind(), "->")) return_type = make.childAt(i + 1);
    }
    try testing.expect(saw_async);
    try testing.expectEqualStrings("user_type", return_type.?.kind());
    try testing.expectEqualStrings("Box", return_type.?.text(source));
    try testing.expectEqualStrings("class", body.namedChild(1).?.childAt(0).?.kind());

    const run = body.namedChild(2).?;
    const statements = run.childByFieldName("body").?.namedChild(0).?;
    const binding = statements.namedChild(0).?;
    const multiline = binding.childByFieldName("value").?;
    try testing.expectEqualStrings("multi_line_string_literal", multiline.kind());
    const interpolated = multiline.childByFieldName("interpolation").?.namedChild(0).?;
    try testing.expectEqualStrings("call_expression", interpolated.kind());
    const navigation = interpolated.namedChild(0).?;
    try testing.expectEqualStrings("navigation_expression", navigation.kind());
    try testing.expectEqualStrings("self_expression", navigation.childByFieldName("target").?.kind());
    const suffix = navigation.childByFieldName("suffix").?;
    try testing.expectEqualStrings("navigation_suffix", suffix.kind());
    try testing.expectEqualStrings("make", suffix.childByFieldName("suffix").?.text(source));
    try testing.expectEqualStrings("call_suffix", interpolated.namedChild(1).?.kind());

    const bare = statements.namedChild(1).?.namedChild(0).?;
    try testing.expectEqualStrings("call_expression", bare.kind());
    try testing.expectEqualStrings("simple_identifier", bare.namedChild(0).?.kind());

    // A trailing closure is a `lambda_literal` inside the call suffix.
    var closure_tree = try parser.parse("func f() { items.map { $0 } }\n", null);
    defer closure_tree.deinit();
    const closure_call = closure_tree.root().namedChild(0).?.childByFieldName("body").?.namedChild(0).?.namedChild(0).?;
    try testing.expectEqualStrings("call_expression", closure_call.kind());
    try testing.expectEqualStrings("lambda_literal", closure_call.namedChild(1).?.namedChild(0).?.kind());

    const extension = root.namedChild(2).?;
    try testing.expectEqualStrings("extension", extension.childByFieldName("declaration_kind").?.kind());
    try testing.expectEqualStrings("user_type", extension.childByFieldName("name").?.kind());
    const enumeration = root.namedChild(3).?;
    try testing.expectEqualStrings("enum", enumeration.childByFieldName("declaration_kind").?.kind());
    try testing.expectEqualStrings("enum_class_body", enumeration.childByFieldName("body").?.kind());
    try testing.expectEqualStrings("actor", root.namedChild(4).?.childByFieldName("declaration_kind").?.kind());
    const protocol = root.namedChild(5).?;
    try testing.expectEqualStrings("protocol_declaration", protocol.kind());
    const body_of_protocol = protocol.childByFieldName("body").?;
    try testing.expectEqualStrings("protocol_body", body_of_protocol.kind());
    try testing.expectEqualStrings("protocol_function_declaration", body_of_protocol.namedChild(0).?.kind());

    // This pin cannot parse a freestanding macro expansion in a type body.
    var macro_tree = try parser.parse("private struct S {\n    #member(1)\n}\n", null);
    defer macro_tree.deinit();
    try testing.expect(macro_tree.root().hasError());
}
