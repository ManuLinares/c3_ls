module parser_message_tests;
import diag_capture, analyzer::core;

macro String first_error(String src) => diag_capture::errors_for(src)[0].message;

fn void short_body_missing_semicolon() @test
{
	test::eq(first_error("module t;\nfn int f() => 1 2;\n"), "Expected ';'");
}

fn void group_missing_rparen() @test
{
	test::eq(first_error("module t;\nint x = (1 2);\n"), "Expected ')'");
}

fn void expand_missing_lparen() @test
{
	test::eq(first_error("module t;\n$expand 1);\n"), "Expected '('");
}

fn void ct_if_missing_colon() @test
{
	test::eq(first_error("module t;\nfn void f()\n{\n\t$if true\n\t$endif\n}\n"), "Expected ':' after $if expression");
}

fn void label_missing_colon() @test
{
	foreach (stmt : (String[]){ "switch FOO (x) { default: }", "if FOO (x) {}", "while FOO (x) {}", "for FOO (;;) {}", "do FOO {} while (false);", "foreach FOO (y : z) {}" })
	{
		String src = string::tformat("module t;\nfn void f(int x, int[] z)\n{\n\t%s\n}\n", stmt);
		test::eq(first_error(src), "The name must be followed by a ':', did you forget it?");
	}
}

fn void unterminated_string_ends_at_line_end() @test
{
	String src = "module mytmp;\nfn void f(String s) {}\nfn void main()\n{\n\tf(\"Hello World!);\n\tString name = \"Stefanos\";\n\tf(name);\n}\n";
	Diag[] errs = diag_capture::errors_for(src);
	test::eq(errs[0].message, "The end of the line was reached while parsing the string. Did you forget (or accidentally add) a '\"' somewhere?");
	// Errors stay on the broken line; the lines after it are fine.
	foreach (err : errs) assert(err.range.start.line == 4, "%s", errs);
}

fn void unterminated_literals_report_c3c_messages() @test
{
	test::eq(first_error("module t;\nString s = \"abc"), "The end of the file was reached while parsing the string. Did you forget (or accidentally add) a '\"' somewhere?");
	test::eq(first_error("module t;\nchar c = 'a;\nint y = 1;\n"), "A line break is not allowed in a character literal.");
	test::eq(first_error("module t;\nchar c = 'a"), "The character literal did not terminate.");
	test::eq(first_error("module t;\nString s = `abc;\nint y = 1;\n"), "Reached the end of the file looking for the end of the raw string that starts here. Did you forget a '`' somewhere?");
	test::eq(first_error("module t;\nchar[] c = b64\"YWJj"), "The base64 string seems to be missing a terminating '\"'");
}

fn void missing_semicolon_reported_after_previous_token() @test
{
	// c3c: 5:11, right after `1`.
	Diag[] errs = diag_capture::errors_for("module t;\nfn void f(int a) {}\nfn void main()\n{\n\tint x = 1\n\tint y = 2;\n}\n");
	assert(errs.len >= 1, "no error");
	test::eq(errs[0].range.start.line, 4);
	test::eq(errs[0].range.start.column, 10);
}

fn void messages_show_source_spelling() @test
{
	test::eq(first_error("module t;\nfn void f(String s, int i) {}\nfn void main()\n{\n\tf(\"%s \", 1\n\tint[ a;\n}\n"), "Expected ')'.");
	test::eq(first_error("module t;\nfn void main()\n{\n\tint[ a;\n}\n"), "Expected ']'.");
	test::eq(first_error("module t;\nfn void main()\n{\n\tint x = );\n}\n"), "An expression was expected.");
	test::eq(first_error("module t;\nfn void main()\n{\n\tint x = 1\n}\n"), "Expected ';'.");
	test::eq(first_error("module t;\nfn void main()\n{\n\tint x = 1;\n"), "Expected '}'.");
	test::eq(first_error("module t;\ntypedef foo = int;\n"), "Names of types must start with an uppercase letter.");
}

fn void unexpected_multibyte_character_reported_once() @test
{
	sz count;
	foreach (d : diag_capture::errors_for("module t;\nint i = 1 § 2;\n"))
	{
		if (!d.message.starts_with("Unexpected character")) continue;
		count++;
		test::eq(d.message, "Unexpected character: §");
	}
	test::eq(count, 1);
}

fn void generic_typedef_and_interface_parse_cleanly() @test
{
	String src = `module t;
interface Named
{
	fn String name();
}
struct Boo <Type> { Type x; }
typedef Foo (Named) <Type> = Boo{Type};
typedef Bar (Named) <Type> = int;
fn String Foo.name(&self) @dynamic => "foo";
fn String Bar.name(&self) @dynamic => "bar";
interface Getter <Type>
{
	fn Type get();
}
struct Box (Getter{int}) { int v; }
fn int Box.get(&self) @dynamic => self.v;
fn void main() { Foo{int} a; Bar{int} b; a.name(); b.name(); Box x = { 7 }; Getter{int} g = &x; g.get(); }
`;
	test::eq(diag_capture::errors_for(src).len, 0);
}

