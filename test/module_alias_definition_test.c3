module lsp::module_alias_definition_test @test;
import lsp, uri;

const String SRC = "module lib;\nfn void hello() {}\nmodule app;\nimport lib;\nalias lb = module lib;\nfn void main()\n{\n\tlb::hello();\n}\n";

<*
 Line of the definition found at `character` on the `lb::hello();` line.
*>
macro uint definition_line(uint character)
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/app.c3", SRC);
	Uri u = uri::from_file_path(tmem, "/virtual/app.c3");
	LspLocation[] locs = definition::goto_definition(&proj, u, { .line = 7, .character = character })!!;
	assert(locs.len == 1, "%d locations", locs.len);
	return locs[0].range.start.line;
}

fn void module_alias_name_goes_to_its_alias()
{
	uint line = definition_line(1);
	assert(line == 4, "went to line %d", line);
}

fn void name_after_module_alias_goes_to_its_declaration()
{
	uint line = definition_line(6);
	assert(line == 1, "went to line %d", line);
}
