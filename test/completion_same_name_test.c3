module lsp::completion_same_name_test @test;
import lsp, uri;

fn void same_name_functions_listed_per_module()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/logger.c3", "module logger;\nfn void init() {}\n");
	proj.workspace.process_file("/virtual/gfx.c3", "module gfx;\nfn void init(int x) {}\n");
	proj.workspace.process_file("/virtual/app.c3", "module app;\nimport logger;\nfn void main()\n{\n\tini\n}\n");
	Uri u = uri::from_file_path(tmem, "/virtual/app.c3");
	String logger_sort;
	String gfx_sort;
	foreach (item : completion::resolve(&proj, u, { .line = 4, .character = 4 })!!)
	{
		if (item.label != "init") continue;
		if (item.insertText.starts_with("logger::init(")) logger_sort = item.sortText;
		if (item.insertText.starts_with("gfx::init(")) gfx_sort = item.sortText;
	}
	assert(logger_sort.len, "logger::init missing");
	assert(gfx_sort.len, "gfx::init missing");
	assert(logger_sort.compare_to(gfx_sort) < 0, "imported logger::init must rank first");
}
