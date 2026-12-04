module lsp::workspace_fixture;
import lsp, lsp::core, lsp::server, std::io, uri;

struct FixtureFile
{
	String path;
	String text;
}

<*
 Runs `body` in a fresh temporary directory `root` holding `files`, whose paths are relative to it.
 `root/std` is the stdlib and `root/ws` the workspace folder of `server::project_manager`, processed
 before `body` runs.
*>
macro void @in_workspace(String name, FixtureFile[] files; @body(Path root))
{
	Path root = path::temp_directory(tmem)!!.tappend(name)!!;
	(void)path::rmtree(root);
	(void)path::mkdir(root.tappend("std")!!, recursive: true);
	(void)path::mkdir(root.tappend("ws")!!, recursive: true);
	defer (void)path::rmtree(root);
	foreach (f : files)
	{
		Path file_path = root.tappend(f.path)!!;
		(void)path::mkdir(file_path.parent()!!, recursive: true);
		file::save(file_path, f.text)!!;
	}
	String old_std = server::std_path.copy(tmem);
	server::set_std_path((String)root.tappend("std")!!);
	defer server::set_std_path(old_std);
	server::project_manager.init(mem);
	defer server::project_manager.free();
	server::project_manager.add_workspace_folder({ .uri = uri::from_file_path(tmem, (String)root.tappend("ws")!!).to_raw_string(tmem) });
	server::project_manager.initial_process_all();
	@body(root);
}

<*
 File key of `path` under `root`.
*>
fn String key(Path root, String path) => uri::from_file_path(tmem, (String)root.tappend(path)!!).path;

<*
 Document uri of `path` under `root`.
*>
fn DocumentUri doc_uri(Path root, String path) => uri::from_file_path(tmem, (String)root.tappend(path)!!).to_raw_string(tmem);

<*
 The project owning a file at `path` under `root`, which becomes the active one.
*>
fn LspProject* project_of(Path root, String path) => server::project_manager.get_or_create_project_for_path(key(root, path));
