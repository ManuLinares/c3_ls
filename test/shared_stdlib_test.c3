module lsp::shared_stdlib_test @test;
import lsp;
import lsp::core;
import lsp::server;
import analyzer::core;
import std::io;
import uri;

fn void projects_share_parsed_stdlib_files()
{
	Path root = path::temp_directory(tmem)!!.tappend("c3_ls_shared_stdlib_test")!!;
	(void)path::rmtree(root);
	(void)path::mkdir(root.tappend("std")!!, recursive: true);
	(void)path::mkdir(root.tappend("ws/p1")!!, recursive: true);
	(void)path::mkdir(root.tappend("ws/p2")!!, recursive: true);
	defer (void)path::rmtree(root);
	file::save(root.tappend("std/shared.c3")!!, "module std::shared;\nfn void shared_fn() {}\n")!!;
	file::save(root.tappend("ws/p1/project.json")!!, `{}`)!!;
	file::save(root.tappend("ws/p2/project.json")!!, `{}`)!!;
	String std_key = uri::from_file_path(tmem, (String)root.tappend("std/shared.c3")!!).path;
	String old_std = server::std_path.copy(tmem);
	server::set_std_path((String)root.tappend("std")!!);
	defer server::set_std_path(old_std);

	ProjectManager pm;
	pm.init(mem);
	defer pm.free();
	pm.add_workspace_folder({ .uri = uri::from_file_path(tmem, (String)root.tappend("ws")!!).to_raw_string(tmem) });
	pm.initial_process_all();

	LspProject* p1 = pm.get_or_create_project_for_path(uri::from_file_path(tmem, (String)root.tappend("ws/p1/a.c3")!!).path);
	LspProject* p2 = pm.get_or_create_project_for_path(uri::from_file_path(tmem, (String)root.tappend("ws/p2/a.c3")!!).path);
	assert(p1 != p2);
	SourceFile* in_p1 = p1.workspace.ctx.files.get(std_key)!!;
	SourceFile* in_p2 = p2.workspace.ctx.files.get(std_key)!!;
	assert(in_p1 == in_p2);
	assert(p1.workspace.ctx.registry.functions.has_key("std::shared::shared_fn"));
	assert(p2.workspace.ctx.registry.functions.has_key("std::shared::shared_fn"));
}

macro bool @offers(LspProject* proj, String path, String label)
{
	String text = "module app;\nimport std::shared;\nfn void main() { Thing t; t. }\n";
	proj.open_file({ .uri = uri::from_file_path(tmem, path).to_raw_string(tmem), .language_id = "c3", .version = 1, .text = text }, is_open: true);
	proj.update();
	foreach (item : completion::resolve(proj, uri::from_file_path(tmem, path), { .line = 2, .character = 29 })!!)
	{
		if (item.label == label) return true;
	}
	return false;
}

fn void projects_see_a_shared_file_through_their_own_features()
{
	Path root = path::temp_directory(tmem)!!.tappend("c3_ls_shared_stdlib_features_test")!!;
	(void)path::rmtree(root);
	(void)path::mkdir(root.tappend("std")!!, recursive: true);
	(void)path::mkdir(root.tappend("ws/p1")!!, recursive: true);
	(void)path::mkdir(root.tappend("ws/p2")!!, recursive: true);
	defer (void)path::rmtree(root);
	file::save(root.tappend("std/shared.c3")!!, "module std::shared;\nstruct Thing { int a; }\nfn void Thing.only_with_fa(&self) @feat(FA) {}\nfn void Thing.only_without_fa(&self) @feat(!FA) {}\n")!!;
	file::save(root.tappend("ws/p1/project.json")!!, `{ "features": [ "FA" ] }`)!!;
	file::save(root.tappend("ws/p2/project.json")!!, `{}`)!!;
	String old_std = server::std_path.copy(tmem);
	server::set_std_path((String)root.tappend("std")!!);
	defer server::set_std_path(old_std);

	ProjectManager pm;
	pm.init(mem);
	defer pm.free();
	pm.add_workspace_folder({ .uri = uri::from_file_path(tmem, (String)root.tappend("ws")!!).to_raw_string(tmem) });
	pm.initial_process_all();
	String p1_file = (String)root.tappend("ws/p1/a.c3")!!;
	String p2_file = (String)root.tappend("ws/p2/a.c3")!!;
	LspProject* p1 = pm.get_or_create_project_for_path(uri::from_file_path(tmem, p1_file).path);
	LspProject* p2 = pm.get_or_create_project_for_path(uri::from_file_path(tmem, p2_file).path);

	assert(@offers(p1, p1_file, "only_with_fa"));
	assert(!@offers(p1, p1_file, "only_without_fa"));
	assert(!@offers(p2, p2_file, "only_with_fa"));
	assert(@offers(p2, p2_file, "only_without_fa"));
}

