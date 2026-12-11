module lsp::document_highlight_test;
import lsp, uri;

const String SOURCE = "module app;\nstruct Point { int x; int y; }\nfn int f(Point p)\n{\n\tint x = p.x;\n\treturn x + p.x;\n}\n";

macro String @highlighted(uint line, uint character)
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/highlight.c3", SOURCE);
	DString out = dstring::temp();
	DocumentHighlight[] found = references::highlights(&proj, uri::from_file_path(tmem, "/virtual/highlight.c3"), { line, character }) ?? {};
	foreach (h : found)
	{
		out.appendf("%d:%d ", h.range.start.line, h.range.start.character);
	}
	return out.str_view();
}

fn void a_local_highlights_its_uses_not_same_named_fields() @test
{
	test::eq(@highlighted(4, 5), "4:5 5:8 ");
}

fn void a_field_highlights_its_declaration_and_accesses() @test
{
	test::eq(@highlighted(4, 11), "1:19 4:11 5:14 ");
}

fn void a_brace_highlights_nothing() @test
{
	test::eq(@highlighted(3, 0), "");
}
