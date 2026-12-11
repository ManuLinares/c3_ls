module lsp::call_hierarchy_test;
import lsp, uri;

const String LIB = "module lib;\nfn int leaf(int x) => x + 1;\nmacro twice(x) => leaf(x) + leaf(x);\nstruct Counter { int n; }\nfn void Counter.bump(&self) { self.n = leaf(self.n); }\n";
const String APP = "module app;\nimport lib;\nalias Unary = fn int(int);\nfn int run()\n{\n\tlib::Counter c;\n\tc.bump();\n\tint a = lib::leaf(1);\n\treturn lib::twice(a) + lib::leaf(a);\n}\nfn void main()\n{\n\tUnary f = &lib::leaf;\n\tint r = run() + f(2);\n}\n";

macro LspProject* @project(LspProject* proj)
{
	proj.init(mem);
	proj.workspace.process_file("/virtual/lib.c3", LIB);
	proj.workspace.process_file("/virtual/app.c3", APP);
	return proj;
}

macro CallHierarchyItem @item_at(LspProject* proj, String path, uint line, uint character)
{
	CallHierarchyItem[] items = call_hierarchy::prepare(proj, uri::from_file_path(tmem, path), { line, character })!!;
	test::eq(items.len, 1);
	return items[0];
}

fn void prepare_on_a_declaration_names_it() @test
{
	LspProject proj;
	defer proj.free();
	CallHierarchyItem leaf = @item_at(@project(&proj), "/virtual/lib.c3", 1, 8);
	test::eq(leaf.name, "leaf");
	assert(leaf.kind == SymbolKind.FUNCTION);
	assert(leaf.uri.ends_with("lib.c3"));
	assert(leaf.selection_range.start.line == 1);
	assert(leaf.selection_range.start.character == 7);
	assert(leaf.range.start.line == 1);
}

fn void prepare_on_a_call_names_its_target() @test
{
	LspProject proj;
	defer proj.free();
	CallHierarchyItem run = @item_at(@project(&proj), "/virtual/app.c3", 13, 10);
	test::eq(run.name, "run");
	assert(run.uri.ends_with("app.c3"));
	assert(run.selection_range.start.line == 3);
}

fn void prepare_on_a_variable_finds_nothing() @test
{
	LspProject proj;
	defer proj.free();
	CallHierarchyItem[] items = call_hierarchy::prepare(@project(&proj), uri::from_file_path(tmem, "/virtual/app.c3"), { 12, 7 })!!;
	test::eq(items.len, 0);
}

fn void incoming_calls_group_call_sites_by_caller() @test
{
	LspProject proj;
	defer proj.free();
	CallHierarchyItem leaf = @item_at(@project(&proj), "/virtual/lib.c3", 1, 8);
	CallHierarchyIncomingCall[] calls = call_hierarchy::incoming(&proj, leaf)!!;
	test::eq(calls.len, 3);
	foreach (call : calls)
	{
		switch (call.from.name)
		{
			case "twice":
				test::eq(call.from_ranges.len, 2);
				assert(call.from_ranges[0].start.line == 2);
			case "bump":
				assert(call.from.kind == SymbolKind.METHOD);
				test::eq(call.from_ranges.len, 1);
			case "run":
				assert(call.from.uri.ends_with("app.c3"));
				test::eq(call.from_ranges.len, 2);
				assert(call.from_ranges[0].start.line == 7);
				assert(call.from_ranges[0].start.character == 14);
			default:
				unreachable("unexpected caller %s", call.from.name);
		}
	}
}

fn void outgoing_calls_group_call_sites_by_callee() @test
{
	LspProject proj;
	defer proj.free();
	CallHierarchyItem run = @item_at(@project(&proj), "/virtual/app.c3", 3, 8);
	CallHierarchyOutgoingCall[] calls = call_hierarchy::outgoing(&proj, run)!!;
	test::eq(calls.len, 3);
	foreach (call : calls)
	{
		switch (call.to.name)
		{
			case "bump":
				test::eq(call.from_ranges.len, 1);
				assert(call.from_ranges[0].start.line == 6);
			case "leaf":
				assert(call.to.uri.ends_with("lib.c3"));
				test::eq(call.from_ranges.len, 2);
			case "twice":
				test::eq(call.from_ranges.len, 1);
			default:
				unreachable("unexpected callee %s", call.to.name);
		}
	}
}

fn void outgoing_calls_skip_function_pointers() @test
{
	LspProject proj;
	defer proj.free();
	CallHierarchyItem main = @item_at(@project(&proj), "/virtual/app.c3", 10, 9);
	CallHierarchyOutgoingCall[] calls = call_hierarchy::outgoing(&proj, main)!!;
	test::eq(calls.len, 1);
	test::eq(calls[0].to.name, "run");
}

fn void calls_requests_decode_their_item() @test
{
	String json = `{"jsonrpc":"2.0","id":1,"method":"callHierarchy/incomingCalls","params":{"item":{"name":"leaf","kind":12,"tags":[],"uri":"file:///virtual/lib.c3","range":{"start":{"line":1,"character":0},"end":{"line":1,"character":28}},"selectionRange":{"start":{"line":1,"character":7},"end":{"line":1,"character":11}},"data":{"x":1}}}}`;
	LspMessage message = translator::decode(tmem, json)!!.message;
	assert(message.method == MessageKind.CALL_INCOMING);
	test::eq(message.params.call_hierarchy_calls.item.name, "leaf");
	assert(message.params.call_hierarchy_calls.item.selection_range.start.character == 7);
}

fn void calls_through_an_alias_reach_its_function() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/lib.c3", "module lib;\nfn int leaf(int x) => x + 1;\n");
	proj.workspace.process_file("/virtual/app.c3", "module app;\nimport lib;\nalias inc = lib::leaf;\nfn int run() => inc(1);\n");
	CallHierarchyItem leaf = @item_at(&proj, "/virtual/lib.c3", 1, 8);
	CallHierarchyIncomingCall[] incoming = call_hierarchy::incoming(&proj, leaf)!!;
	test::eq(incoming.len, 1);
	test::eq(incoming[0].from.name, "run");
	assert(incoming[0].from_ranges[0].start.character == 16);

	CallHierarchyOutgoingCall[] outgoing = call_hierarchy::outgoing(&proj, @item_at(&proj, "/virtual/app.c3", 3, 8))!!;
	test::eq(outgoing.len, 1);
	test::eq(outgoing[0].to.name, "leaf");
}

fn void incoming_calls_follow_aliases_into_files_without_the_name() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/lib.c3", "module lib;\nfn int leaf(int x) => x + 1;\n");
	proj.workspace.process_file("/virtual/mid.c3", "module mid;\nimport lib;\nalias inc = lib::leaf;\nfn int near() => inc(2);\n");
	proj.workspace.process_file("/virtual/app.c3", "module app;\nimport mid;\nfn int run() => mid::inc(1);\n");
	proj.workspace.process_file("/virtual/far.c3", "module far;\nimport mid;\nalias inc2 = mid::inc;\nfn int far_fn() => inc2(3);\n");
	CallHierarchyIncomingCall[] calls = call_hierarchy::incoming(&proj, @item_at(&proj, "/virtual/lib.c3", 1, 8))!!;
	test::eq(calls.len, 3);
	foreach (call : calls)
	{
		switch (call.from.name)
		{
			case "near":
			case "far_fn":
				break;
			case "run":
				assert(call.from_ranges[0].start.character == 21);
			default:
				unreachable("unexpected caller %s", call.from.name);
		}
	}
}
