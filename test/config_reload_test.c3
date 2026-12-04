module lsp::config_reload_test @test;
import lsp;
import lsp::core;
import lsp::server;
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
	DocumentUri config_uri = (DocumentUri)uri::from_file_path(tmem, (String)config).to_raw_string(tmem);
	String a_key = uri::from_file_path(tmem, a_file).path;
	String b_key = uri::from_file_path(tmem, b_file).path;
	String unsaved_key = uri::from_file_path(tmem, unsaved_file).path;

	String old_std = server::std_path.copy(tmem);
	server::set_std_path("");
	defer server::set_std_path(old_std);
	server::project_manager.init(mem);
	defer server::project_manager.free();
	server::project_manager.add_workspace_folder({ .uri = (LspUri)uri::from_file_path(tmem, (String)root).to_raw_string(tmem) });
	server::project_manager.initial_process_all();
	LspProject* proj = server::project_manager.get_or_create_project_for_path(a_key);
	proj.open_file({ .uri = (DocumentUri)uri::from_file_path(tmem, unsaved_file).to_raw_string(tmem), .language_id = "c3", .version = 1, .text = "module unsaved;\n" }, is_open: true);
	proj.update();
	assert(proj.files.has_key(a_key));
	assert(!proj.files.has_key(b_key));

	file::save(config, `{ "sources": [ "b/**" ] }`)!!;
	server::on_did_change_watched(null, &&(DidChangeWatchedFilesParams){ .changes = { { .uri = config_uri, .type = 2 } } })!!;
	assert(!proj.files.has_key(a_key));
	assert(proj.files.has_key(b_key));
	test::eq(proj.files[unsaved_key]!!.text, "module unsaved;\n");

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
