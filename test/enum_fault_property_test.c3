module lsp::enum_fault_property_test;
import lsp, uri;

const String SOURCE = "module demo;\n\nenum Color : char { RED, GREEN }\nconstdef Mode : int { FAST = 1, SLOW = 2 }\nfaultdef OOPS;\n\nfn void main()\n{\n\tColor col = RED;\n\tMode mode = Mode.FAST;\n\tfault err = OOPS;\n\tString a = col.description;\n\tString c = err.description;\n\tint d = (int)mode;\n}\n";
const String TYPING_MODE = "module demo;\n\nenum Color : char { RED, GREEN }\nconstdef Mode : int { FAST = 1, SLOW = 2 }\nfaultdef OOPS;\n\nfn void main()\n{\n\tColor col = RED;\n\tMode mode = Mode.FAST;\n\tfault err = OOPS;\n\tString a = col.description;\n\tString c = err.description;\n\tint d = (int)mode;\n\tmode.\n}\n";
const String TYPING_TYPE = "module demo;\n\nenum Color : char { RED, GREEN }\n\nfn void main()\n{\n\tColor.\n}\n";

fn String members_at(uint line, uint character, String source = SOURCE) @local
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	Uri u = uri::from_file_path(mem, "/virtual/demo.c3");
	defer u.free();
	proj.workspace.process_file("/virtual/demo.c3", source);
	DString out;
	out.tinit();
	foreach (item : completion::resolve(&proj, u, { .line = line, .character = character })!!) out.appendf(" %s ", item.label);
	return out.str_view();
}

fn void enum_value_has_ordinal_and_description() @test => test::eq(members_at(11, 16), " ordinal  description ");
fn void fault_has_description_and_type() @test => test::eq(members_at(12, 16), " type  description ");
fn void enum_type_has_no_value_properties() @test => test::eq(members_at(6, 7, TYPING_TYPE), " RED  GREEN ");
fn void constdef_value_has_no_properties() @test => test::eq(members_at(14, 6, TYPING_MODE), "");

<*
 Completions after `stmt`, typed in a function body, up to its `.`.
*>
fn String members_after(String stmt) @local
{
	String source = string::tformat("module demo;\n\nenum Color : char (String hex) { RED { \"f00\" }, GREEN { \"0f0\" } }\nmacro show(v, $m) {}\nmacro typed(int $m) {}\nmacro rt(m) {}\n\nfn void main()\n{\n\t%s\n}\n", stmt);
	return members_at(9, (uint)stmt.len + 1, source);
}

fn void enum_type_offers_member_refs_to_ct_macro_param() @test => test::eq(members_after("show(Color.RED, Color."), " RED  GREEN  hex ");
fn void enum_type_offers_member_refs_to_reflect() @test => test::eq(members_after("String s = $reflect(Color."), " RED  GREEN  hex ");
fn void enum_type_offers_member_refs_to_ct_var() @test => test::eq(members_after("var $x = Color."), " RED  GREEN  hex ");
fn void enum_type_hides_member_refs_from_runtime_param() @test => test::eq(members_after("rt(Color."), " RED  GREEN ");
fn void enum_type_hides_member_refs_from_typed_ct_param() @test => test::eq(members_after("typed(Color."), " RED  GREEN ");
fn void enum_type_hides_member_refs_from_runtime_var() @test => test::eq(members_after("Color c = Color."), " RED  GREEN ");
