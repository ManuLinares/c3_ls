module lsp::completion_visibility_test @test;
import lsp, uri, std::collections::list, std::sort;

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

fn void type_position_offers_only_visible_types()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/other.c3", "module other;\nstruct HidPublic { int x; }\nstruct HidPrivate @private { int x; }\nstruct HidLocal @local { int x; }\nfn void hid_fn() {}\nalias hid_alias = hid_fn;\nalias hid_mod = module other;\nalias HidType = int;\n");
	proj.workspace.process_file("/virtual/app.c3", "module app;\nimport other;\nfn Hid\n");
	Uri u = uri::from_file_path(tmem, "/virtual/app.c3");
	List{String} labels;
	labels.tinit();
	foreach (item : completion::resolve(&proj, u, { .line = 2, .character = 6 })!!)
	{
		if (item.label.to_lower_tcopy().starts_with("hid")) labels.push(item.label.tcopy());
	}
	quicksort(labels.array_view());
	test::eq(labels.array_view(), (String[]){ "HidPublic", "HidType" });
}

<*
 Whether `hid_mod`, a module alias in the first section of `other`, is offered
 after typing `hid` in a function following `between`.
*>
macro bool module_alias_offered(String between)
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	String src = string::tformat("module other @private;\nimport std::io;\nalias hid_mod = module std::io;\n%sfn void main()\n{\n\thid\n}\n", between);
	proj.workspace.process_file("/virtual/both.c3", src);
	Uri u = uri::from_file_path(tmem, "/virtual/both.c3");
	sz line = src.count("\n") - 2;
	foreach (item : completion::resolve(&proj, u, { .line = (uint)line, .character = 4 })!!)
	{
		if (item.label == "hid_mod") return true;
	}
	return false;
}

fn void module_alias_offered_only_in_its_section()
{
	assert(module_alias_offered(""), "missing in its own section");
	assert(!module_alias_offered("module app;\nimport other;\n"), "offered in another module");
	assert(!module_alias_offered("module other;\n"), "offered in another section of its module");
}
