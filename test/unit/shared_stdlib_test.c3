module lsp::shared_stdlib_test @test;
import lsp;
import lsp::core;
import lsp::server;
import lsp::workspace_fixture;
import analyzer::core;
import std::io;
import uri;

const String SHARED_SOURCE = "module std::shared;\nfn void shared_fn() {}\n";

fn void projects_share_parsed_stdlib_files()
{
	workspace_fixture::@in_workspace("c3_ls_shared_stdlib_test", {
		{ "std/shared.c3", SHARED_SOURCE },
		{ "ws/p1/project.json", `{ "sources": [ "a.c3" ] }` },
		{ "ws/p2/project.json", `{ "sources": [ "a.c3" ] }` },
	}; Path root)
	{
		String std_key = workspace_fixture::key(root, "std/shared.c3");
		LspProject* p1 = workspace_fixture::project_of(root, "ws/p1/a.c3");
		LspProject* p2 = workspace_fixture::project_of(root, "ws/p2/a.c3");
		assert(p1 != p2);
		assert(p1.workspace.ctx.files.get(std_key)!! == p2.workspace.ctx.files.get(std_key)!!);
		assert(p1.workspace.ctx.registry.functions.has_key("std::shared::shared_fn"));
		assert(p2.workspace.ctx.registry.functions.has_key("std::shared::shared_fn"));
	};
}

macro bool @offers(Path root, String path, String label)
{
	LspProject* proj = workspace_fixture::project_of(root, path);
	String text = "module app;\nimport std::shared;\nfn void main() { Thing t; t. }\n";
	proj.open_file({ .uri = workspace_fixture::doc_uri(root, path), .language_id = "c3", .version = 1, .text = text }, is_open: true);
	proj.update();
	foreach (item : completion::resolve(proj, uri::parse(tmem, workspace_fixture::doc_uri(root, path))!!, { .line = 2, .character = 29 })!!)
	{
		if (item.label == label) return true;
	}
	return false;
}

fn void projects_see_a_shared_file_through_their_own_features()
{
	workspace_fixture::@in_workspace("c3_ls_shared_stdlib_features_test", {
		{ "std/shared.c3", "module std::shared;\nstruct Thing { int a; }\nfn void Thing.only_with_fa(&self) @feat(FA) {}\nfn void Thing.only_without_fa(&self) @feat(!FA) {}\n" },
		{ "ws/p1/project.json", `{ "sources": [ "a.c3" ], "features": [ "FA" ] }` },
		{ "ws/p2/project.json", `{ "sources": [ "a.c3" ] }` },
	}; Path root)
	{
		assert(@offers(root, "ws/p1/a.c3", "only_with_fa"));
		assert(!@offers(root, "ws/p1/a.c3", "only_without_fa"));
		assert(!@offers(root, "ws/p2/a.c3", "only_with_fa"));
		assert(@offers(root, "ws/p2/a.c3", "only_without_fa"));
	};
}

fn void editing_a_shared_file_parses_a_private_copy()
{
	workspace_fixture::@in_workspace("c3_ls_shared_stdlib_edit_test", {
		{ "std/shared.c3", SHARED_SOURCE },
		{ "ws/p1/project.json", `{ "sources": [ "a.c3" ] }` },
		{ "ws/p2/project.json", `{ "sources": [ "a.c3" ] }` },
	}; Path root)
	{
		String std_key = workspace_fixture::key(root, "std/shared.c3");
		LspProject* p1 = workspace_fixture::project_of(root, "ws/p1/a.c3");
		LspProject* p2 = workspace_fixture::project_of(root, "ws/p2/a.c3");
		SourceFile* shared = server::project_manager.shared_files.files.get(std_key)!!;

		p1.open_file({ .uri = workspace_fixture::doc_uri(root, "std/shared.c3"), .language_id = "c3", .version = 1, .text = "module std::shared;\nfn void edited_fn() {}\n" }, is_open: true);
		p1.update();

		assert(p1.workspace.ctx.files.get(std_key)!! != shared);
		assert(p1.workspace.ctx.registry.functions.has_key("std::shared::edited_fn"));
		assert(!p1.workspace.ctx.registry.functions.has_key("std::shared::shared_fn"));
		assert(p2.workspace.ctx.files.get(std_key)!! == shared);
		assert(p2.workspace.ctx.registry.functions.has_key("std::shared::shared_fn"));
		assert(server::project_manager.shared_files.files.get(std_key)!!.content.contains("shared_fn"));
	};
}

fn void closing_a_stdlib_file_shares_it_again()
{
	workspace_fixture::@in_workspace("c3_ls_shared_stdlib_close_test", {
		{ "std/shared.c3", SHARED_SOURCE },
		{ "ws/p1/project.json", `{ "sources": [ "a.c3" ] }` },
		{ "ws/p2/project.json", `{ "sources": [ "a.c3" ] }` },
	}; Path root)
	{
		ProjectManager* pm = &server::project_manager;
		String key = workspace_fixture::key(root, "std/shared.c3");
		DocumentUri std_uri = workspace_fixture::doc_uri(root, "std/shared.c3");
		LspProject* p2 = workspace_fixture::project_of(root, "ws/p2/a.c3");
		LspProject* p1 = workspace_fixture::project_of(root, "ws/p1/a.c3");

		server::on_did_open(null, &&(DidOpenParams){ .document = { .uri = std_uri, .language_id = "c3", .version = 1, .text = SHARED_SOURCE } })!!;
		pm.update_all();
		server::on_did_close(null, &&(DidCloseParams){ .document = { .uri = std_uri } })!!;
		pm.update_all();
		SourceFile* shared = pm.shared_files.files.get(key)!!;
		assert(p1.workspace.ctx.files.get(key)!! == shared);
		assert(p2.workspace.ctx.files.get(key)!! == shared);
		assert(p1.workspace.ctx.registry.functions.has_key("std::shared::shared_fn"));

		// A save while open changes the disk; on close every project gets the saved version, shared.
		server::on_did_open(null, &&(DidOpenParams){ .document = { .uri = std_uri, .language_id = "c3", .version = 1, .text = SHARED_SOURCE } })!!;
		file::save(root.tappend("std/shared.c3")!!, "module std::shared;\nfn void saved_fn() {}\n")!!;
		server::on_did_close(null, &&(DidCloseParams){ .document = { .uri = std_uri } })!!;
		pm.update_all();
		shared = pm.shared_files.files.get(key)!!;
		assert(shared.content.contains("saved_fn"));
		assert(p1.workspace.ctx.files.get(key)!! == shared);
		assert(p2.workspace.ctx.files.get(key)!! == shared);
		assert(p2.workspace.ctx.registry.functions.has_key("std::shared::saved_fn"));
		assert(!p2.workspace.ctx.registry.functions.has_key("std::shared::shared_fn"));
	};
}