fn void generic_params_accepted_where_c3c_allows() @test
{
	String[] sources = {
		"module t;\nenum Color : int <Type> { RED }\nfn void main() { Color{int} c = Color{int}.RED; }\n",
		"module t;\nbitstruct Bits : uint <Type> { bool a : 0; }\nfn void main() { Bits{int} b; }\n",
		"module t;\nconstdef Cs : int <Type> { A = 1 }\nfn void main() { Cs{int} c = Cs{int}.A; }\n",
		"module t;\nType g <Type>;\nfn void main() { g{int} = 1; }\n",
		"module t;\nconst Type C <Type> = 1;\nfn void main() { int x = C{int}; }\n",
		"module t;\nattrdef @Foo <Type> = @inline;\nfn void main() {}\n",
	};
	foreach (src : sources)
	{
		Diag[] errs = diag_capture::errors_for(src);
		assert(errs.len == 0, "%s: %s", src, errs.len ? errs[0].message : "");
	}
}

fn void generic_params_rejected_on_methods_and_faults() @test
{
	String[] sources = {
		"module t;\nstruct Foo { int a; }\nfn void Foo.bar(&self) <Type> {}\n",
		"module t;\nstruct Foo { int a; }\nmacro void Foo.bar(&self) <Type> {}\n",
		"module t;\nfaultdef X <Type>;\n",
	};
	Location[] names = { { 2, 12 }, { 2, 15 }, { 1, 9 } };
	foreach (i, src : sources)
	{
		Diag[] errs = diag_capture::errors_for(src);
		assert(errs.len == 1, "%s: %d errors", src, errs.len);
		test::eq(errs[0].message, "This declaration cannot be generic.");
		test::eq(errs[0].range.start, names[i]);
	}
}

fn void simd_attribute_after_vector_type() @test
{
	String src = "module t;\nconst N = 16;\nfn bool[<N>] @simd get() => {};\nstruct Vecs { int[<4>] v; int[<4>] @simd s; }\nfn void main()\n{\n\tbool[<N>] @simd b = get();\n\tVecs v;\n}\n";
	Diag[] errs = diag_capture::errors_for(src);
	assert(errs.len == 0, "%s", errs.len ? errs[0].message : "");
}

fn void only_simd_attribute_after_vector_type() @test
{
	String[] sources = {
		"module t;\nmacro int[<4>] @foo() => {};\n",
		"module t;\nfn void main() { int[<4>] @align x; }\n",
		"module t;\nfn void main() { int[<*>] @simd x = { 1, 2 }; }\n",
	};
	String[] messages = {
		"Only '@simd' is a valid attribute, found '@foo'.",
		"Only '@simd' is a valid attribute, found '@align'.",
		"The '@simd' attribute cannot be used on an inferred vector type.",
	};
	Location[] starts = { { 1, 15 }, { 1, 26 }, { 1, 26 } };
	foreach (i, src : sources)
	{
		Diag[] errs = diag_capture::errors_for(src);
		assert(errs.len >= 1, "%s: no errors", src);
		test::eq(errs[0].message, messages[i]);
		test::eq(errs[0].range.start, starts[i]);
	}
}

fn void bitstruct_member_attributes_after_name_and_range() @test
{
	String src = "module t;\nbitstruct Flags : int\n{\n\tbool a @tag(\"foo\", \"a\");\n\tbool b;\n}\nmacro first_bit() => 3;\nmacro last_bit() => 4;\nbitstruct Bar : int\n{\n\tint a : 0..2 @tag(\"foo\", \"a\");\n\tint b : first_bit()..(last_bit()) @tag(\"foo\", \"b\");\n\tbool c : 5 @tag(\"foo\", \"c\");\n}\nfn void main()\n{\n\tString s = $reflect(Bar.b).get_tag(\"foo\");\n\tString t = $reflect(Flags.a).get_tag(\"foo\");\n}\n";
	Diag[] errs = diag_capture::errors_for(src);
	assert(errs.len == 0, "%s", errs.len ? errs[0].message : "");
}

fn void asm_attributes_accepted() @test
{
	String src = "module t;\nfn void main()\n{\n\tasm @align { nop; }\n\tasm @pure { nop; }\n\tasm @pure @align { nop; }\n\tasm(\"nop\") @align;\n\tasm(\"nop\") @pure @align;\n\tasm(\"nop\");\n}\n";
	Diag[] errs = diag_capture::errors_for(src);
	assert(errs.len == 0, "%s", errs.len ? errs[0].message : "");
}

