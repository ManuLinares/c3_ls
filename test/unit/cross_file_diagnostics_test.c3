module lsp::cross_file_diagnostics_test @test;
import lsp, uri;

const String MAIN = "module app;\nimport mylib;\nfn void main() { mylib::answer(); }\n";
const String MYLIB = "module mylib;\nfn int answer() => 42;\n";

macro open_doc(LspProject* proj, String path, String text)
{
	proj.open_file({ .uri = uri::from_file_path(tmem, path).to_raw_string(tmem), .language_id = "c3", .version = 1, .text = text }, is_open: true);
}

fn void opening_a_module_clears_its_importers_error()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	open_doc(&proj, "/virtual/main.c3", MAIN);
	proj.update();
	assert(proj.workspace.get_diagnostics("/virtual/main.c3").len > 0);

	open_doc(&proj, "/virtual/mylib.c3", MYLIB);
	proj.update();
	proj.analyze_all_stale();
	test::eq(proj.workspace.get_diagnostics("/virtual/main.c3").len, 0);
}

fn void renaming_a_module_flags_its_importers()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	open_doc(&proj, "/virtual/mylib.c3", MYLIB);
	open_doc(&proj, "/virtual/main.c3", MAIN);
	proj.update();
	test::eq(proj.workspace.get_diagnostics("/virtual/main.c3").len, 0);

	TextDocumentContentChangeEvent[1] changes = { { .text = "module otherlib;\nfn int answer() => 42;\n" } };
	proj.change_file({ .document = { .uri = uri::from_file_path(tmem, "/virtual/mylib.c3").to_raw_string(tmem), .version = 2 }, .content_changes = &changes });
	proj.update();
	proj.analyze_all_stale();
	assert(proj.workspace.get_diagnostics("/virtual/main.c3").len > 0);
}

fn void closing_an_unsaved_module_flags_its_importers()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	open_doc(&proj, "/virtual/mylib.c3", MYLIB);
	open_doc(&proj, "/virtual/main.c3", MAIN);
	proj.update();
	test::eq(proj.workspace.get_diagnostics("/virtual/main.c3").len, 0);

	proj.close_document(uri::from_file_path(tmem, "/virtual/mylib.c3").to_raw_string(tmem));
	proj.update();
	proj.analyze_all_stale();
	assert(proj.workspace.get_diagnostics("/virtual/main.c3").len > 0);
}

fn void declaring_a_type_elsewhere_updates_the_import_hint()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	open_doc(&proj, "/virtual/main.c3", "module app;\nfn void main()\n{\n\tGizmo g;\n}\n");
	open_doc(&proj, "/virtual/mylib.c3", "module mylib;\n");
	proj.update();
	test::eq(proj.workspace.get_diagnostics("/virtual/main.c3").len, 0);

	TextDocumentContentChangeEvent[1] add = { { .text = "module mylib;\nstruct Gizmo { int x; }\n" } };
	proj.change_file({ .document = { .uri = uri::from_file_path(tmem, "/virtual/mylib.c3").to_raw_string(tmem), .version = 2 }, .content_changes = &add });
	proj.update();
	proj.analyze_all_stale();
	test::eq(proj.workspace.get_diagnostics("/virtual/main.c3").len, 1);

	TextDocumentContentChangeEvent[1] remove = { { .text = "module mylib;\n" } };
	proj.change_file({ .document = { .uri = uri::from_file_path(tmem, "/virtual/mylib.c3").to_raw_string(tmem), .version = 3 }, .content_changes = &remove });
	proj.update();
	proj.analyze_all_stale();
	test::eq(proj.workspace.get_diagnostics("/virtual/main.c3").len, 0);
}

fn void declaration_changes_leave_other_files_for_later()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	open_doc(&proj, "/virtual/main.c3", "module app;\nfn void main()\n{\n\tGizmo g;\n}\n");
	open_doc(&proj, "/virtual/other.c3", "module app;\nfn void other()\n{\n\tGizmo g;\n}\n");
	open_doc(&proj, "/virtual/mylib.c3", "module mylib;\n");
	proj.update();

	TextDocumentContentChangeEvent[1] add = { { .text = "module mylib;\nstruct Gizmo { int x; }\n" } };
	proj.change_file({ .document = { .uri = uri::from_file_path(tmem, "/virtual/mylib.c3").to_raw_string(tmem), .version = 2 }, .content_changes = &add });
	proj.update();
	test::eq(proj.workspace.get_diagnostics("/virtual/main.c3").len, 0);
	test::eq(proj.workspace.get_diagnostics("/virtual/other.c3").len, 0);

	proj.analyze_stale(uri::from_file_path(tmem, "/virtual/main.c3").to_raw_string(tmem));
	test::eq(proj.workspace.get_diagnostics("/virtual/main.c3").len, 1);
	test::eq(proj.workspace.get_diagnostics("/virtual/other.c3").len, 0);

	assert(proj.analyze_next_stale());
	test::eq(proj.workspace.get_diagnostics("/virtual/other.c3").len, 1);
	assert(!proj.analyze_next_stale());
}
