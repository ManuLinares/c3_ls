module lsp::project_ownership_test @test;
import lsp, lsp::core, lsp::server, lsp::workspace_fixture, std::io;

const String SOURCES_NOTE = "Not in the project's sources: compiler checks are off. Add it to \"sources\" in project.json for full diagnostics.";

macro bool @has_message(LspDiagnostic[] diags, String message)
{
	foreach (d : diags)
	{
		if (d.message == message) return true;
	}
	return false;
}

fn void file_outside_sources_of_a_known_project_is_free()
{
	workspace_fixture::@in_workspace("c3_ls_ownership_known_test", {
		{ "ws/project.json", `{ "sources": [ "src/**" ] }` },
		{ "ws/src/shapes.c3", "module shapes;\nstruct Gizmo { int x; }\n" },
		{ "ws/scratch.c3", "module scratch;\nimport shapes;\n" },
	}; Path root)
	{
		ProjectManager* pm = &server::project_manager;
		assert(workspace_fixture::project_of(root, "ws/src/shapes.c3") != &pm.default_project);

		server::on_did_open(null, &&(DidOpenParams){ .document = { .uri = workspace_fixture::doc_uri(root, "ws/scratch.c3"), .language_id = "c3", .version = 1, .text = "module scratch;\nimport shapes;\n" } })!!;
		pm.update_all();
		LspProject* proj = workspace_fixture::project_of(root, "ws/scratch.c3");
		assert(proj == &pm.default_project);
		LspDiagnostic[] diags = server::diagnostics_for_path(workspace_fixture::key(root, "ws/scratch.c3"), &proj.workspace);
		assert(@has_message(diags, SOURCES_NOTE));
		assert(@has_message(diags, "No module 'shapes' found"));
	};
}

fn void file_outside_sources_of_a_project_found_by_walking_up_is_free()
{
	workspace_fixture::@in_workspace("c3_ls_ownership_walk_test", {
		{ "other/project.json", `{ "sources": [ "src/**" ] }` },
		{ "other/src/shapes.c3", "module shapes;\n" },
		{ "other/scratch.c3", "module scratch;\n" },
	}; Path root)
	{
		ProjectManager* pm = &server::project_manager;
		server::on_did_open(null, &&(DidOpenParams){ .document = { .uri = workspace_fixture::doc_uri(root, "other/scratch.c3"), .language_id = "c3", .version = 1, .text = "module scratch;\n" } })!!;
		pm.update_all();
		assert(workspace_fixture::project_of(root, "other/scratch.c3") == &pm.default_project);
		assert(workspace_fixture::project_of(root, "other/src/shapes.c3") != &pm.default_project);
	};
}

fn void changing_sources_moves_open_documents()
{
	workspace_fixture::@in_workspace("c3_ls_ownership_reload_test", {
		{ "ws/project.json", `{ "sources": [ "src/**" ] }` },
		{ "ws/src/main.c3", "module main;\n" },
		{ "ws/extra/x.c3", "module x;\n" },
	}; Path root)
	{
		ProjectManager* pm = &server::project_manager;
		String key = workspace_fixture::key(root, "ws/extra/x.c3");
		server::on_did_open(null, &&(DidOpenParams){ .document = { .uri = workspace_fixture::doc_uri(root, "ws/extra/x.c3"), .language_id = "c3", .version = 1, .text = "module x;\nfn void unsaved_fn() {}\n" } })!!;
		pm.update_all();
		assert(workspace_fixture::project_of(root, "ws/extra/x.c3") == &pm.default_project);

		DocumentUri config_uri = workspace_fixture::doc_uri(root, "ws/project.json");
		file::save(root.tappend("ws/project.json")!!, `{ "sources": [ "src/**", "extra/**" ] }`)!!;
		server::on_did_change_watched(null, &&(DidChangeWatchedFilesParams){ .changes = { { .uri = config_uri, .type = 2 } } })!!;
		pm.update_all();
		LspProject* proj = workspace_fixture::project_of(root, "ws/extra/x.c3");
		assert(proj != &pm.default_project);
		assert(proj.files[key]!!.is_open);
		test::eq(proj.files[key]!!.text, "module x;\nfn void unsaved_fn() {}\n");
		assert(!pm.default_project.files.has_key(key));

		file::save(root.tappend("ws/project.json")!!, `{ "sources": [ "src/**" ] }`)!!;
		server::on_did_change_watched(null, &&(DidChangeWatchedFilesParams){ .changes = { { .uri = config_uri, .type = 2 } } })!!;
		pm.update_all();
		assert(workspace_fixture::project_of(root, "ws/extra/x.c3") == &pm.default_project);
		assert(pm.default_project.files[key]!!.is_open);
		test::eq(pm.default_project.files[key]!!.text, "module x;\nfn void unsaved_fn() {}\n");
		assert(!proj.files.has_key(key));
	};
}

fn void only_the_lsp_target_decides_what_is_built()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.config.root_path = "/p".copy(mem);
	proj.config.sources = alloc::clone_slice(mem, (String[]){ "src/**".copy(mem) });
	proj.config.targets.init(mem);

	TargetConfig other = { .sources = alloc::clone_slice(mem, (String[]){ "tools/**".copy(mem) }) };
	proj.config.targets["tools"] = other;
	assert(proj.builds_file("/p/tools/gen.c3"));

	TargetConfig lsp = {
		.features = alloc::clone_slice(mem, (String[]){ "LSP_TARGET".copy(mem) }),
		.sources = alloc::clone_slice(mem, (String[]){ "extra/**".copy(mem) }),
	};
	proj.config.targets["app"] = lsp;
	assert(!proj.builds_file("/p/tools/gen.c3"));
	assert(proj.builds_file("/p/src/main.c3"));
	assert(proj.builds_file("/p/extra/x.c3"));

	// An override replaces the project's sources.
	TargetConfig* app = proj.config.targets.get_ref("app")!!;
	app.sources_override = alloc::clone_slice(mem, (String[]){ "only/**".copy(mem) });
	assert(!proj.builds_file("/p/src/main.c3"));
	assert(proj.builds_file("/p/only/y.c3"));
}
