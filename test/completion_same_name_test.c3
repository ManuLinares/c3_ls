module lsp::completion_same_name_test @test;
import lsp, uri, std::collections::list, std::sort;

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

<*
 Inserted text of each `Foo` offered after typing `typed` in `app`, which
 imports `imports`, keyed by its `data`; `ma` and `mb` both declare `Foo`.
*>
macro String[] foo_inserts(String imports, String typed, uint line, uint character)
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/ma.c3", "module ma;\nstruct Foo { int x; }\n");
	proj.workspace.process_file("/virtual/mb.c3", "module mb;\nstruct Foo { int y; }\n");
	proj.workspace.process_file("/virtual/app.c3", string::tformat("module app;\n%s\n%s", imports, typed));
	Uri u = uri::from_file_path(tmem, "/virtual/app.c3");
	String[2] out = { "-", "-" };
	foreach (item : completion::resolve(&proj, u, { .line = line, .character = character })!!)
	{
		if (item.label != "Foo") continue;
		if (item.data == "symbol:ma:Foo") out[0] = item.insertText.tcopy();
		if (item.data == "symbol:mb:Foo") out[1] = item.insertText.tcopy();
	}
	return alloc::clone_slice(tmem, out[..]);
}

fn void same_named_types_qualified_when_ambiguous()
{
	test::eq(foo_inserts("import ma, mb;", "fn void main()\n{\n\tFo\n}\n", 4, 3), (String[]){ "ma::Foo", "mb::Foo" });
	test::eq(foo_inserts("import ma, mb;", "fn Fo\n", 2, 5), (String[]){ "ma::Foo", "mb::Foo" });
}

fn void same_named_type_bare_when_only_one_visible()
{
	test::eq(foo_inserts("import ma;", "fn void main()\n{\n\tFo\n}\n", 4, 3), (String[]){ "Foo", "mb::Foo" });
	test::eq(foo_inserts("import ma;", "fn Fo\n", 2, 5), (String[]){ "Foo", "mb::Foo" });
}

<*
 `data` = inserted text of each item labelled `label` after typing at the end of
 line 3 of `app_src`, with `lib_src` also in the project; sorted by `data`.
*>
macro String[] inserts_by_module(String lib_src, String app_src, String label)
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/lib.c3", lib_src);
	proj.workspace.process_file("/virtual/app.c3", app_src);
	Uri u = uri::from_file_path(tmem, "/virtual/app.c3");
	List{String} out;
	out.tinit();
	foreach (item : completion::resolve(&proj, u, { .line = 3, .character = (uint)app_src.tsplit("\n")[3].len })!!)
	{
		if (item.label == label) out.push(string::tformat("%s=%s", item.data, item.insertText));
	}
	quicksort(out.array_view());
	return out.array_view();
}

fn void own_module_type_written_bare()
{
	test::eq(inserts_by_module("module ma;\nstruct Foo { int x; }\n", "module app;\nimport ma;\nstruct Foo { int z; }\nfn Fo\n", "Foo"),
		(String[]){ "symbol:app:Foo=Foo", "symbol:ma:Foo=ma::Foo" });
}

fn void generic_module_type_yields_to_plain_one()
{
	test::eq(inserts_by_module("module ga <Type>;\nstruct Rng { Type x; }\nmodule ma;\nstruct Rng { int x; }\n", "module app;\nimport ma, ga;\n\nfn Rn\n", "Rng"),
		(String[]){ "symbol:ga:Rng=ga::Rng", "symbol:ma:Rng=Rng" });
}

fn void std_core_type_yields_to_imported_one()
{
	test::eq(inserts_by_module("module std::core::kinds;\nenum TypeKind { CORE }\nmodule ma;\nenum TypeKind { MINE }\n", "module app;\nimport ma;\n\nfn TypeKi\n", "TypeKind"),
		(String[]){ "symbol:ma:TypeKind=TypeKind", "symbol:std::core::kinds:TypeKind=kinds::TypeKind" });
}

fn void type_not_compiled_for_target_does_not_make_name_ambiguous()
{
	test::eq(inserts_by_module("module ma;\nstruct Pool { int x; }\nmodule mb;\nstruct Pool @feat(NOT_A_FEATURE) { int y; }\n", "module app;\nimport ma, mb;\n\nfn Poo\n", "Pool"),
		(String[]){ "symbol:ma:Pool=Pool", "symbol:mb:Pool=mb::Pool" });
}
