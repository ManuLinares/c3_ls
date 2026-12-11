module lsp::free_file_c3c_test @test;
import lsp, lsp::server, std::io, uri;

const String NOTE = "Not in a project: compiler checks are off. Add a project.json for full diagnostics.";

<*
 Diagnostics shown for a free file holding `text` after a save, with c3c reporting "c3c ran" on it.
*>
macro LspDiagnostic[] @saved_free_file(String text)
{
	Path dir = path::temp_directory(tmem)!!.tappend("c3_ls_free_file_test")!!;
	(void)path::rmtree(dir);
	(void)path::mkdir(dir.tappend("lib/std")!!, true);
	String d = (String)dir;
	String std_file = string::tformat("%s/lib/std/io.c3", d);
	String file = string::tformat("%s/free.c3", d);
	file::save(std_file, "module std::io;\nfn void printn(String s) {}\n")!!;
	file::save(file, text)!!;
	String script = string::tformat("%s/fake_c3c", d);
	file::save(script, string::tformat("#!/bin/sh\necho '> BEGINLSP'\necho '> LSPERR|error|\"%s\"|1|1|\"c3c ran\"'\necho '> ENDLSP-OK'\n", file))!!;
	file::chmod(script, USER_READ | USER_WRITE | USER_EXEC)!!;
	String old_compiler = server::compiler_path.copy(tmem);
	server::set_compiler_path(script);
	defer server::set_compiler_path(old_compiler);
	String old_std = server::std_path.copy(tmem);
	server::set_std_path(string::tformat("%s/lib/std", d));
	defer server::set_std_path(old_std);

	server::project_manager.init(mem);
	defer server::project_manager.free();
	LspProject* proj = &server::project_manager.default_project;
	proj.open_path(std_file);
	// A module named after its file, as a file without a `module` line declares.
	proj.open_file({ .uri = uri::from_file_path(tmem, string::tformat("%s/implicit.c3", d)).to_raw_string(tmem), .language_id = "c3", .version = 1, .text = "fn void helper() {}\n" }, is_open: true);
	String file_uri = uri::from_file_path(tmem, file).to_raw_string(tmem);
	proj.open_file({ .uri = file_uri, .language_id = "c3", .version = 1, .text = text }, is_open: true);
	proj.update();
	proj.save_file(file_uri);
	LspDiagnostic[] diags = server::diagnostics_for_path(file, &proj.workspace);
	LspDiagnostic[] copy = mem::temp_array(LspDiagnostic, diags.len);
	foreach (i, d2 : diags) copy[i] = { .severity = d2.severity, .message = d2.message.tcopy() };
	(void)path::rmtree(dir);
	return copy;
}

fn void free_file_using_only_stdlib_is_checked_by_c3c() => @pool()
{
	$if env::POSIX:
		LspDiagnostic[] diags = @saved_free_file("module app;\nimport std::io;\nfn void main() { io::printn(\"hi\"); }\n");
		test::eq(diags.len, 1);
		test::eq(diags[0].message, "c3c ran");
	$endif
}

fn void free_file_needing_a_build_gets_a_note_instead_of_c3c() => @pool()
{
	$if env::POSIX:
		String[] texts = {
			"module app;\nimport mylib;\nfn void main() {}\n",
			"module app;\n$include(\"other.c3\");\nfn void main() {}\n",
			"module app;\n$exec(\"gen\");\nfn void main() {}\n",
			"module app;\nfn void main() { char[] data = $embed(\"data.bin\"); }\n",
			"module app;\nfn void main() { $if $feature(FOO): $endif }\n",
			"module app;\nfn void main() @feat(FOO) {}\n",
			"module app;\nimport implicit;\nfn void main() { implicit::helper(); }\n",
		};
		foreach (text : texts)
		{
			LspDiagnostic[] diags = @saved_free_file(text);
			bool ran;
			int notes;
			foreach (d : diags)
			{
				ran = ran || d.message == "c3c ran";
				if (d.message == NOTE && d.severity == 3) notes++;
			}
			test::eq(ran, false);
			test::eq(notes, 1);
		}
	$endif
}

fn void project_file_gets_no_note() => @pool()
{
	Path dir = path::temp_directory(tmem)!!.tappend("c3_ls_project_note_test")!!;
	(void)path::rmtree(dir);
	(void)path::mkdir(dir.tappend("src")!!, true);
	defer (void)path::rmtree(dir);
	String d = (String)dir;
	String file = string::tformat("%s/src/main.c3", d);
	String text = "module app;\nimport mylib;\nfn void main() {}\n";
	file::save(file, text)!!;
	file::save(string::tformat("%s/project.json", d), `{ "sources": [ "src/**" ] }`)!!;

	server::project_manager.init(mem);
	defer server::project_manager.free();
	server::project_manager.add_workspace_folder({ .uri = uri::from_file_path(tmem, d).to_raw_string(tmem) });
	String key = uri::from_file_path(tmem, file).path;
	LspProject* proj = server::project_manager.get_or_create_project_for_path(key);
	assert(proj != &server::project_manager.default_project);
	proj.open_file({ .uri = uri::from_file_path(tmem, file).to_raw_string(tmem), .language_id = "c3", .version = 1, .text = text }, is_open: true);
	proj.update();
	foreach (diag : server::diagnostics_for_path(key, &proj.workspace)) assert(diag.message != NOTE);
}
