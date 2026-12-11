module lsp::implementation_test;
import lsp, uri, std::sort;

const String SOURCE = "module app;\ninterface Shape\n{\n\tfn float area();\n}\ninterface Solid : Shape\n{\n\tfn float volume();\n}\nstruct Square (Shape) { float side; }\nfn float Square.area(&self) @dynamic => self.side * self.side;\nstruct Cube (Solid) { float side; }\nfn float Cube.area(&self) @dynamic => 6 * self.side * self.side;\nfn float Cube.volume(&self) @dynamic => self.side * self.side * self.side;\ntypedef Meters (Shape) = float;\nfn float Meters.area(&self) @dynamic => (float)*self;\nfn float total(Shape s) => s.area();\nfn void main()\n{\n\tSquare sq = { 2 };\n\tCube c = { 1 };\n\tMeters m = (Meters)3;\n\tfloat t = total(&sq) + total(&c) + total(&m);\n}\n";

<*
 Sorted lines of the implementations found at `line`:`character`.
*>
macro String @implementation_lines(uint line, uint character)
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/shapes.c3", SOURCE);
	LspLocation[] found = implementation::find_implementations(&proj, uri::from_file_path(tmem, "/virtual/shapes.c3"), { line, character }) ?? {};
	uint[] lines = alloc::new_array(tmem, uint, found.len);
	foreach (i, location : found) lines[i] = location.range.start.line;
	sort::quicksort(lines);
	DString out = dstring::temp();
	foreach (l : lines) out.appendf("%d ", l);
	return out.str_view();
}

fn void an_interface_lists_the_types_implementing_it_directly_or_through_children() @test
{
	test::eq(@implementation_lines(1, 10), "9 11 14 ");
}

fn void a_child_interface_lists_only_its_implementers() @test
{
	test::eq(@implementation_lines(5, 10), "11 ");
}

fn void an_interface_method_lists_the_implementing_methods() @test
{
	test::eq(@implementation_lines(3, 10), "10 12 15 ");
}

fn void a_child_interface_method_lists_its_implementations() @test
{
	test::eq(@implementation_lines(7, 10), "13 ");
}

fn void a_dynamic_call_lists_the_implementing_methods() @test
{
	test::eq(@implementation_lines(16, 29), "10 12 15 ");
}

fn void a_concrete_type_lists_nothing() @test
{
	test::eq(@implementation_lines(9, 7), "");
}

fn void implementations_in_other_modules_are_found() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/geo.c3", "module geo;\ninterface Shape\n{\n\tfn float area();\n}\n");
	proj.workspace.process_file("/virtual/disc.c3", "module app;\nimport geo;\nstruct Disc (geo::Shape) { float r; }\nfn float Disc.area(&self) @dynamic => self.r * self.r * 3;\nfn void main()\n{\n\tDisc d = { 1 };\n\tgeo::Shape s = &d;\n\tfloat a = s.area();\n}\n");
	Uri geo = uri::from_file_path(tmem, "/virtual/geo.c3");
	LspLocation[] types = implementation::find_implementations(&proj, geo, { 1, 10 })!!;
	test::eq(types.len, 1);
	assert(types[0].uri.ends_with("disc.c3") && types[0].range.start.line == 2);
	LspLocation[] methods = implementation::find_implementations(&proj, geo, { 3, 10 })!!;
	test::eq(methods.len, 1);
	assert(methods[0].range.start.line == 3);
}

fn void a_type_lacking_the_method_is_not_an_implementation() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/partial.c3", "module app;\ninterface Shape\n{\n\tfn float area();\n}\nstruct Square (Shape) { float side; }\nfn float Square.area(&self) @dynamic => self.side;\nstruct Blob (Shape) { int n; }\n");
	LspLocation[] found = implementation::find_implementations(&proj, uri::from_file_path(tmem, "/virtual/partial.c3"), { 3, 10 })!!;
	test::eq(found.len, 1);
	assert(found[0].range.start.line == 6);
}

<*
 Sorted lines of the declarations found at `line`:`character`.
*>
macro String @declaration_lines(uint line, uint character)
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/shapes.c3", SOURCE);
	LspLocation[] found = implementation::find_declarations(&proj, uri::from_file_path(tmem, "/virtual/shapes.c3"), { line, character }) ?? {};
	uint[] lines = alloc::new_array(tmem, uint, found.len);
	foreach (i, location : found) lines[i] = location.range.start.line;
	sort::quicksort(lines);
	DString out = dstring::temp();
	foreach (l : lines) out.appendf("%d ", l);
	return out.str_view();
}

fn void an_implementing_method_declares_through_its_interface() @test
{
	test::eq(@declaration_lines(10, 16), "3 ");
	test::eq(@declaration_lines(15, 16), "3 ");
}

fn void an_implementing_method_declares_through_parent_interfaces() @test
{
	test::eq(@declaration_lines(12, 14), "3 ");
	test::eq(@declaration_lines(13, 14), "7 ");
}

fn void anything_else_declares_where_it_is_defined() @test
{
	test::eq(@declaration_lines(16, 9), "16 ");
	test::eq(@declaration_lines(16, 29), "3 ");
}

<*
 Sorted "name:line" of the supertypes, or with `sub` the subtypes, of the type at `line`:`character`.
*>
macro String @hierarchy(uint line, uint character, bool sub)
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/shapes.c3", SOURCE);
	HierarchyItem[] items = implementation::prepare_type_hierarchy(&proj, uri::from_file_path(tmem, "/virtual/shapes.c3"), { line, character })!!;
	assert(items.len == 1);
	HierarchyItem[] found = sub ? implementation::subtypes(&proj, items[0])!! : implementation::supertypes(&proj, items[0])!!;
	String[] names = alloc::new_array(tmem, String, found.len);
	foreach (i, item : found) names[i] = string::tformat("%s:%d", item.name, item.selection_range.start.line);
	sort::quicksort(names);
	return string::tjoin(names, " ");
}

fn void a_type_s_supertypes_are_the_interfaces_it_lists() @test
{
	test::eq(@hierarchy(11, 7, false), "Solid:5");
	test::eq(@hierarchy(5, 10, false), "Shape:1");
	test::eq(@hierarchy(1, 10, false), "");
}

fn void an_interface_s_subtypes_are_what_lists_it_directly() @test
{
	test::eq(@hierarchy(1, 10, true), "Meters:14 Solid:5 Square:9");
	test::eq(@hierarchy(5, 10, true), "Cube:11");
	test::eq(@hierarchy(9, 7, true), "");
}

fn void only_types_have_a_type_hierarchy() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/shapes.c3", SOURCE);
	test::eq(implementation::prepare_type_hierarchy(&proj, uri::from_file_path(tmem, "/virtual/shapes.c3"), { 16, 9 })!!.len, 0);
}
