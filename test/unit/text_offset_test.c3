module lsp::text_offset_test;
import lsp, analyzer;

fn void characters_count_utf16_units() @test
{
	// `é` is one UTF-16 unit and two bytes; the emoji two units and four bytes.
	String text = "module app;\nString s = \"é😀x\";\n";
	test::eq(utils::compute_byte_offset(text, 1, 15), text.index_of_char('x')!!);
	test::eq(utils::compute_byte_offset(text, 1, 100), text.len - 1);
	test::eq(utils::compute_byte_offset(text, 5, 0), text.len);
}

fn void expression_start_skips_unbalanced_brackets_of_other_kinds() @test
{
	// Half-typed brackets of another kind inside the call must not end it early.
	String[*] srcs = {
		"module t;\nstruct Sx { int x; }\nfn Sx g(int v) => {};\nfn void f()\n{\n\tint[2] a;\n\tint y = g(a[1]).x;\n\t(void)y;\n}\n",
		"module t;\nfn void f()\n{\n\tg(a[).x;\n}\n",
		"module t;\nfn void f()\n{\n\tg(a]).x;\n}\n",
	};
	String[*] wanted = { "g(a[1])", "g(a[)", "g(a])" };
	foreach (i, src : srcs)
	{
		LspProject proj;
		proj.init(mem);
		defer proj.free();
		proj.workspace.process_file("/virtual/start.c3", src);
		SourceFile* sf = proj.workspace.get_source_file_by_path("/virtual/start.c3")!!;
		sz end = src.index_of(").x")!! + 1;
		sz start = utils::scan_base_expression_start(sf, end);
		test::eq(src[start:end - start], wanted[i]);
	}
}
