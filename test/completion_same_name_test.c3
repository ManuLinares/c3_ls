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

fn void equal_rank_same_names_cut_by_module()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	DString fill;
	fill.tinit();
	fill.append("module filler;\n");
	for (int i = 0; i < completion::MAX_ITEMS - 1; i++) fill.appendf("fn void pa_%d() {}\n", i);
	proj.workspace.process_file("/virtual/filler.c3", fill.str_view());
	foreach (mod : (String[]){ "x11", "gfx", "wl" })
	{
		proj.workspace.process_file(string::tformat("/virtual/%s.c3", mod), string::tformat("module %s;\nfn void pz() {}\n", mod));
	}
	proj.workspace.process_file("/virtual/app.c3", "module app;\nfn void main()\n{\n\tp\n}\n");
	Uri u = uri::from_file_path(tmem, "/virtual/app.c3");
	String kept;
	foreach (item : completion::resolve(&proj, u, { .line = 3, .character = 2 })!!)
	{
		if (item.label == "pz") kept = item.insertText;
	}
	test::eq(kept, "gfx::pz();");
}

fn void function_alias_is_one_symbol_with_module_path()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/lib.c3", "module lib;\nfn void dt() @feat(!WIN32) {}\n");
	proj.workspace.process_file("/virtual/lib_win.c3", "module lib @feat(WIN32);\nfn void dt_w() {}\nalias dt = dt_w;\n");
	proj.workspace.process_file("/virtual/app.c3", "module app;\nimport lib;\nfn void main()\n{\n\tdt\n}\n");
	Uri u = uri::from_file_path(tmem, "/virtual/app.c3");
	int count;
	foreach (item : completion::resolve(&proj, u, { .line = 4, .character = 3 })!!)
	{
		if (item.label != "dt") continue;
		count++;
		assert(item.insertText.starts_with("lib::dt"), "inserted as %s", item.insertText);
	}
	test::eq(count, 1);
}
