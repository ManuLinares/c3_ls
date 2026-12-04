module lsp::shared_source_sync_test @test;
import lsp;
import std::io;
import uri;

fn void edits_reach_every_project_that_loaded_the_file()
{
	workspace_fixture::@in_workspace("c3_ls_shared_source_sync_test", {
		{ "ws/p1/project.json", `{ "sources": [ "src/**", "../p2/src/**" ] }` },
		{ "ws/p2/project.json", `{ "sources": [ "src/**" ] }` },
		{ "ws/p1/src/main.c3", "module main;\nimport x;\nfn void main() { x::old_fn(); }\n" },
		{ "ws/p2/src/x.c3", "module x;\nfn void old_fn() {}\n" },
	}; Path root)
	{
		DocumentUri x_uri = workspace_fixture::doc_uri(root, "ws/p2/src/x.c3");
		String x_path = workspace_fixture::key(root, "ws/p2/src/x.c3");
		LspProject* p1 = workspace_fixture::project_of(root, "ws/p1/src/main.c3");

		server::on_did_open(null, &&(DidOpenParams){ .document = { .uri = x_uri, .language_id = "c3", .version = 1, .text = "module x;\nfn void old_fn() {}\n" } })!!;
		server::on_did_change(null, &&(DidChangeParams){ .document = { .uri = x_uri, .version = 2 }, .content_changes = { { .text = "module x;\nfn void old_fn() {}\nfn void new_fn() {}\n" } } })!!;
		server::project_manager.update_all();
		test::eq(symbols::query_workspace_symbols(p1, "new_fn")!!.len, 1);

		// Only the owner analyzes the file, so its errors are reported once.
		server::on_did_change(null, &&(DidChangeParams){ .document = { .uri = x_uri, .version = 3 }, .content_changes = { { .text = "module x;\nimport nosuch;\nfn void old_fn() {}\nfn void new_fn() {}\n" } } })!!;
		server::project_manager.update_all();
		LspProject* p2 = workspace_fixture::project_of(root, "ws/p2/src/x.c3");
		assert(p2.workspace.get_diagnostics(x_path).len > 0);
		test::eq(p1.workspace.get_diagnostics(x_path).len, 0);

		// Closing without saving brings back what is on disk.
		server::on_did_close(null, &&(DidCloseParams){ .document = { .uri = x_uri } })!!;
		server::project_manager.update_all();
		test::eq(symbols::query_workspace_symbols(p1, "new_fn")!!.len, 0);
		test::eq(symbols::query_workspace_symbols(p1, "old_fn")!!.len, 1);
	};
}
