module lsp::selection_range_test;
import lsp, uri;

const String SOURCE = "module app;\nfn int f(int a, int b)\n{\n\treturn (a + b) * 2;\n}\n";

<*
 The ranges selection grows through from `line`:`character`, innermost first.
*>
macro String @chain(uint line, uint character)
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/select.c3", SOURCE);
	SelectionRange[] found = selection_ranges::get_selection_ranges(&proj, uri::from_file_path(tmem, "/virtual/select.c3"), { { line, character } })!!;
	assert(found.len == 1);
	DString out = dstring::temp();
	for (SelectionRange* r = &found[0]; r; r = r.parent)
	{
		out.appendf("%d:%d-%d:%d ", r.range.start.line, r.range.start.character, r.range.end.line, r.range.end.character);
	}
	return out.str_view();
}

fn void selection_grows_from_a_name_to_its_function() @test
{
	test::eq(@chain(3, 9), "3:9-3:10 3:9-3:14 3:8-3:15 3:8-3:19 3:1-3:20 2:0-4:1 1:0-4:1 ");
}

fn void each_position_gets_its_own_chain() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/select.c3", SOURCE);
	SelectionRange[] found = selection_ranges::get_selection_ranges(&proj, uri::from_file_path(tmem, "/virtual/select.c3"), { { 3, 9 }, { 3, 13 } })!!;
	assert(found.len == 2);
	assert(found[0].range.start.character == 9);
	assert(found[1].range.start.character == 13);
}
