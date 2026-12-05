module lsp::formatting_test @test;

import lsp;
import uri;
import std::io;

fn void test_format_function_and_braces()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String unformatted = "module app; fn int square(int x){ return x*x; }";
	Uri doc_uri = uri::from_file_path(mem, "/virtual/fmt.c3");
	defer doc_uri.free();

	proj.workspace.process_file("/virtual/fmt.c3", unformatted);

	FormattingOptions options = {
		.tab_size = 4,
		.insert_spaces = false,
		.insert_final_newline = true
	};

	TextEdit[] edits = formatting::format_document(&proj, doc_uri, options)!!;
	assert(edits.len == 1);
	String fmt_text = edits[0].newText;

	assert(fmt_text.contains("module app;\n"));
	assert(fmt_text.contains("fn int square(int x)\n{"));
	assert(fmt_text.contains("\treturn x * x;\n}"));
}

fn void test_format_generic_instantiations_stay_inline()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String unformatted = "module app; import std; fn void main() { List{int} items; } macro void m() { HashMap{String, List{int}} map; }";
	Uri doc_uri = uri::from_file_path(mem, "/virtual/fmt_gen.c3");
	defer doc_uri.free();

	proj.workspace.process_file("/virtual/fmt_gen.c3", unformatted);

	FormattingOptions options = {.tab_size = 2,.insert_spaces = true,.insert_final_newline = true };
	TextEdit[] edits = formatting::format_document(&proj, doc_uri, options)!!;
	assert(edits.len == 1);
	String fmt_text = edits[0].newText;

	assert(fmt_text.contains("List{int} items;"));
	assert(fmt_text.contains("HashMap{String, List{int}} map;"));
}

fn void test_format_macro_semicolon_and_for_loops()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String unformatted = "module app; fn void run(){ for(int i=0;i<10;i++){ int a=i+1; } @pool(){ int x=1; }; }";
	Uri doc_uri = uri::from_file_path(mem, "/virtual/fmt_macro.c3");
	defer doc_uri.free();

	proj.workspace.process_file("/virtual/fmt_macro.c3", unformatted);

	FormattingOptions options = {.tab_size = 4,.insert_spaces = false,.insert_final_newline = true };
	TextEdit[] edits = formatting::format_document(&proj, doc_uri, options)!!;
	assert(edits.len == 1);
	String fmt_text = edits[0].newText;

	assert(fmt_text.contains("for (int i = 0; i < 10; i++)"));
	assert(fmt_text.contains("@pool()"));
	assert(fmt_text.contains("};"));
}

fn void test_format_preserves_comments_and_doc_contracts()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String unformatted = `module app;
// Calculate square
<*
 @require x > 0
*>
fn int square(int x) => x * x;
`;
	Uri doc_uri = uri::from_file_path(mem, "/virtual/fmt_comments.c3");
	defer doc_uri.free();

	proj.workspace.process_file("/virtual/fmt_comments.c3", unformatted);

	FormattingOptions options = {.tab_size = 4,.insert_spaces = false,.insert_final_newline = true };
	TextEdit[] edits = formatting::format_document(&proj, doc_uri, options)!!;
	String fmt_text = formatting::apply_text_edits(tmem, unformatted, edits);

	assert(fmt_text.contains("// Calculate square"));
	assert(fmt_text.contains("@require x > 0"));
	assert(fmt_text.contains("fn int square(int x) => x * x;"));
}

fn void test_format_document_minimal_edits()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	// 1. When already formatted, returns 0 edits
	String formatted_code = "module app;\n\nfn void main()\n{\n\treturn;\n}\n";
	Uri doc_uri = uri::from_file_path(mem, "/virtual/fmt_min.c3");
	defer doc_uri.free();

	proj.workspace.process_file("/virtual/fmt_min.c3", formatted_code);

	FormattingOptions options = {.tab_size = 4,.insert_spaces = false,.insert_final_newline = true };
	TextEdit[] edits = formatting::format_document(&proj, doc_uri, options)!!;
	assert(edits.len == 0);

	// 2. When only one line in the middle is unformatted, only that line is edited
	String code_with_bad_line = "module app;\n\nfn void main()\n{\n    return;\n}\n";
	proj.workspace.process_file("/virtual/fmt_min.c3", code_with_bad_line);

	edits = formatting::format_document(&proj, doc_uri, options)!!;
	assert(edits.len == 1);
	assert(edits[0].range.start.line == 4);
	assert(edits[0].range.end.line == 5);
	assert(edits[0].newText == "\treturn;\n");
}

