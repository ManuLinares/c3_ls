module lsp::type_definition_test;
import lsp, uri;

const String SOURCE = "module app;\nstruct Point { int x; int y; }\nstruct Line { Point a; Point b; }\nfn Point* make() => null;\nfn void main()\n{\n\tLine l;\n\tPoint[] ps;\n\tPoint* q = make();\n\tint n = l.a.x + ps.len;\n}\n";

<*
 Line of the type declaration "type definition" at `line`:`character` jumps to, or -1 for none.
*>
macro int @type_line(uint line, uint character)
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/types.c3", SOURCE);
	LspLocation[] found = definition::goto_type_definition(&proj, uri::from_file_path(tmem, "/virtual/types.c3"), { line, character }) ?? {};
	if (!found.len) return -1;
	assert(found.len == 1);
	return (int)found[0].range.start.line;
}

fn void a_variable_goes_to_its_struct() @test
{
	test::eq(@type_line(9, 9), 2);
}

fn void a_member_goes_to_its_type() @test
{
	test::eq(@type_line(9, 11), 1);
}

fn void a_slice_goes_to_its_element_type() @test
{
	test::eq(@type_line(9, 17), 1);
}

fn void a_call_goes_to_its_return_type() @test
{
	test::eq(@type_line(8, 13), 1);
}

fn void a_declared_pointer_goes_to_its_pointee() @test
{
	test::eq(@type_line(8, 8), 1);
}

fn void a_builtin_type_goes_nowhere() @test
{
	test::eq(@type_line(9, 5), -1);
}
