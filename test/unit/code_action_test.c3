module lsp::code_action_test;
import lsp, uri;

const String SHAPES = "module app;\ninterface Shape\n{\n\tfn float area();\n\tfn void scale(float factor);\n}\ninterface Named\n{\n\tfn String name();\n}\ninterface Solid : Shape\n{\n\tfn float volume();\n}\nstruct Cube (Solid, Named) { float side; }\nfn float Cube.area(&self) @dynamic => self.side;\n";

macro CodeAction[] @actions_at(LspProject* proj, String path, String source, uint line, uint character)
{
	proj.init(mem);
	proj.workspace.process_file(path, source);
	return code_actions::get_code_actions(proj, uri::from_file_path(tmem, path), { .range = { { line, character }, { line, character } } })!!;
}

fn void a_type_missing_interface_methods_gets_stubs() @test
{
	LspProject proj;
	defer proj.free();
	CodeAction[] actions = @actions_at(&proj, "/virtual/cube.c3", SHAPES, 14, 7);
	test::eq(actions.len, 1);
	test::eq(actions[0].title, "Implement missing interface methods");
	TextEdit[] edits = actions[0].edit.documentChanges[0].edits;
	test::eq(edits.len, 1);
	assert(edits[0].range.start.line == 14 && edits[0].range.start.character == 42);
	test::eq(edits[0].newText, "\n\nfn float Cube.volume(&self) @dynamic\n{\n\tunreachable(\"Not implemented\");\n}\n\nfn String Cube.name(&self) @dynamic\n{\n\tunreachable(\"Not implemented\");\n}\n\nfn void Cube.scale(&self, float factor) @dynamic\n{\n\tunreachable(\"Not implemented\");\n}\n");
}

fn void a_type_implementing_everything_gets_nothing() @test
{
	LspProject proj;
	defer proj.free();
	CodeAction[] actions = @actions_at(&proj, "/virtual/full.c3", "module app;\ninterface Shape\n{\n\tfn float area();\n}\nstruct Square (Shape) { float side; }\nfn float Square.area(&self) @dynamic => self.side;\n", 5, 7);
	test::eq(actions.len, 0);
}

fn void outside_a_type_nothing_is_offered() @test
{
	LspProject proj;
	defer proj.free();
	CodeAction[] actions = @actions_at(&proj, "/virtual/cube.c3", SHAPES, 15, 3);
	test::eq(actions.len, 0);
}
