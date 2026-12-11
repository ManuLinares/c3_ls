module lsp::config_reload_test @test;
import lsp;
import lsp::core;
import lsp::server;
import lsp::workspace_fixture;
import std::io;
import uri;

fn void edited_project_config_is_reloaded() => @pool()
{
	Path root = path::temp_directory(tmem)!!.tappend("c3_ls_config_reload_test")!!;
	(void)path::rmtree(root);
	(void)path::mkdir(root.tappend("a")!!, recursive: true);
	(void)path::mkdir(root.tappend("b")!!, recursive: true);
	defer (void)path::rmtree(root);
	String a_file = (String)root.tappend("a/x.c3")!!;
	String b_file = (String)root.tappend("b/y.c3")!!;
	String unsaved_file = (String)root.tappend("a/unsaved.c3")!!;
	file::save(a_file, "module x;\n")!!;
	file::save(b_file, "module y;\n")!!;
	Path config = root.tappend("project.json5")!!;
	file::save(config, `{ "sources": [ "a/**" ] }`)!!;
	DocumentUri config_uri = uri::from_file_path(tmem, (String)config).to_raw_string(tmem);
	String a_key = uri::from_file_path(tmem, a_file).path;
	String b_key = uri::from_file_path(tmem, b_file).path;
	String unsaved_key = uri::from_file_path(tmem, unsaved_file).path;

	String old_std = server::std_path.copy(tmem);
	server::set_std_path("");
	defer server::set_std_path(old_std);
	server::project_manager.init(mem);
	defer server::project_manager.free();
	server::project_manager.add_workspace_folder({ .uri = uri::from_file_path(tmem, (String)root).to_raw_string(tmem) });
	server::project_manager.initial_process_all();
	LspProject* proj = server::project_manager.get_or_create_project_for_path(a_key);
	proj.open_file({ .uri = uri::from_file_path(tmem, unsaved_file).to_raw_string(tmem), .language_id = "c3", .version = 1, .text = "module unsaved;\n" }, is_open: true);
	proj.update();
	assert(proj.files.has_key(a_key));
	assert(!proj.files.has_key(b_key));

	file::save(config, `{ "sources": [ "b/**" ] }`)!!;
	server::on_did_change_watched(null, &&(DidChangeWatchedFilesParams){ .changes = { { .uri = config_uri, .type = 2 } } })!!;
	assert(!proj.files.has_key(a_key));
	assert(proj.files.has_key(b_key));
	// The open document the config no longer builds becomes a free file, with its text.
	assert(!proj.files.has_key(unsaved_key));
	test::eq(server::project_manager.default_project.files[unsaved_key]!!.text, "module unsaved;\n");

	// A client without file watching reports the config's save instead.
	file::save(config, `{ "sources": [ "a/**" ] }`)!!;
	server::on_did_save(null, &&(DidSaveParams){ .document = { .uri = config_uri } })!!;
	assert(proj.files.has_key(a_key));
	assert(!proj.files.has_key(b_key));

	// A config that does not parse keeps the previous one.
	file::save(config, `{ "sources": [ `)!!;
	server::on_did_save(null, &&(DidSaveParams){ .document = { .uri = config_uri } })!!;
	assert(proj.files.has_key(a_key));
}

