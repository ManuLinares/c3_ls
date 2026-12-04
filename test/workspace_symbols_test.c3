module lsp::workspace_symbols_test @test;

import lsp, std::io, uri;

fn void test_workspace_symbols_query_filtering()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String file1 = "module math_lib;\nfn int calculate_fast(int a) { return a * 2; }\nfn int calculate_precise(int a) { return a * 3; }\n";
	String file2 = "module render_lib;\nstruct TextureBuffer { int width; int height; }\nfn void render_frame() {}\n";

	proj.workspace.process_file("/virtual/math.c3", file1);
	proj.workspace.process_file("/virtual/render.c3", file2);
	// 1. Query "calculate" (should match both functions in math_lib)
	SymbolInformation[] math_syms = symbols::query_workspace_symbols(&proj, "calculate")!!;
	assert(math_syms.len >= 2);
	bool found_fast = false;
	bool found_precise = false;
	foreach (s : math_syms)
	{
		if (s.name == "calculate_fast") found_fast = true;
		if (s.name == "calculate_precise") found_precise = true;
	}
	assert(found_fast);
	assert(found_precise);
	// 2. Query "Texture" (should match TextureBuffer struct and its fields)
	SymbolInformation[] tex_syms = symbols::query_workspace_symbols(&proj, "texture")!!;
	assert(tex_syms.len >= 1);
	assert(tex_syms[0].name == "TextureBuffer");
	assert(tex_syms[0].kind == STRUCT);
	// 3. Query empty string (returns all symbols)
	SymbolInformation[] all_syms = symbols::query_workspace_symbols(&proj, "")!!;
	assert(all_syms.len >= 5);
}

fn void symbols_shared_by_projects_are_listed_once() => @pool()
{
	Path root = path::temp_directory(tmem)!!.tappend("c3_ls_shared_symbols_test")!!;
	(void)path::rmtree(root);
	(void)path::mkdir(root.tappend("std")!!, recursive: true);
	(void)path::mkdir(root.tappend("p1")!!, recursive: true);
	(void)path::mkdir(root.tappend("p2")!!, recursive: true);
	defer (void)path::rmtree(root);
	file::save(root.tappend("std/shared.c3")!!, "module std::shared;\nfn void shared_fn() {}\n")!!;
	file::save(root.tappend("p1/project.json")!!, `{}`)!!;
	file::save(root.tappend("p2/project.json")!!, `{}`)!!;

	String old_std = server::std_path.copy(tmem);
	server::set_std_path((String)root.tappend("std")!!);
	defer server::set_std_path(old_std);
	server::project_manager.init(mem);
	defer server::project_manager.free();
	server::project_manager.add_workspace_folder({ .uri = (LspUri)uri::from_file_path(tmem, (String)root).to_raw_string(tmem) });
	server::project_manager.initial_process_all();

	test::eq(server::workspace_symbols("shared_fn").len, 1);
}