fn void asm_attributes_rejected_like_c3c() @test
{
	String[] sources = {
		"module t;\nfn void main() { asm @foo { nop; } }\n",
		"module t;\nfn void main() { asm(\"nop\") @pure @pure; }\n",
		"module t;\nfn void main() { asm @pure (\"nop\"); }\n",
		"module t;\nfn void main() { asm(\"nop\") @inline; }\n",
	};
	String[] messages = {
		"Only '@pure' and '@align' attributes are allowed.",
		"'@pure' should only appear once.",
		"Expected '{' after the attribute.",
		"Only '@pure' and '@align' attributes are allowed.",
	};
	Location[] starts = { { 1, 21 }, { 1, 34 }, { 1, 27 }, { 1, 28 } };
	foreach (i, src : sources)
	{
		Diag[] errs = diag_capture::errors_for(src);
		assert(errs.len >= 1, "%s: no errors", src);
		test::eq(errs[0].message, messages[i]);
		test::eq(errs[0].range.start, starts[i]);
	}
}

fn void foreach_variable_type_with_module_path() @test
{
	String src = "module t;\nimport foo;\nfn void main()\n{\n\tfoo::Foo[2] list = { (foo::Foo)1, (foo::Foo)2 };\n\tforeach (foo::Foo f : list) {}\n\tforeach (i, foo::Foo f : list) {}\n\tforeach (foo::Foo* &f : list) {}\n}\nmodule foo;\ntypedef Foo = int;\n";
	Diag[] errs = diag_capture::errors_for(src);
	assert(errs.len == 0, "%s", errs.len ? errs[0].message : "");
}

fn void named_arguments_with_every_parameter_name_kind() @test
{
	String src = "module t;\nmacro @named($bar, $Type, #expr, value)\n{\n\t$Type a = $bar;\n\treturn a + #expr + value;\n}\nfn void main()\n{\n\tint x = @named($bar: 167, $Type: int, #expr: 2, value: 3);\n}\n";
	Diag[] errs = diag_capture::errors_for(src);
	assert(errs.len == 0, "%s", errs.len ? errs[0].message : "");
}

fn void lambda_with_generic_return_type() @test
{
	String src = "module t;\nimport gen;\nstruct Box <Type> { Type v; }\nfn void main()\n{\n\tvar a = fn gen::Aa{float}() => {};\n\tvar b = fn Box{int}(int x) => { x };\n\ta();\n\tb(1);\n}\nmodule gen <Ba>;\nstruct Aa { Ba x; }\n";
	Diag[] errs = diag_capture::errors_for(src);
	assert(errs.len == 0, "%s", errs.len ? errs[0].message : "");
}

fn void featdef_forms_parse() @test
{
	String src = "module t;\n$featdef ON = LINUX | !LINUX;\n$featdef OFF;\n$featdef PLAIN;\n$featdef OFF;\n<* Both *>\n$featdef BOTH = ON & !OFF & !PLAIN;\nfn void main()\n{\n\t$assert $feat(ON);\n\t$assert !$feat(OFF);\n\t$assert $feat(BOTH);\n}\n";
	Diag[] errs = diag_capture::errors_for(src);
	assert(errs.len == 0, "%s", errs.len ? errs[0].message : "");
}

fn void featdef_syntax_errors_like_c3c() @test
{
	String[] sources = {
		"module t;\n$featdef foo;\n",
		"module t;\n$featdef A default true;\n",
		"module t;\nfn void main()\n{\n\t$featdef A;\n}\n",
	};
	String[] messages = {
		"Expected a feature name, like '$featdef MY_FEATURE;'.",
		"Expected ';'.",
		"$featdef is only valid at the top level.",
	};
	Location[] starts = { { 1, 9 }, { 1, 10 }, { 3, 1 } };
	foreach (i, src : sources)
	{
		Diag[] errs = diag_capture::errors_for(src);
		assert(errs.len == 1, "%s: %s", src, errs);
		test::eq(errs[0].message, messages[i]);
		test::eq(errs[0].range.start, starts[i]);
	}
}

fn void parse_reports_failure_for_any_syntax_error() @test
{
	foreach (src : (String[]){ "module t;\nfn void main({\n", "module t;\nint x = (1 2);\n", "module t;\nint i = 1 § 2;\n" })
	{
		AnalyzerContext* ctx = context::create(mem);
		defer context::free(ctx);
		assert(!context::parse_and_register(ctx, src, "t.c3"), "%s", src);
	}
	AnalyzerContext* ctx = context::create(mem);
	defer context::free(ctx);
	assert(context::parse_and_register(ctx, "module t;\nfn void main() {}\n", "t.c3"));
}

fn void float128_is_a_plain_name() @test
{
	Diag[] errs = diag_capture::errors_for("module t;\nfn void main() { int float128 = 1; }\n");
	assert(errs.len == 0, "%s", errs);
	assert(diag_capture::errors_for("module t;\nfn void main() { float128 x; }\n").len > 0);
}
