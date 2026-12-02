module lsp::completion_visibility_test @test;
import lsp, uri, std::collections::list;

const String OTHER = "module other;\nfn void hidden_local() @local {}\nfn void hidden_private() @private {}\nfn void hid_public() {}\n";

<*
 Labels offered after typing `hid` in `main` of `app`, which imports `other` with `import_line`.
*>
macro String[] labels_after_hid(String import_line)
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/other.c3", OTHER);
	proj.workspace.process_file("/virtual/app.c3", string::tformat("module app;\n%s\nfn void main()\n{\n\thid\n}\n", import_line));
	Uri u = uri::from_file_path(tmem, "/virtual/app.c3");
	List{String} labels;
	labels.tinit();
	foreach (item : completion::resolve(&proj, u, { .line = 4, .character = 4 })!!) labels.push(item.label.tcopy());
	return labels.array_view();
}

fn void local_and_private_of_other_modules_not_offered()
{
	String[] labels = labels_after_hid("import other;");
	assert(@ok(array::index_of(labels, "hid_public")), "hid_public missing");
	assert(!@ok(array::index_of(labels, "hidden_local")), "hidden_local offered");
	assert(!@ok(array::index_of(labels, "hidden_private")), "hidden_private offered");
}

fn void private_offered_through_public_import()
{
	String[] labels = labels_after_hid("import other @public;");
	assert(@ok(array::index_of(labels, "hidden_private")), "hidden_private missing");
	assert(!@ok(array::index_of(labels, "hidden_local")), "hidden_local offered");
}
