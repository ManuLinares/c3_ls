module lsp::shared_source_sync_test @test;
import lsp;
import lsp::core;
import lsp::server;
import std::io;
import uri;

fn void edits_reach_every_project_that_loaded_the_file() => @pool()
{
	Path root = path::temp_directory(tmem)!!.tappend("c3_ls_shared_source_sync_test")!!;
	(void)path::rmtree(root);
	(void)path::mkdir(root.tappend("p1/src")!!, recursive: true);
	(void)path::mkdir(root.tappend("p2/src")!!, recursive: true);
	defer (void)path::rmtree(root);
	file::save(root.tappend("p1/project.json")!!, `{ "sources": [ "src/**", "../p2/src/**" ] }`)!!;
	file::save(root.tappend("p2/project.json")!!, `{ "sources": [ "src/**" ] }`)!!;
	file::save(root.tappend("p1/src/main.c3")!!, "module main;\nimport x;\nfn void main() { x::old_fn(); }\n")!!;
	file::save(root.tappend("p2/src/x.c3")!!, "module x;\nfn void old_fn() {}\n")!!;
	DocumentUri x_uri = uri::from_file_path(tmem, (String)root.tappend("p2/src/x.c3")!!).to_raw_string(tmem);
	String old_std = server::std_path.copy(tmem);
	server::set_std_path("");
	defer server::set_std_path(old_std);

	server::project_manager.init(mem);
	defer server::project_manager.free();
	server::project_manager.add_workspace_folder({ .uri = uri::from_file_path(tmem, (String)root).to_raw_string(tmem) });
	server::project_manager.initial_process_all();
	LspProject* p1 = server::project_manager.get_or_create_project_for_path(uri::from_file_path(tmem, (String)root.tappend("p1/src/main.c3")!!).path);

	server::on_did_open(null, &&(DidOpenParams){ .document = { .uri = x_uri, .language_id = "c3", .version = 1, .text = "module x;\nfn void old_fn() {}\n" } })!!;
	server::on_did_change(null, &&(DidChangeParams){ .document = { .uri = x_uri, .version = 2 }, .content_changes = { { .text = "module x;\nfn void old_fn() {}\nfn void new_fn() {}\n" } } })!!;
	server::project_manager.update_all();
	test::eq(symbols::query_workspace_symbols(p1, "new_fn")!!.len, 1);

	// Only the owner analyzes the file, so its errors are reported once.
	server::on_did_change(null, &&(DidChangeParams){ .document = { .uri = x_uri, .version = 3 }, .content_changes = { { .text = "module x;\nimport nosuch;\nfn void old_fn() {}\nfn void new_fn() {}\n" } } })!!;
	server::project_manager.update_all();
	String x_path = uri::parse(tmem, x_uri)!!.path;
	LspProject* p2 = server::project_manager.get_or_create_project_for_path(x_path);
	assert(p2.workspace.get_diagnostics(x_path).len > 0);
	test::eq(p1.workspace.get_diagnostics(x_path).len, 0);

	// Closing without saving brings back what is on disk.
	server::on_did_close(null, &&(DidCloseParams){ .document = { .uri = x_uri } })!!;
	server::project_manager.update_all();
	test::eq(symbols::query_workspace_symbols(p1, "new_fn")!!.len, 0);
	test::eq(symbols::query_workspace_symbols(p1, "old_fn")!!.len, 1);
}
