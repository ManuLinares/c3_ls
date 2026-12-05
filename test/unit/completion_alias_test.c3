module lsp::completion_alias_test @test;
import lsp, uri;

const String OTHER = "module other;\nfn int add(int a, int b) => a + b;\nint counter;\nalias plus = add;\nalias plus_again = plus;\nalias count_alias = counter;\n";

<*
 The completion item labelled `label` after typing `typed` in `main`.
*>
macro CompletionItem item_after(String typed, String label)
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/other.c3", OTHER);
	proj.workspace.process_file("/virtual/app.c3", string::tformat("module app;\nimport other;\nfn void main()\n{\n\t%s\n}\n", typed));
	Uri u = uri::from_file_path(tmem, "/virtual/app.c3");
	foreach (item : completion::resolve(&proj, u, { .line = 4, .character = 1 + (uint)typed.len })!!)
	{
		if (item.label == label) return { .kind = item.kind, .insertText = item.insertText.tcopy() };
	}
	return {};
}

fn void function_alias_completes_as_function()
{
	CompletionItem item = item_after("plu", "plus");
	test::eq(item.kind, CompletionItemKind.FUNCTION);
	test::eq(item.insertText, "other::plus(${1:a}, ${2:b})");
	test::eq(item_after("ad", "add").insertText, "other::add(${1:a}, ${2:b})");
	test::eq(item_after("plus_a", "plus_again").insertText, "other::plus_again(${1:a}, ${2:b})");
}

fn void variable_alias_completes_as_variable()
{
	test::eq(item_after("count_a", "count_alias").kind, CompletionItemKind.VARIABLE);
}
