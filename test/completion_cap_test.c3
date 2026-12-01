module lsp::completion_cap_test @test;
import lsp, uri, std::io, std::collections::list;

const String MAIN = "module app;\nimport mine;\nfn void main()\n{\n\tint pval;\n\tp\n}\n";

<*
 Labels offered after typing `p` in `main`, with `unimported` functions named
 `pa_<n>` in a module `app` does not import.
*>
macro String[] labels_after_p(int unimported)
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	DString other;
	other.tinit();
	other.append("module other;\n");
	for (int i = 0; i < unimported; i++) other.appendf("fn void pa_%d() {}\n", i);
	proj.workspace.process_file("/virtual/other.c3", other.str_view());
	proj.workspace.process_file("/virtual/mine.c3", "module mine;\nfn void pz() {}\nfn void pzz() {}\n");
	proj.workspace.process_file("/virtual/app.c3", MAIN);
	Uri u = uri::from_file_path(tmem, "/virtual/app.c3");
	List{String} out;
	out.tinit();
	foreach (item : completion::resolve(&proj, u, { .line = 5, .character = 2 })!!) out.push(item.label.tcopy());
	return out.array_view();
}

fn void many_matches_are_capped()
{
	String[] labels = labels_after_p(250);
	test::eq(labels.len, completion::MAX_ITEMS);
}

fn void locals_and_imported_symbols_survive_the_cap()
{
	String[] labels = labels_after_p(250);
	foreach (want : (String[]){ "pval", "pz", "pzz" })
	{
		assert(@ok(array::index_of(labels, want)), "%s missing", want);
	}
}

fn void unimported_symbols_shown_when_there_is_room()
{
	String[] labels = labels_after_p(3);
	foreach (want : (String[]){ "pa_0", "pa_1", "pa_2" })
	{
		assert(@ok(array::index_of(labels, want)), "%s missing", want);
	}
}