fn void test_format_range_selective_lines()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String unformatted = "module app;\n\nfn void a() { int x=1; }\nfn void b() { int y=2; }\n";
	Uri doc_uri = uri::from_file_path(mem, "/virtual/fmt_range.c3");
	defer doc_uri.free();

	proj.workspace.process_file("/virtual/fmt_range.c3", unformatted);

	LspRange range = {
		.start = {.line = 3,.character = 0 },
		.end = {.line = 3,.character = 25 }
	};

	FormattingOptions options = {.tab_size = 4,.insert_spaces = false,.insert_final_newline = false };
	TextEdit[] edits = formatting::format_range(&proj, doc_uri, range, options)!!;
	assert(edits.len == 1);
	assert(edits[0].range.start.line == 3);
}

fn void format_range_changes_only_the_lines_it_covers()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = "module app;\nfn void a() { int x=1; }\nfn void b(\n\tint y\n) { int z=2; }\nfn void c() { int w=3; }\n";
	Uri doc_uri = uri::from_file_path(mem, "/virtual/fmt_range_only.c3");
	defer doc_uri.free();
	proj.workspace.process_file("/virtual/fmt_range_only.c3", source);

	LspRange range = { .start = { .line = 3, .character = 0 }, .end = { .line = 3, .character = 0 } };
	FormattingOptions options = { .tab_size = 4, .insert_spaces = false, .insert_final_newline = true };
	TextEdit[] edits = formatting::format_range(&proj, doc_uri, range, options)!!;
	test::eq(formatting::apply_text_edits(tmem, source, edits), "module app;\nfn void a() { int x=1; }\nfn void b(int y)\n{\n\tint z = 2;\n}\nfn void c() { int w=3; }\n");
}

fn void format_range_past_last_token_changes_nothing()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String unformatted = "module app;\n\nfn void a() { int x=1; }\n\n\n\n";
	Uri doc_uri = uri::from_file_path(mem, "/virtual/fmt_tail.c3");
	defer doc_uri.free();
	proj.workspace.process_file("/virtual/fmt_tail.c3", unformatted);

	LspRange range = { .start = { .line = 5, .character = 0 }, .end = { .line = 5, .character = 0 } };
	FormattingOptions options = { .tab_size = 4, .insert_spaces = false, .insert_final_newline = false };
	TextEdit[] edits = formatting::format_range(&proj, doc_uri, range, options)!!;
	test::eq(edits.len, 0);
}

fn void test_format_refuses_code_that_does_not_parse()
{
	foreach (source : (String[]){ "module app;\nfn void main()\n{\n\tint i = 1 § 2;\n}\n", "module app;\nfn void main({\n" })
	{
		assert(@catch(formatting::format_source(tmem, source, formatting::DEFAULT_CONFIG)) == formatting::SYNTAX_ERROR, "%s", source);
	}
}

fn void test_format_featdef_keeps_its_name_apart()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	Uri doc_uri = uri::from_file_path(mem, "/virtual/fmt.c3");
	defer doc_uri.free();
	String source = "module app;\n$featdef  A ;\n$featdef B default true;\n$featdef C = A&!B;\n";
	proj.workspace.process_file("/virtual/fmt.c3", source);

	FormattingOptions options = { .tab_size = 4, .insert_spaces = false, .insert_final_newline = true };
	TextEdit[] edits = formatting::format_document(&proj, doc_uri, options)!!;
	test::eq(formatting::apply_text_edits(tmem, source, edits), "module app;\n$featdef A;\n$featdef B default true;\n$featdef C = A & !B;\n");
}