fn void config_of_folder_sent_with_trailing_slash_is_reloaded() => @pool()
{
	Path root = path::temp_directory(tmem)!!.tappend("c3_ls_config_reload_slash_test")!!;
	(void)path::rmtree(root);
	(void)path::mkdir(root.tappend("a")!!, recursive: true);
	(void)path::mkdir(root.tappend("b")!!, recursive: true);
	defer (void)path::rmtree(root);
	file::save(root.tappend("a/x.c3")!!, "module x;\n")!!;
	file::save(root.tappend("b/y.c3")!!, "module y;\n")!!;
	Path config = root.tappend("project.json")!!;
	file::save(config, `{ "sources": [ "a/**" ] }`)!!;
	String b_key = uri::from_file_path(tmem, (String)root.tappend("b/y.c3")!!).path;

	String old_std = server::std_path.copy(tmem);
	server::set_std_path("");
	defer server::set_std_path(old_std);
	server::project_manager.init(mem);
	defer server::project_manager.free();
	server::project_manager.add_workspace_folder({ .uri = string::tformat("%s/", uri::from_file_path(tmem, (String)root).to_raw_string(tmem)) });
	server::project_manager.initial_process_all();
	LspProject* proj = server::project_manager.get_or_create_project_for_path(uri::from_file_path(tmem, (String)root.tappend("a/x.c3")!!).path);
	assert(!proj.files.has_key(b_key));

	file::save(config, `{ "sources": [ "b/**" ] }`)!!;
	server::on_did_change_watched(null, &&(DidChangeWatchedFilesParams){ .changes = { { .uri = uri::from_file_path(tmem, (String)config).to_raw_string(tmem), .type = 2 } } })!!;
	assert(proj.files.has_key(b_key));
}

fn void config_created_in_a_plain_folder_makes_it_a_project()
{
	workspace_fixture::@in_workspace("c3_ls_config_created_test", {
		{ "ws/src/loose.c3", "module loose;\n" },
	}; Path root)
	{
		ProjectManager* pm = &server::project_manager;
		String key = workspace_fixture::key(root, "ws/src/loose.c3");
		DocumentUri loose_uri = workspace_fixture::doc_uri(root, "ws/src/loose.c3");
		server::on_did_open(null, &&(DidOpenParams){ .document = { .uri = loose_uri, .language_id = "c3", .version = 1, .text = "module loose;\nfn void unsaved_fn() {}\n" } })!!;
		pm.update_all();
		assert(workspace_fixture::project_of(root, "ws/src/loose.c3") == &pm.default_project);

		file::save(root.tappend("ws/project.json")!!, `{ "sources": [ "src/**" ] }`)!!;
		server::on_did_change_watched(null, &&(DidChangeWatchedFilesParams){ .changes = { { .uri = workspace_fixture::doc_uri(root, "ws/project.json"), .type = 1 } } })!!;
		pm.update_all();
		test::eq(pm.projects.len(), 1);
		assert(!pm.default_project.files.has_key(key));

		LspProject* proj = workspace_fixture::project_of(root, "ws/src/loose.c3");
		assert(proj != &pm.default_project);
		// The editor's unsaved text moved with the document.
		assert(proj.files[key]!!.is_open);
		test::eq(symbols::query_workspace_symbols(proj, "unsaved_fn")!!.len, 1);
		assert(!pm.default_project.files.has_key(key));
	};
}

fn void project_attached_on_request_takes_documents_opened_before_its_config()
{
	workspace_fixture::@in_workspace("c3_ls_config_attach_test", {
		{ "ws/src/loose.c3", "module loose;\n" },
	}; Path root)
	{
		ProjectManager* pm = &server::project_manager;
		String key = workspace_fixture::key(root, "ws/src/loose.c3");
		server::on_did_open(null, &&(DidOpenParams){ .document = { .uri = workspace_fixture::doc_uri(root, "ws/src/loose.c3"), .language_id = "c3", .version = 1, .text = "module loose;\nfn void unsaved_fn() {}\n" } })!!;
		pm.update_all();

		// No watcher event: the next request finds the config.
		file::save(root.tappend("ws/project.json")!!, `{ "sources": [ "src/**" ] }`)!!;
		LspProject* proj = workspace_fixture::project_of(root, "ws/src/loose.c3");
		pm.update_all();
		assert(proj != &pm.default_project);
		assert(proj.files[key]!!.is_open);
		test::eq(symbols::query_workspace_symbols(proj, "unsaved_fn")!!.len, 1);
		assert(!pm.default_project.files.has_key(key));
	};
}