fn void editing_a_shared_file_parses_a_private_copy()
{
	Path root = path::temp_directory(tmem)!!.tappend("c3_ls_shared_stdlib_edit_test")!!;
	(void)path::rmtree(root);
	(void)path::mkdir(root.tappend("std")!!, recursive: true);
	(void)path::mkdir(root.tappend("ws/p1")!!, recursive: true);
	(void)path::mkdir(root.tappend("ws/p2")!!, recursive: true);
	defer (void)path::rmtree(root);
	String std_file = (String)root.tappend("std/shared.c3")!!;
	file::save(std_file, "module std::shared;\nfn void shared_fn() {}\n")!!;
	file::save(root.tappend("ws/p1/project.json")!!, `{}`)!!;
	file::save(root.tappend("ws/p2/project.json")!!, `{}`)!!;
	String std_key = uri::from_file_path(tmem, std_file).path;
	String old_std = server::std_path.copy(tmem);
	server::set_std_path((String)root.tappend("std")!!);
	defer server::set_std_path(old_std);

	ProjectManager pm;
	pm.init(mem);
	defer pm.free();
	pm.add_workspace_folder({ .uri = uri::from_file_path(tmem, (String)root.tappend("ws")!!).to_raw_string(tmem) });
	pm.initial_process_all();
	LspProject* p1 = pm.get_or_create_project_for_path(uri::from_file_path(tmem, (String)root.tappend("ws/p1/a.c3")!!).path);
	LspProject* p2 = pm.get_or_create_project_for_path(uri::from_file_path(tmem, (String)root.tappend("ws/p2/a.c3")!!).path);
	SourceFile* shared = pm.shared_files.files.get(std_key)!!;

	p1.open_file({ .uri = uri::from_file_path(tmem, std_file).to_raw_string(tmem), .language_id = "c3", .version = 1, .text = "module std::shared;\nfn void edited_fn() {}\n" }, is_open: true);
	p1.update();

	assert(p1.workspace.ctx.files.get(std_key)!! != shared);
	assert(p1.workspace.ctx.registry.functions.has_key("std::shared::edited_fn"));
	assert(!p1.workspace.ctx.registry.functions.has_key("std::shared::shared_fn"));
	assert(p2.workspace.ctx.files.get(std_key)!! == shared);
	assert(p2.workspace.ctx.registry.functions.has_key("std::shared::shared_fn"));
	assert(pm.shared_files.files.get(std_key)!!.content.contains("shared_fn"));
}

fn void closing_a_stdlib_file_shares_it_again()
{
	Path root = path::temp_directory(tmem)!!.tappend("c3_ls_shared_stdlib_close_test")!!;
	(void)path::rmtree(root);
	(void)path::mkdir(root.tappend("std")!!, recursive: true);
	(void)path::mkdir(root.tappend("ws/p1")!!, recursive: true);
	(void)path::mkdir(root.tappend("ws/p2")!!, recursive: true);
	defer (void)path::rmtree(root);
	String std_file = (String)root.tappend("std/shared.c3")!!;
	file::save(std_file, "module std::shared;\nfn void shared_fn() {}\n")!!;
	file::save(root.tappend("ws/p1/project.json")!!, `{}`)!!;
	file::save(root.tappend("ws/p2/project.json")!!, `{}`)!!;
	String key = uri::from_file_path(tmem, std_file).path;
	DocumentUri std_uri = uri::from_file_path(tmem, std_file).to_raw_string(tmem);
	String old_std = server::std_path.copy(tmem);
	server::set_std_path((String)root.tappend("std")!!);
	defer server::set_std_path(old_std);
	server::project_manager.init(mem);
	defer server::project_manager.free();
	ProjectManager* pm = &server::project_manager;
	pm.add_workspace_folder({ .uri = uri::from_file_path(tmem, (String)root.tappend("ws")!!).to_raw_string(tmem) });
	pm.initial_process_all();
	LspProject* p2 = pm.get_or_create_project_for_path(uri::from_file_path(tmem, (String)root.tappend("ws/p2/a.c3")!!).path);
	LspProject* p1 = pm.get_or_create_project_for_path(uri::from_file_path(tmem, (String)root.tappend("ws/p1/a.c3")!!).path);

	server::on_did_open(null, &&(DidOpenParams){ .document = { .uri = std_uri, .language_id = "c3", .version = 1, .text = "module std::shared;\nfn void shared_fn() {}\n" } })!!;
	pm.update_all();
	server::on_did_close(null, &&(DidCloseParams){ .document = { .uri = std_uri } })!!;
	pm.update_all();
	SourceFile* shared = pm.shared_files.files.get(key)!!;
	assert(p1.workspace.ctx.files.get(key)!! == shared);
	assert(p2.workspace.ctx.files.get(key)!! == shared);
	assert(p1.workspace.ctx.registry.functions.has_key("std::shared::shared_fn"));

	// A save while open changes the disk; on close every project gets the saved version, shared.
	server::on_did_open(null, &&(DidOpenParams){ .document = { .uri = std_uri, .language_id = "c3", .version = 1, .text = "module std::shared;\nfn void shared_fn() {}\n" } })!!;
	file::save(std_file, "module std::shared;\nfn void saved_fn() {}\n")!!;
	server::on_did_close(null, &&(DidCloseParams){ .document = { .uri = std_uri } })!!;
	pm.update_all();
	shared = pm.shared_files.files.get(key)!!;
	assert(shared.content.contains("saved_fn"));
	assert(p1.workspace.ctx.files.get(key)!! == shared);
	assert(p2.workspace.ctx.files.get(key)!! == shared);
	assert(p2.workspace.ctx.registry.functions.has_key("std::shared::saved_fn"));
	assert(!p2.workspace.ctx.registry.functions.has_key("std::shared::shared_fn"));
}
