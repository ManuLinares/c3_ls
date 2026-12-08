module featdef_check_tests;
import diag_capture, analyzer::core;

const String NOT_DEFINED = "This feature has not been defined, use $featdef to define it. Checking for a feature without defining it is deprecated.";

fn void featdef_errors_like_c3c() @test
{
	String[] sources = {
		"module t;\n$featdef LINUX;\n",
		"module t;\n$featdef B;\n$featdef B = WIN32;\n",
		"module t;\n$featdef B = WIN32;\n$featdef B;\n",
		"module t;\n$featdef B = LINUX;\n$featdef B = LINUX;\n",
		"module t;\n$featdef A = B;\n",
		"module t;\n$featdef A = B;\n$featdef B = A;\n",
		"module t;\n$featdef A = true;\n",
		"module t;\n$featdef B;\n$featdef A = B && B;\n",
		"module t;\n$featdef B;\n$featdef A = ~B;\n",
		"module t;\n<* @require true *>\n$featdef A;\n",
		"module t;\n<*\n @param x : \"x\"\n*>\n$featdef A;\n",
		"module t;\n<* @pure *>\n$featdef A;\n",
		"module t;\n$featdef B = @feat(WIN32);\n$featdef B;\n",
	};
	String[] messages = {
		"'LINUX' is a built-in feature and cannot be redeclared.",
		"'B' was already declared, and derived $featdefs may only be declared once.",
		"'B' was already declared, and derived $featdefs may only be declared once.",
		"'B' was already declared, and derived $featdefs may only be declared once.",
		"'B' is not a defined feature.",
		"The default of feature 'A' depends on itself.",
		"A derived feature may only refer to other features.",
		"Only feature names, '!', '&', '|' and '( )' are allowed in a derived feature.",
		"Only feature names, '!', '&', '|' and '( )' are allowed in a derived feature.",
		"Contracts are only used for modules, functions and macros.",
		"Contracts are only used for modules, functions and macros.",
		"Contracts are only used for modules, functions and macros.",
		"'B' was already declared, and derived $featdefs may only be declared once.",
	};
	Location[] starts = { { 1, 9 }, { 2, 9 }, { 2, 9 }, { 2, 9 }, { 1, 13 }, { 1, 9 }, { 1, 13 }, { 2, 13 }, { 2, 13 }, { 1, 0 }, { 1, 0 }, { 1, 0 }, { 2, 9 } };
	foreach (i, src : sources)
	{
		Diag[] errs = diag_capture::errors_for(src);
		assert(errs.len == 1, "%s: %s", src, errs);
		test::eq(errs[0].message, messages[i]);
		test::eq(errs[0].range.start, starts[i]);
	}
}

fn void featdef_redeclaration_notes_the_first() @test
{
	Diag[] notes = diag_capture::diagnostics_for("module t;\n$featdef B;\n$featdef B = WIN32;\n", NOTE);
	test::eq(notes.len, 1);
	test::eq(notes[0].message, "The previous declaration was here.");
	test::eq(notes[0].range.start, (Location){ 1, 9 });
}

fn void valid_featdefs_have_no_errors() @test
{
	String[] sources = {
		"module t;\n$featdef PLAIN;\n$featdef PLAIN;\nmodule t2;\n$featdef PLAIN;\n$featdef BOTH = !PLAIN & (LINUX | !LINUX);\n",
		"module t;\n$featdef A = B | LINUX;\n$featdef B;\n",
		"module t;\n<* Docs only.\n @return \"x\"\n @deprecated *>\n$featdef A;\n",
		"module t;\n$featdef NATIVE_F128;\n",
	};
	foreach (src : sources)
	{
		Diag[] errs = diag_capture::errors_for(src);
		assert(errs.len == 0, "%s: %s", src, errs.len ? errs[0].message : "");
	}
}

fn void undefined_feature_noted_when_the_stdlib_declares_features() @test
{
	String uses = "module t;\nfn void f() @feat(UNDEF_X) {}\nfn void main() { $if $feat(UNDEF_Y): $endif }\nfn void g() @feat(LINUX | STD_FEATURE) {}\n";
	Diag[] notes = diag_capture::diagnostics_for(string::tformat("%smodule std::core::env;\n$featdef STD_FEATURE;\n", uses), NOTE);
	test::eq(notes.len, 2);
	test::eq(notes[0].message, NOT_DEFINED);
	test::eq(notes[0].range.start, (Location){ 1, 18 });
	test::eq(notes[1].range.start, (Location){ 2, 27 });
}

fn void undefined_feature_not_noted_for_stdlibs_without_featdef() @test
{
	test::eq(diag_capture::diagnostics_for("module t;\nfn void f() @feat(UNDEF_X) {}\n", NOTE).len, 0);
}

fn void derived_feature_set_for_the_build_is_an_error() @test
{
	String src = "module t;\n$featdef B;\n$featdef A = B;\n";
	Diag[] errs = diag_capture::diagnostics_for(src, ERROR, { "A" });
	test::eq(errs.len, 1);
	test::eq(errs[0].message, "'A' is a derived feature (declared with '=') and cannot be set with '-D' or added as a project 'feature'.");
	test::eq(errs[0].range.start, (Location){ 2, 9 });
	test::eq(diag_capture::diagnostics_for(src, ERROR, { "B" }).len, 0);
}

const String NOT_FEATURE_NAMES = "One or more feature names were expected here, like '@feat(MY_FEATURE)'. Arbitrary expressions are only valid when using `@if`.";

fn void invalid_feature_lists_reported_where_c3c_evaluates_them() @test
{
	String[] sources = {
		"module t;\nfn void a() @feat(~MACOS) {}\n",
		"module t;\nfn void a() @feat(WIN32 | -MACOS) {}\n",
		"module t;\nfn bool b() => $feat(~WIN32);\n",
		"module t;\nfn bool b() => $feat(linux);\n",
		"module t;\nfn bool b() => $feat(LINUX | io::X);\n",
	};
	String[] messages = {
		NOT_FEATURE_NAMES,
		NOT_FEATURE_NAMES,
		NOT_FEATURE_NAMES,
		"A feature name was expected here, features are all uppercase, like 'FOO'.",
		"A feature name cannot have a path, did you want to use `@if` instead?",
	};
	Location[] starts = { { 1, 18 }, { 1, 26 }, { 1, 21 }, { 1, 21 }, { 1, 29 } };
	foreach (i, src : sources)
	{
		Diag[] errs = diag_capture::errors_for(src);
		assert(errs.len == 1, "%s: %d errors", src, errs.len);
		test::eq(errs[0].message, messages[i]);
		test::eq(errs[0].range.start, starts[i]);
	}
	// Like c3c, alternatives after one that holds are not evaluated.
	test::eq(diag_capture::errors_for("module t;\n$featdef ON = LINUX | !LINUX;\nfn void a() @feat(ON, ~MACOS) {}\n").len, 0);
}
