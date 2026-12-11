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

const String TWO_MODULES = "module a;\nimport std::math;\nfn void f()\n{\n\tio::printn(\"x\");\n}\nmodule b;\nfn void g()\n{\n\tList{int} l;\n}\n";

fn void a_missing_import_is_added_to_the_module_needing_it() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/imports.c3", TWO_MODULES);
	LspDiagnostic[] diags = {
		{ .range = { { 4, 1 }, { 4, 11 } }, .severity = 1, .source = "c3c", .message = "Did you mean the macro 'std::io::printn' in module std::io? If so please add 'import std::io'." },
		{ .range = { { 9, 1 }, { 9, 5 } }, .severity = 1, .source = "c3c", .message = "Did you mean the struct 'List' in module std::collections::list? If so please add 'import std::collections::list'." },
	};
	CodeAction[] actions = code_actions::get_code_actions(&proj, uri::from_file_path(tmem, "/virtual/imports.c3"), { .range = { { 4, 1 }, { 4, 1 } }, .context = { .diagnostics = diags } })!!;
	test::eq(actions.len, 2);
	test::eq(actions[0].title, "Add 'import std::io;'");
	TextEdit edit = actions[0].edit.documentChanges[0].edits[0];
	assert(edit.range.start.line == 0 && edit.range.start.character == 9);
	test::eq(edit.newText, "\nimport std::io;");
	test::eq(actions[1].title, "Add 'import std::collections::list;'");
	edit = actions[1].edit.documentChanges[0].edits[0];
	assert(edit.range.start.line == 6 && edit.range.start.character == 9);
	test::eq(edit.newText, "\nimport std::collections::list;");
}

fn void the_analyzer_hint_offers_the_import_too() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/imports.c3", TWO_MODULES);
	LspDiagnostic diag = { .range = { { 9, 1 }, { 9, 5 } }, .severity = 1, .source = "c3-analyzer", .message = "Did you mean the struct 'List' in module std::collections::list? If so please add 'import std::collections::list'." };
	CodeAction[] actions = code_actions::get_code_actions(&proj, uri::from_file_path(tmem, "/virtual/imports.c3"), { .range = { { 9, 1 }, { 9, 1 } }, .context = { .diagnostics = { diag } } })!!;
	test::eq(actions.len, 1);
	test::eq(actions[0].title, "Add 'import std::collections::list;'");
}

fn void one_import_is_offered_once() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/imports.c3", TWO_MODULES);
	LspDiagnostic diag = { .range = { { 4, 1 }, { 4, 11 } }, .severity = 1, .source = "c3c", .message = "Did you mean the macro 'std::io::printn' in module std::io? If so please add 'import std::io'." };
	CodeAction[] actions = code_actions::get_code_actions(&proj, uri::from_file_path(tmem, "/virtual/imports.c3"), { .range = { { 4, 1 }, { 4, 1 } }, .context = { .diagnostics = { diag, diag } } })!!;
	test::eq(actions.len, 1);
}

fn void an_import_leaves_the_comment_trailing_an_import() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/commented.c3", "module a;\nimport std::math; // for sqrt\nfn void f()\n{\n\tio::printn(\"x\");\n}\n");
	LspDiagnostic diag = { .range = { { 4, 1 }, { 4, 11 } }, .severity = 1, .source = "c3c", .message = "Did you mean the macro 'std::io::printn' in module std::io? If so please add 'import std::io'." };
	CodeAction[] actions = code_actions::get_code_actions(&proj, uri::from_file_path(tmem, "/virtual/commented.c3"), { .range = { { 4, 1 }, { 4, 1 } }, .context = { .diagnostics = { diag } } })!!;
	test::eq(actions.len, 1);
	TextEdit edit = actions[0].edit.documentChanges[0].edits[0];
	assert(edit.range.start.line == 0 && edit.range.start.character == 9);
	test::eq(edit.newText, "\nimport std::io;");
}

macro TextEdit @import_edit(String source, uint line, uint character)
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/comments.c3", source);
	LspDiagnostic diag = { .range = { { line, character }, { line, character + 9 } }, .severity = 1, .source = "c3c", .message = "Did you mean the macro 'std::io::print' in module std::io? If so please add 'import std::io'." };
	CodeAction[] actions = code_actions::get_code_actions(&proj, uri::from_file_path(tmem, "/virtual/comments.c3"), { .range = { { line, character }, { line, character } }, .context = { .diagnostics = { diag } } })!!;
	assert(actions.len == 1);
	return actions[0].edit.documentChanges[0].edits[0];
}

fn void an_import_stays_out_of_a_comment_running_past_an_import() @test
{
	TextEdit edit = @import_edit("module demo;\nimport something; /* aasd\nimport std::io;\n\nasd\nasd\nas\nd */\n\nfn void main()\n{\n    io::print(\"x\");\n}\n\nmodule something;\n", 11, 4);
	assert(edit.range.start.line == 0 && edit.range.start.character == 12);
	test::eq(edit.newText, "\nimport std::io;");
}

fn void an_import_leaves_comments_ending_on_an_import_line() @test
{
	TextEdit edit = @import_edit("module demo;\nimport something; /* c */ // trailing\nfn void main()\n{\n    io::print(\"x\");\n}\n\nmodule something;\n", 4, 4);
	assert(edit.range.start.line == 0 && edit.range.start.character == 12);
	test::eq(edit.newText, "\nimport std::io;");
}

fn void an_import_stays_out_of_a_doc_block_trailing_an_import() @test
{
	TextEdit edit = @import_edit("module demo;\n<* asdasd *>\nimport something; <* asd asd*> /* aasd\nimport std::io;\n\nasd\nasd\nas\nd */\n\nfn void main()\n{\n    io::print(\"x\");\n}\n\nmodule something;\n", 12, 4);
	assert(edit.range.start.line == 0 && edit.range.start.character == 12);
	test::eq(edit.newText, "\nimport std::io;");
}
