module lsp::completion_test @test;

import lsp::core;
import lsp::analysis::completion;
import analyzer::sema::query;
import lsp;
import uri;
import std::io;
import std::collections::list, std::sort;

fn void test_keyword_and_global_completion()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = "module my_test;\nfn void my_cool_function() {}\nfn void main() {\n  my_\n}\n";
	Uri doc_uri = uri::from_file_path(mem, "/virtual/comp_test.c3");
	defer doc_uri.free();

	proj.workspace.process_file("/virtual/comp_test.c3", source);

	LspPosition pos = {.line = 3,.character = 5 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	assert(items.len > 0);
	bool found_fn = false;
	foreach (item : items)
	{
		if (item.label == "my_cool_function") found_fn = true;
	}
	assert(found_fn);
}

fn void test_member_completion()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = "module my_test;\nstruct Point { int x; int y; }\nfn void main() {\n  Point p;\n  Point.\n}\n";
	Uri doc_uri = uri::from_file_path(mem, "/virtual/comp_member.c3");
	defer doc_uri.free();

	proj.workspace.process_file("/virtual/comp_member.c3", source);

	LspPosition pos = {.line = 4,.character = 8 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	assert(items.len > 0);
	bool found_x = false;
	bool found_y = false;
	foreach (item : items)
	{
		if (item.label == "x") found_x = true;
		if (item.label == "y") found_y = true;
	}
	assert(found_x);
	assert(found_y);
}

fn void test_self_member_completion_in_method()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = "module vec_app;\nstruct Vector2 {\n  float x;\n  float y;\n}\nfn void Vector2.scale(&self, float factor) {\n  self.\n}\nfn void Vector2.translate(&this, float dx, float dy) {\n  this.\n}\n";
	Uri doc_uri = uri::from_file_path(mem, "/virtual/comp_self.c3");
	defer doc_uri.free();

	proj.workspace.process_file("/virtual/comp_self.c3", source);
	// 1. Completion on `self.`
	LspPosition pos1 = {.line = 6,.character = 7 };
	CompletionItem[] items1 = completion::resolve(&proj, doc_uri, pos1)!!;

	assert(items1.len >= 2);
	bool found_x1 = false;
	bool found_y1 = false;
	foreach (item : items1)
	{
		if (item.label == "x") found_x1 = true;
		if (item.label == "y") found_y1 = true;
	}
	assert(found_x1);
	assert(found_y1);
	// 2. Completion on `this.`
	LspPosition pos2 = {.line = 9,.character = 7 };
	CompletionItem[] items2 = completion::resolve(&proj, doc_uri, pos2)!!;

	assert(items2.len >= 2);
	bool found_x2 = false;
	bool found_y2 = false;
	foreach (item : items2)
	{
		if (item.label == "x") found_x2 = true;
		if (item.label == "y") found_y2 = true;
	}
	assert(found_x2);
	assert(found_y2);
}

fn void test_static_and_instance_reflection_separation()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;
enum Status { IDLE, ACTIVE }
fn void run() {
  Status s;
  s.
  Status::
}
`;

	Uri doc_uri = uri::from_file_path(mem, "/virtual/comp_refl.c3");
	defer doc_uri.free();

	proj.workspace.process_file("/virtual/comp_refl.c3", source);
	// 1. Dot access on instance `s.` (line 4, col 4) -> must NOT include reflection properties
	LspPosition dot_pos = {.line = 4,.character = 4 };
	CompletionItem[] dot_items = completion::resolve(&proj, doc_uri, dot_pos)!!;
	foreach (item : dot_items)
	{
		assert(item.label != "alignment" && item.label != "typeid");
	}
	// 2. Static access on `Status::` (line 5, col 10) -> must include properties with valid docs
	LspPosition static_pos = {.line = 5,.character = 10 };
	CompletionItem[] static_items = completion::resolve(&proj, doc_uri, static_pos)!!;
	bool found_size = false;
	foreach (item : static_items)
	{
		if (item.label == "size")
		{
			found_size = true;
			assert(item.documentation.kind == MARKDOWN);
			assert(item.documentation.value.len > 0);
		}
	}
	assert(found_size);
}

fn void test_import_completion_and_submodules()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String lib_io = "<*\n Standard I/O module\n*>\nmodule std::io;\nfn void print(String s) {}\n";
	String lib_math = "<*\n Math functions\n*>\nmodule std::math;\nfn double sin(double x) { return 0.0; }\n";
	String app_code = "module app;\nimport \nimport std:\nimport std::\n";

	proj.workspace.process_file("/virtual/lib_io.c3", lib_io);
	proj.workspace.process_file("/virtual/lib_math.c3", lib_math);
	proj.workspace.process_file("/virtual/app_import.c3", app_code);

	Uri app_uri = uri::from_file_path(mem, "/virtual/app_import.c3");
	defer app_uri.free();
	// 1. Completion on `import ` (line 1, col 7) -> lists modules and has doc contracts
	LspPosition pos1 = {.line = 1,.character = 7 };
	CompletionItem[] items1 = completion::resolve(&proj, app_uri, pos1)!!;
	bool found_std_io = false;
	foreach (item : items1)
	{
		if (item.label == "std::io")
		{
			found_std_io = true;
			assert(item.documentation.value.contains("Standard I/O module"));
		}
	}
	assert(found_std_io);
	// 2. Completion on `import std:` (line 2, col 11) -> suggests `:io` and `:math`
	LspPosition pos2 = {.line = 2,.character = 11 };
	CompletionItem[] items2 = completion::resolve(&proj, app_uri, pos2)!!;
	bool found_colon_io = false;
	foreach (item : items2)
	{
		if (item.label == "io")
		{
			found_colon_io = true;
			assert(item.insertText == ":io");
		}
	}
	assert(found_colon_io);
	// 3. Completion on `import std::` (line 3, col 12) -> suggests `io` and `math`
	LspPosition pos3 = {.line = 3,.character = 12 };
	CompletionItem[] items3 = completion::resolve(&proj, app_uri, pos3)!!;
	bool found_io = false;
	bool found_math = false;
	foreach (item : items3)
	{
		if (item.label == "io")
		{
			found_io = true;
			assert(item.insertText == "io");
		}
		if (item.label == "math") found_math = true;
	}
	assert(found_io);
	assert(found_math);
}

fn void test_module_visibility_and_fault_ranking()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String regex_mod = `module regex;
faultdef SYNTAX_ERROR, NO_MATCH;
fn void compile(String pat) {}
fn void internal_helper() @private {}
`;
	String app1_code = `module app1;
import regex;
fn void run() {
  fault a = regex::
}
`;
	String app2_code = `module app2;
import regex @public;
fn void run() {
  regex::
}
`;

	proj.workspace.process_file("/virtual/regex.c3", regex_mod);
	proj.workspace.process_file("/virtual/app1.c3", app1_code);
	proj.workspace.process_file("/virtual/app2.c3", app2_code);

	Uri app1_uri = uri::from_file_path(mem, "/virtual/app1.c3");
	defer app1_uri.free();
	Uri app2_uri = uri::from_file_path(mem, "/virtual/app2.c3");
	defer app2_uri.free();
	// 1. Normal import on `fault a = regex::` (line 3, col 19)
	LspPosition pos1 = {.line = 3,.character = 19 };
	CompletionItem[] items1 = completion::resolve(&proj, app1_uri, pos1)!!;

	bool found_syntax_error = false;
	bool found_private_in_app1 = false;
	foreach (item : items1)
	{
		if (item.label == "SYNTAX_ERROR")
		{
			found_syntax_error = true;
			assert(item.sortText.starts_with("0001_"));
		}
		if (item.label == "internal_helper") found_private_in_app1 = true;
	}
	assert(found_syntax_error);
	assert(!found_private_in_app1);
	// 2. `@public` import on `regex::` in app2 (line 3, col 9)
	LspPosition pos2 = {.line = 3,.character = 9 };
	CompletionItem[] items2 = completion::resolve(&proj, app2_uri, pos2)!!;
	bool found_private_in_app2 = false;
	foreach (item : items2)
	{
		if (item.label == "internal_helper") found_private_in_app2 = true;
	}
	assert(found_private_in_app2);
}

fn void test_enum_and_variant_doc_comments()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `<* Event actions documentation *>
enum SdlEventAction
{
	<* Add events to the back of the queue. *>
	ADDEVENT,
	PEEKEVENT,
}

fn void test_fn() {
	SdlEventAction a;
	SdlEventAction.
}
`;

	proj.workspace.process_file("/virtual/enum_docs.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/enum_docs.c3");
	defer doc_uri.free();
	// 1. Completion on `SdlEventAction.` (line 10, char 16)
	LspPosition pos = {.line = 10,.character = 16 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	CompletionItem addevent_item;
	bool found_addevent = false;
	foreach (item : items)
	{
		if (item.label == "ADDEVENT")
		{
			addevent_item = item;
			found_addevent = true;
			break;
		}
	}
	assert(found_addevent);
	// 2. Resolve ADDEVENT item documentation
	completion::resolve_item(&proj, &addevent_item);
	assert(addevent_item.documentation.value.contains("Add events to the back of the queue."));
	// 3. Hover on `enum SdlEventAction` (line 1, col 6)
	LspPosition enum_pos = {.line = 1,.character = 6 };
	String h = hover::hover(&proj, doc_uri, enum_pos)!!;
	assert(h.contains("Event actions documentation"));
}

fn void test_multiline_copyright_comment_completion_suppression()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module std::math::nolibc @feat(NO_LIBC, C3_MATH);

/* origin: FreeBSD /usr/src/lib/msun/src/k_cosf.c */
/*
 * Conversion to float by Ian Lance Taylor, Cygnus Support, ian@cygnus.com.
 * Debugged and optimized by Bruce D. Evans.
 */
/*
 * ====================================================
 * Copyright (C) 1993 by Sun Microsystems, Inc. All rights reserved.
 *
 * Developed at SunPro, a Sun Microsystems, Inc. business.
 * Permission to use, copy, modify, and distribute this
 * software is freely granted, provided that this notice
 * is preserved.
 * ====================================================
 */
/* |cos(x) - c(x)| < 2**-34.1 (~[-5.37e-11, 5.295e-11]). */

const double C0 @private = -0x1ffffffd0c5e81.0p-54;
`;

	proj.workspace.process_file("/virtual/math_comment.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/math_comment.c3");
	defer doc_uri.free();
	// Line 14: ` * Permission to use, copy, modify, and distribute this` (char 55)
	LspPosition pos = {.line = 14,.character = 55 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	assert(items.len == 0);
}

fn void test_scoped_module_completion_resolve_disambiguation() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String m1_code = "module m1;\nfn void log() {}\n";
	String m2_code = "module m2;\nfn void log() {}\n";
	String m3_code = "module m3;\nfn void log() {}\n";
	String m4_code = "module m4;\nfn void log() {}\n";
	String m5_code = "module m5;\nfn void log() {}\n";
	String sdl_mod = "module sdl3;\nfn void log(char* fmt, ...) {}\n";
	String app_code = "module app;\nimport sdl3;\nfn void main() {\n  sdl3::log\n}\n";

	proj.workspace.process_file("/virtual/m1.c3", m1_code);
	proj.workspace.process_file("/virtual/m2.c3", m2_code);
	proj.workspace.process_file("/virtual/m3.c3", m3_code);
	proj.workspace.process_file("/virtual/m4.c3", m4_code);
	proj.workspace.process_file("/virtual/m5.c3", m5_code);
	proj.workspace.process_file("/virtual/sdl3.c3", sdl_mod);
	proj.workspace.process_file("/virtual/app.c3", app_code);

	Uri app_uri = uri::from_file_path(mem, "/virtual/app.c3");
	defer app_uri.free();

	LspPosition pos = { .line = 3, .character = 11 };
	CompletionItem[] items = completion::resolve(&proj, app_uri, pos)!!;

	CompletionItem log_item;
	bool found_log = false;
	foreach (item : items)
	{
		if (item.label == "log")
		{
			log_item = item;
			found_log = true;
			break;
		}
	}
	assert(found_log);
	assert(log_item.detail == "fn void log(char* fmt, ...)");

	completion::resolve_item(&proj, &log_item);
	assert(log_item.documentation.value.contains("char* fmt"));
}

fn void test_primitive_type_method_completion() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;
fn float float.do_something(&self) => 25.7;
fn bool char.is_special(self) => self == '!';

fn void test_float() {
  float lala;
  lala.
}

fn void test_char() {
  char c = 'a';
  c.
}
`;

	proj.workspace.process_file("/virtual/prim_methods.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/prim_methods.c3");
	defer doc_uri.free();

	// 1. Completion on `lala.` (line 6, character 7)
	LspPosition float_pos = { .line = 6, .character = 7 };
	CompletionItem[] float_items = completion::resolve(&proj, doc_uri, float_pos)!!;
	bool found_do_something = false;
	foreach (item : float_items)
	{
		if (item.label == "do_something") found_do_something = true;
	}
	assert(found_do_something);

	// 2. Completion on `c.` (line 11, character 4)
	LspPosition char_pos = { .line = 11, .character = 4 };
	CompletionItem[] char_items = completion::resolve(&proj, doc_uri, char_pos)!!;
	bool found_is_special = false;
	foreach (item : char_items)
	{
		if (item.label == "is_special") found_is_special = true;
	}
	assert(found_is_special);
}

fn void test_vector_type_method_completion() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;
fn float float[<3>].custom_norm(self) => 1.0f;

fn void test() {
  float[<3>] vec;
  vec.
}
`;

	proj.workspace.process_file("/virtual/vec_methods.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/vec_methods.c3");
	defer doc_uri.free();

	LspPosition pos = { .line = 5, .character = 6 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	bool found_swizzle = false;
	bool found_custom_norm = false;
	foreach (item : items)
	{
		if (item.label == "xyz") found_swizzle = true;
		if (item.label == "custom_norm") found_custom_norm = true;
		if (item.detail == "swizzle") assert(query::is_swizzle(item.label), "c3c rejects .%s", item.label);
	}
	assert(found_swizzle);
	assert(found_custom_norm);
}

fn void test_literal_dot_completion() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;
fn bool String.custom_check(String self) => true;

fn void test() {
  "hello world".
}
`;

	proj.workspace.process_file("/virtual/str_lit.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/str_lit.c3");
	defer doc_uri.free();

	LspPosition pos = { .line = 4, .character = 16 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	bool found_custom_check = false;
	foreach (item : items)
	{
		if (item.label == "custom_check") found_custom_check = true;
	}
	assert(found_custom_check);
}

fn void test_string_literal_with_interior_dots_completion() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;
fn bool String.custom_validator(String self) => true;

fn void test() {
  "asd.".
  "file.name.with.many.dots.tar.gz".
}
`;

	proj.workspace.process_file("/virtual/str_dots.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/str_dots.c3");
	defer doc_uri.free();

	// 1. Completion on `"asd.".` (line 4, character 9)
	LspPosition pos1 = { .line = 4, .character = 9 };
	CompletionItem[] items1 = completion::resolve(&proj, doc_uri, pos1)!!;
	bool found1 = false;
	foreach (item : items1)
	{
		if (item.label == "custom_validator") found1 = true;
	}
	assert(found1);

	// 2. Completion on `"file.name.with.many.dots.tar.gz".` (line 5, character 36)
	LspPosition pos2 = { .line = 5, .character = 36 };
	CompletionItem[] items2 = completion::resolve(&proj, doc_uri, pos2)!!;
	bool found2 = false;
	foreach (item : items2)
	{
		if (item.label == "custom_validator") found2 = true;
	}
	assert(found2);
}

fn void test_pointer_and_numeric_literal_dot_completion() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;
struct Point { int x; int y; }
fn void Point.reset(&self) { self.x = 0; self.y = 0; }
fn double double.custom_double_func(self) => self * 2.0;

fn void test_ptr() {
  Point pt;
  Point* p = &pt;
  p.
}

fn void test_num() {
  (3.14).
}
`;

	proj.workspace.process_file("/virtual/ptr_and_num.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/ptr_and_num.c3");
	defer doc_uri.free();

	// 1. Completion on pointer `p.` (line 8, character 4)
	LspPosition ptr_pos = { .line = 8, .character = 4 };
	CompletionItem[] ptr_items = completion::resolve(&proj, doc_uri, ptr_pos)!!;
	bool found_x = false;
	bool found_reset = false;
	foreach (item : ptr_items)
	{
		if (item.label == "x") found_x = true;
		if (item.label == "reset") found_reset = true;
	}
	assert(found_x);
	assert(found_reset);

	// 2. Completion on `(3.14).` (line 12, character 9)
	LspPosition num_pos = { .line = 12, .character = 9 };
	CompletionItem[] num_items = completion::resolve(&proj, doc_uri, num_pos)!!;
	bool found_dbl = false;
	foreach (item : num_items)
	{
		if (item.label == "custom_double_func") found_dbl = true;
	}
	assert(found_dbl);
}

fn void test_multiline_dot_completion() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;
fn void test() {
  String text = "hello";
  text
    .
}
`;

	proj.workspace.process_file("/virtual/multiline_dot.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/multiline_dot.c3");
	defer doc_uri.free();

	LspPosition pos = { .line = 4, .character = 5 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	bool found_len = false;
	foreach (item : items)
	{
		if (item.label == "len") found_len = true;
		assert(item.label != "while" && item.label != "import");
	}
	assert(found_len);
}

fn void test_multiline_string_chain_completion() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module demo;
fn String String.trim(String self) => self;
fn String String.strip_prefix(String self, String p) => self;
fn String String.treplace(String self, String from, String to) => self;
fn bool String.starts_with(String self, String p) => true;

fn void demo() {
    String text = "   Hello World from C3!   ";
    sz result = text
        .trim()
        .strip_prefix("Hello")
        .treplace("World", "C3!")
        .
}
`;

	proj.workspace.process_file("/virtual/multiline_chain.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/multiline_chain.c3");
	defer doc_uri.free();

	LspPosition pos = { .line = 12, .character = 9 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	bool found_len = false;
	bool found_starts_with = false;
	foreach (item : items)
	{
		if (item.label == "len") found_len = true;
		if (item.label == "starts_with") found_starts_with = true;
	}

	assert(found_len);
	assert(found_starts_with);
}

fn void test_designated_initializer_field_completion() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;

struct CgltfFileOptions {
    int json_token_count;
    int memory;
}

struct CgltfOptions {
    CgltfFileOptions file;
    int type;
}

fn void test() {
    CgltfOptions options = { . };
    CgltfOptions options2 = {
        .file = {
            .
        }
    };
    (CgltfFileOptions){ . };
    (CgltfFileOptions[1])({ { . } });
}
`;

	proj.workspace.process_file("/virtual/des_comp.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/des_comp.c3");
	defer doc_uri.free();

	// 1. Direct designated initializer `CgltfOptions options = { . }` (line 13, char 30)
	LspPosition pos1 = { .line = 13, .character = 30 };
	CompletionItem[] items1 = completion::resolve(&proj, doc_uri, pos1)!!;
	bool found_file1 = false;
	bool found_type1 = false;
	foreach (item : items1)
	{
		if (item.label == "file") found_file1 = true;
		if (item.label == "type") found_type1 = true;
	}
	assert(found_file1);
	assert(found_type1);

	// 2. Nested designated initializer `.file = { . }` (line 16, char 13)
	LspPosition pos2 = { .line = 16, .character = 13 };
	CompletionItem[] items2 = completion::resolve(&proj, doc_uri, pos2)!!;
	bool found_json = false;
	bool found_mem = false;
	foreach (item : items2)
	{
		if (item.label == "json_token_count") found_json = true;
		if (item.label == "memory") found_mem = true;
	}
	assert(found_json);
	assert(found_mem);

	// 3. Compound literal `(CgltfFileOptions){ . }` (line 19, char 25)
	LspPosition pos3 = { .line = 19, .character = 25 };
	CompletionItem[] items3 = completion::resolve(&proj, doc_uri, pos3)!!;
	bool found_json3 = false;
	foreach (item : items3)
	{
		if (item.label == "json_token_count") found_json3 = true;
	}
	assert(found_json3);

	// 4. Array compound literal `(CgltfFileOptions[1])({ { . } })` (line 20, char 31)
	LspPosition pos4 = { .line = 20, .character = 31 };
	CompletionItem[] items4 = completion::resolve(&proj, doc_uri, pos4)!!;
	bool found_json4 = false;
	foreach (item : items4)
	{
		if (item.label == "json_token_count") found_json4 = true;
	}
	assert(found_json4);
}

fn void test_enum_completion_on_member_assignment_rhs() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;

enum SdlGPUStoreOp {
    DONT_CARE,
    RESOLVE,
    STORE,
}

struct SdlGPUColorTargetInfo {
    SdlGPUStoreOp store_op;
}

fn void test() {
    SdlGPUColorTargetInfo info;
    info.store_op = 
}
`;

	proj.workspace.process_file("/virtual/enum_assign.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/enum_assign.c3");
	defer doc_uri.free();

	// Cursor at `info.store_op = ` (line 14, char 20)
	LspPosition pos = { .line = 14, .character = 20 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	bool found_dont_care = false;
	bool found_resolve = false;
	bool found_store = false;
	foreach (item : items)
	{
		if (item.label == "DONT_CARE")
		{
			found_dont_care = true;
			assert(item.sortText == "0000_DONT_CARE");
		}
		if (item.label == "RESOLVE") found_resolve = true;
		if (item.label == "STORE") found_store = true;
	}
	assert(found_dont_care);
	assert(found_resolve);
	assert(found_store);
}

fn void test_designated_initializer_return_and_alloc_edge_cases() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;

struct FileOpts {
    int max_tokens;
    bool debug_mode;
}

struct Base {
    int base_id;
}

struct Derived {
    inline Base base;
    String name;
}

fn FileOpts get_options() {
    return { . };
}

fn void test() {
    FileOpts* opts = mem::new(FileOpts, { . });
    Derived d = { . };
}
`;

	// `mem::new` as the stdlib declares it: `#init` takes the `$Type` passed.
	proj.workspace.process_file("/virtual/mem.c3", `module std::core::mem;
macro new($Type, #init = ...) @safemacro
{
	$Type* val;
	$if $defined(#init):
		*val = #init;
	$endif
	return val;
}
`);
	proj.workspace.process_file("/virtual/edge_comp.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/edge_comp.c3");
	defer doc_uri.free();

	// 1. Return statement designated initializer `return { . }` (line 17, char 14)
	LspPosition pos1 = { .line = 17, .character = 14 };
	CompletionItem[] items1 = completion::resolve(&proj, doc_uri, pos1)!!;
	bool found_max_tokens1 = false;
	foreach (item : items1)
	{
		if (item.label == "max_tokens") found_max_tokens1 = true;
	}
	assert(found_max_tokens1);

	// 2. mem::new designated initializer `mem::new(FileOpts, { . })` (line 21, char 43)
	LspPosition pos2 = { .line = 21, .character = 43 };
	CompletionItem[] items2 = completion::resolve(&proj, doc_uri, pos2)!!;
	bool found_debug_mode2 = false;
	foreach (item : items2)
	{
		if (item.label == "debug_mode") found_debug_mode2 = true;
	}
	assert(found_debug_mode2);

	// 3. Inline substruct field in designated initializer `Derived d = { . }` (line 22, char 19)
	LspPosition pos3 = { .line = 22, .character = 19 };
	CompletionItem[] items3 = completion::resolve(&proj, doc_uri, pos3)!!;
	bool found_base_id3 = false;
	bool found_name3 = false;
	foreach (item : items3)
	{
		if (item.label == "base_id") found_base_id3 = true;
		if (item.label == "name") found_name3 = true;
	}
	assert(found_base_id3);
	assert(found_name3);
}

fn void test_designated_initializer_call_argument_completion() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;

struct ServerConfig {
    int port;
    String host;
    bool enable_tls;
}

struct Client {
    int id;
}

fn void configure_server(ServerConfig cfg, int timeout) {}
fn void Client.connect(&self, ServerConfig cfg) {}

fn void test() {
    configure_server({ . }, 30);

    Client client;
    client.connect({ . });
}
`;

	proj.workspace.process_file("/virtual/call_des_comp.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/call_des_comp.c3");
	defer doc_uri.free();

	// 1. Function call argument `configure_server({ . }, 30)` -> cursor after `.` at character 24
	LspPosition pos1 = { .line = 16, .character = 24 };
	CompletionItem[] items1 = completion::resolve(&proj, doc_uri, pos1)!!;
	bool found_port1 = false;
	bool found_host1 = false;
	bool found_tls1 = false;
	foreach (item : items1)
	{
		if (item.label == "port") found_port1 = true;
		if (item.label == "host") found_host1 = true;
		if (item.label == "enable_tls") found_tls1 = true;
	}
	assert(found_port1);
	assert(found_host1);
	assert(found_tls1);

	// 2. Method call argument `client.connect({ . })` -> cursor after `.` at character 22
	LspPosition pos2 = { .line = 19, .character = 22 };
	CompletionItem[] items2 = completion::resolve(&proj, doc_uri, pos2)!!;
	bool found_port2 = false;
	bool found_host2 = false;
	bool found_tls2 = false;
	foreach (item : items2)
	{
		if (item.label == "port") found_port2 = true;
		if (item.label == "host") found_host2 = true;
		if (item.label == "enable_tls") found_tls2 = true;
	}
	assert(found_port2);
	assert(found_host2);
	assert(found_tls2);
}

<*
 Bug 1: Interface completion should insert a plain type identifier,
 NOT a function-call snippet with parentheses like `Printable($1)`.
*>
fn void test_interface_completion_is_plain_text_not_snippet() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;
interface Printable {
    fn void print();
}

struct Foo (Print
`;

	proj.workspace.process_file("/virtual/iface_comp.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/iface_comp.c3");
	defer doc_uri.free();

	// Cursor right after `Print` on line 5, character 17
	LspPosition pos = { .line = 5, .character = 17 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	bool found = false;
	foreach (item : items)
	{
		if (item.label == "Printable")
		{
			found = true;
			// FAILS on current code:
			// item.insertText is "Printable($1)" and item.insertTextFormat is SNIPPET
			test::eq(item.insertText, "Printable");
			test::eq(item.insertTextFormat, InsertTextFormat.PLAIN_TEXT);
			assert(!item.insertText.contains("("));
			break;
		}
	}
	assert(found);
}

<*
 Bug 2: When completing members under a module namespace (`geom::`),
 only free functions, structs, and module-level symbols should be suggested.
 Methods and macro methods attached to types (with associated_type) MUST be excluded.
*>
fn void test_methods_excluded_from_module_namespace_completion() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String geom_mod = `module geom;

struct Vector2 {
    float x;
    float y;
}

fn void free_func() {}
fn void Vector2.scale(&self, float factor) {}
macro void Vector2.reset(&self) {}
`;

	String app_code = `module app;
import geom;

fn void main() {
    geom::
}
`;

	proj.workspace.process_file("/virtual/geom.c3", geom_mod);
	proj.workspace.process_file("/virtual/app.c3", app_code);

	Uri app_uri = uri::from_file_path(mem, "/virtual/app.c3");
	defer app_uri.free();

	// Cursor right after `geom::` on line 4, character 10
	LspPosition pos = { .line = 4, .character = 10 };
	CompletionItem[] items = completion::resolve(&proj, app_uri, pos)!!;

	bool found_free_func = false;
	bool found_vector2 = false;
	bool found_scale_method = false;
	bool found_reset_macro = false;

	foreach (item : items)
	{
		if (item.label == "free_func") found_free_func = true;
		if (item.label == "Vector2") found_vector2 = true;
		if (item.label == "scale") found_scale_method = true;
		if (item.label == "reset") found_reset_macro = true;
	}

	// Module globals/types MUST be suggested
	assert(found_free_func);
	assert(found_vector2);

	// FAILS on current code:
	// `scale` and `reset` are methods, but are currently leaked into `geom::`
	assert(!found_scale_method);
	assert(!found_reset_macro);
}

<*
 Verifies that typing at the file top-level suggests declaration keywords
 (`fn`, `struct`, `interface`, etc.) and excludes statement-only keywords (`while`, `for`).
*>
fn void test_top_level_declaration_keyword_completion() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = "module app;\n\n";
	proj.workspace.process_file("/virtual/top_level_kw.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/top_level_kw.c3");
	defer doc_uri.free();

	// Cursor at line 1, character 0 (top-level outside any function)
	LspPosition pos = { .line = 1, .character = 0 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	bool found_fn = false;
	bool found_struct = false;
	bool found_interface = false;
	bool found_while = false;
	bool found_for = false;

	foreach (item : items)
	{
		if (item.label == "fn") found_fn = true;
		if (item.label == "struct") found_struct = true;
		if (item.label == "interface") found_interface = true;
		if (item.label == "while") found_while = true;
		if (item.label == "for") found_for = true;
	}

	// Must suggest top-level declarations
	assert(found_fn);
	assert(found_struct);
	assert(found_interface);

	// Must NOT suggest statements at top level
	assert(!found_while);
	assert(!found_for);
}

<*
 Verifies that bare code completion inside a function does not leak
 raw module paths (like `std::io`) into the completion list.
*>
fn void test_module_paths_excluded_from_expression_completion() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String io_mod = "module std::io;\nfn void print(String s) {}\n";
	String source = `module app;
import std::io;

fn void main() {
    
}
`;

	proj.workspace.process_file("/virtual/io.c3", io_mod);
	proj.workspace.process_file("/virtual/app_expr.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/app_expr.c3");
	defer doc_uri.free();

	// Line 4, character 4 inside main() body
	LspPosition pos = { .line = 4, .character = 4 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	bool found_qualifier = false;
	foreach (item : items)
	{
		// Module paths belong in import statements, not inside expression bodies.
		assert(!item.label.contains("::"), "%s", item.label);
		// The last segment qualifies names: `io::print`.
		if (item.label == "io" && item.kind == MODULE) found_qualifier = true;
	}
	assert(found_qualifier);
}

<*
 Feature 1: Typing inside a function or method call argument list
 suggests parameter names as named argument completions (`host: `, `enable_tls: `),
 while properly excluding parameters already satisfied positionally or by name.
*>
fn void test_named_argument_completion_inside_call() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;

fn void configure(int port, String host, bool ssl_enabled) {}

fn void main() {
    configure(8080, );
    configure(8080, host: "localhost", );
}
`;

	proj.workspace.process_file("/virtual/named_arg_comp.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/named_arg_comp.c3");
	defer doc_uri.free();

	// 1. Line 5: `    configure(8080, );` cursor after first comma (col 20)
	// `port` was satisfied by positional argument 8080 -> must NOT suggest `port:`
	LspPosition pos1 = { .line = 5, .character = 20 };
	CompletionItem[] items1 = completion::resolve(&proj, doc_uri, pos1)!!;

	bool found_port1 = false;
	bool found_host1 = false;
	bool found_ssl1 = false;
	foreach (item : items1)
	{
		if (item.label == "port:") found_port1 = true;
		if (item.label == "host:") found_host1 = true;
		if (item.label == "ssl_enabled:") found_ssl1 = true;
	}

	assert(!found_port1);
	assert(found_host1);
	assert(found_ssl1);

	// 2. Line 6: `    configure(8080, host: "localhost", );` cursor after second comma (col 39)
	// `port` satisfied positionally, `host` satisfied by name -> only `ssl_enabled:` allowed!
	LspPosition pos2 = { .line = 6, .character = 39 };
	CompletionItem[] items2 = completion::resolve(&proj, doc_uri, pos2)!!;

	bool found_port2 = false;
	bool found_host2 = false;
	bool found_ssl2 = false;
	foreach (item : items2)
	{
		if (item.label == "port:") found_port2 = true;
		if (item.label == "host:") found_host2 = true;
		if (item.label == "ssl_enabled:") found_ssl2 = true;
	}

	assert(!found_port2);
	assert(!found_host2);
	assert(found_ssl2);
}

<*
 Feature 2: Completing a void function at the statement level
 appends a semicolon (`do_log(${1:msg});`), whereas non-void calls do not.
*>
fn void test_auto_semicolon_on_void_call_completion() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;

fn void do_log(String msg) {}
fn int compute_val(int x) => x * 2;

fn void main() {
    do_
    int r = compute_
}
`;

	proj.workspace.process_file("/virtual/auto_semi_comp.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/auto_semi_comp.c3");
	defer doc_uri.free();

	// 1. Completion on `do_` at statement level (line 6, col 7)
	LspPosition pos1 = { .line = 6, .character = 7 };
	CompletionItem[] items1 = completion::resolve(&proj, doc_uri, pos1)!!;

	bool found_log = false;
	foreach (item : items1)
	{
		if (item.label == "do_log")
		{
			found_log = true;
			test::eq(item.insertText, "do_log(${1:msg});");
			test::eq(item.insertTextFormat, InsertTextFormat.SNIPPET);
		}
	}
	assert(found_log);

	// 2. Completion on `compute_` inside expression/assignment (line 7, col 20)
	LspPosition pos2 = { .line = 7, .character = 20 };
	CompletionItem[] items2 = completion::resolve(&proj, doc_uri, pos2)!!;

	bool found_compute = false;
	foreach (item : items2)
	{
		if (item.label == "compute_val")
		{
			found_compute = true;
			test::eq(item.insertText, "compute_val(${1:x})");
		}
	}
	assert(found_compute);
}

fn void test_zero_param_call_completion_has_no_tabstops() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;

fn void do_stuff() {}
fn int get_val() => 42;

struct Target { int id; }
fn void Target.reset(&self) {}

fn void main() {
    Target t;
    do_st
    int x = get_v
    t.res
}
`;

	proj.workspace.process_file("/virtual/zero_params.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/zero_params.c3");
	defer doc_uri.free();

	// 1. Statement-level void 0-param function: cursor after `do_st` (line 10, col 9)
	LspPosition pos1 = { .line = 10, .character = 9 };
	CompletionItem[] items1 = completion::resolve(&proj, doc_uri, pos1)!!;
	bool found_do_stuff = false;
	foreach (item : items1)
	{
		if (item.label == "do_stuff")
		{
			found_do_stuff = true;
			test::eq(item.insertText, "do_stuff();");
			test::eq(item.insertTextFormat, InsertTextFormat.PLAIN_TEXT);
		}
	}
	assert(found_do_stuff);

	// 2. Expression-level non-void 0-param function: cursor after `get_v` (line 11, col 17)
	LspPosition pos2 = { .line = 11, .character = 17 };
	CompletionItem[] items2 = completion::resolve(&proj, doc_uri, pos2)!!;
	bool found_get_val = false;
	foreach (item : items2)
	{
		if (item.label == "get_val")
		{
			found_get_val = true;
			test::eq(item.insertText, "get_val()");
			test::eq(item.insertTextFormat, InsertTextFormat.PLAIN_TEXT);
		}
	}
	assert(found_get_val);

	// 3. Statement-level void method taking only &self: cursor after `t.res` (line 12, col 9)
	LspPosition pos3 = { .line = 12, .character = 9 };
	CompletionItem[] items3 = completion::resolve(&proj, doc_uri, pos3)!!;
	bool found_reset = false;
	foreach (item : items3)
	{
		if (item.label == "reset")
		{
			found_reset = true;
			test::eq(item.insertText, "reset();");
			test::eq(item.insertTextFormat, InsertTextFormat.PLAIN_TEXT);
		}
	}
	assert(found_reset);
}

fn void test_enum_call_provides_named_args() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;

enum LogLevel { DEBUG, INFO, ERROR }
fn void configure(LogLevel level, int timeout) {}

fn void main() {
    configure(
}
`;

	proj.workspace.process_file("/virtual/enum_named_arg.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/enum_named_arg.c3");
	defer doc_uri.free();

	// Line 6, col 14: inside `configure(`
	LspPosition pos = { .line = 6, .character = 14 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	bool found_variant = false;
	bool found_named_arg = false;

	foreach (item : items)
	{
		if (item.label == "DEBUG") found_variant = true;
		if (item.label == "level:") found_named_arg = true;
	}

	assert(found_variant);
	assert(found_named_arg);
}

<*
 Feature 3: Fuzzy subsequence completion matching (`v2` matches `Vector2`,
 and `ccl` matches `custom_clamp`).
*>
fn void test_fuzzy_completion_matching() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;

struct Vector2 {
    float x;
    float y;
}
fn double double.custom_clamp(self, double min, double max) => self;

fn void main() {
    v2
    double d = 3.14;
    d.ccl
}
`;

	proj.workspace.process_file("/virtual/fuzzy_comp.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/fuzzy_comp.c3");
	defer doc_uri.free();

	// 1. `v2` fuzzy matches `Vector2` (line 9, col 6)
	LspPosition pos1 = { .line = 9, .character = 6 };
	CompletionItem[] items1 = completion::resolve(&proj, doc_uri, pos1)!!;
	bool found_v2 = false;
	foreach (item : items1)
	{
		if (item.label == "Vector2") found_v2 = true;
	}
	assert(found_v2);

	// 2. `d.ccl` fuzzy matches `custom_clamp` (line 11, col 9)
	LspPosition pos2 = { .line = 11, .character = 9 };
	CompletionItem[] items2 = completion::resolve(&proj, doc_uri, pos2)!!;
	bool found_clamp = false;
	foreach (item : items2)
	{
		if (item.label == "custom_clamp") found_clamp = true;
	}
	assert(found_clamp);
}

<*
 Smart Built-in Types Test 1:
 Verifies that inside a struct definition (CONTAINER scope), built-in types
 like `sz`, `int`, and `String` are suggested with top priority (`0001_`).
*>
fn void test_builtin_types_completion_in_struct() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;

struct Buffer {
    s
}
`;

	proj.workspace.process_file("/virtual/type_struct_comp.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/type_struct_comp.c3");
	defer doc_uri.free();

	// Line 3, col 5 inside struct Buffer { s| }
	LspPosition pos = { .line = 3, .character = 5 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	bool found_sz = false;
	bool found_short = false;
	bool found_string = false;

	foreach (item : items)
	{
		if (item.label == "sz")
		{
			found_sz = true;
			test::eq(item.sortText, "0001_sz");
			test::eq(item.kind, CompletionItemKind.CLASS);
		}
		if (item.label == "short") found_short = true;
		if (item.label == "String") found_string = true;
	}

	assert(found_sz);
	assert(found_short);
	assert(found_string);
}

<*
 Smart Built-in Types Test 2:
 Verifies that inside a function body, a local variable (e.g. `i`)
 is ranked higher than built-in types (`int`, `ichar`, `iptr`)
 so loop variables are never hijacked by autocomplete.
*>
fn void test_builtin_types_ranked_below_locals_in_execution() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;

fn void run() {
    int i = 0;
    int index = 10;
    i
}
`;

	proj.workspace.process_file("/virtual/type_local_rank.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/type_local_rank.c3");
	defer doc_uri.free();

	// Line 5, col 5 at `    i|`
	LspPosition pos = { .line = 5, .character = 5 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	String local_i_sort = "";
	String type_int_sort = "";

	foreach (item : items)
	{
		if (item.label == "i" && item.kind == VARIABLE)
		{
			local_i_sort = item.sortText;
		}
		if (item.label == "int" && item.kind == CLASS)
		{
			type_int_sort = item.sortText;
		}
	}

	assert(local_i_sort.len > 0);
	assert(type_int_sort.len > 0);

	// "0001_i" must sort strictly before "0020_int"
	assert(local_i_sort.compare_to(type_int_sort) < 0);
}

<*
 Smart Built-in Types Test 3:
 Verifies that inside generic brackets `List{|}` and casts `(|)`,
 built-in types receive top ranking (`0001_`).
*>
fn void test_builtin_types_in_generics_and_casts() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;

fn void run() {
    List{u
    (u
}
`;

	proj.workspace.process_file("/virtual/type_pos_comp.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/type_pos_comp.c3");
	defer doc_uri.free();

	// 1. Inside `List{u` (line 3, col 10)
	LspPosition pos1 = { .line = 3, .character = 10 };
	CompletionItem[] items1 = completion::resolve(&proj, doc_uri, pos1)!!;

	bool found_uint1 = false;
	foreach (item : items1)
	{
		if (item.label == "uint")
		{
			found_uint1 = true;
			test::eq(item.sortText, "0001_uint");
		}
	}
	assert(found_uint1);

	// 2. Inside `(u` cast (line 4, col 6)
	LspPosition pos2 = { .line = 4, .character = 6 };
	CompletionItem[] items2 = completion::resolve(&proj, doc_uri, pos2)!!;

	bool found_uint2 = false;
	foreach (item : items2)
	{
		if (item.label == "uint")
		{
			found_uint2 = true;
			test::eq(item.sortText, "0001_uint");
		}
	}
	assert(found_uint2);
}

fn void test_issue_7_array_index_initializer_completion() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;

struct MyStruct {
    int foo;
    int bar;
}

fn void test() {
    MyStruct[1] works = {
        {
            .
        }
    };

    MyStruct[1] nowork = {
        [0] = {
            .
        }
    };

    MyStruct[1] chained = {
        [0].
    };
}
`;

	proj.workspace.process_file("/virtual/issue_7.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/issue_7.c3");
	defer doc_uri.free();

	// 1. `works` without index: line 10, col 13
	LspPosition pos1 = { .line = 10, .character = 13 };
	CompletionItem[] items1 = completion::resolve(&proj, doc_uri, pos1)!!;
	bool found_foo1 = false;
	bool found_bar1 = false;
	foreach (item : items1)
	{
		if (item.label == "foo") found_foo1 = true;
		if (item.label == "bar") found_bar1 = true;
	}
	assert(found_foo1);
	assert(found_bar1);

	// 2. `nowork` with `[0] = { .`: line 16, col 13
	LspPosition pos2 = { .line = 16, .character = 13 };
	CompletionItem[] items2 = completion::resolve(&proj, doc_uri, pos2)!!;
	bool found_foo2 = false;
	bool found_bar2 = false;
	bool found_global2 = false;
	foreach (item : items2)
	{
		if (item.label == "foo") found_foo2 = true;
		if (item.label == "bar") found_bar2 = true;
		if (item.label == "nowork" || item.label.starts_with("@")) found_global2 = true;
	}
	assert(found_foo2);
	assert(found_bar2);
	assert(!found_global2);

	// 3. `chained` with `[0].`: line 21, col 12
	LspPosition pos3 = { .line = 21, .character = 12 };
	CompletionItem[] items3 = completion::resolve(&proj, doc_uri, pos3)!!;
	bool found_foo3 = false;
	bool found_bar3 = false;
	foreach (item : items3)
	{
		if (item.label == "foo") found_foo3 = true;
		if (item.label == "bar") found_bar3 = true;
	}
	assert(found_foo3);
	assert(found_bar3);
}

fn void test_issue_8_module_member_fuzzy_matching() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;

module sdl3;
fn void sdl_init_window() {}
fn void sdl_destroy_window() {}
fn void sdl_render_present() {}

module app;
import sdl3;

fn void main() {
    sdl3::init_win
}
`;

	proj.workspace.process_file("/virtual/issue_8.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/issue_8.c3");
	defer doc_uri.free();

	// Line 12: `    sdl3::init_win` (col 18)
	LspPosition pos = { .line = 12, .character = 18 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	bool found_init_win = false;
	foreach (item : items)
	{
		if (item.label == "sdl_init_window") found_init_win = true;
	}
	assert(found_init_win);
}

fn void test_issue_9_enum_rhs_and_struct_member_completion() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;

enum Foo {
    BAR
}

constdef Bar {
    BAZ = 1
}

struct MyStruct {
    Foo f;
    Bar b;
}

Foo other = BAR;

fn void test() {
    Foo f = 
    MyStruct ms = { .f = 
    MyStruct ms2 = { .b = 
}
`;

	proj.workspace.process_file("/virtual/issue_9.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/issue_9.c3");
	defer doc_uri.free();

	// 1. `Foo f = ` (line 18, col 12) -> only BAR, Foo, other
	LspPosition pos1 = { .line = 18, .character = 12 };
	CompletionItem[] items1 = completion::resolve(&proj, doc_uri, pos1)!!;

	bool has_bar1 = false;
	bool has_foo_type1 = false;
	bool has_other1 = false;
	bool has_builtin1 = false;

	foreach (item : items1)
	{
		if (item.label == "BAR") has_bar1 = true;
		if (item.label == "Foo") has_foo_type1 = true;
		if (item.label == "other") has_other1 = true;
		if (item.label == "any" || item.label == "bool" || item.label == "int") has_builtin1 = true;
	}
	assert(has_bar1);
	assert(has_foo_type1);
	assert(has_other1);
	assert(!has_builtin1);

	// 2. `MyStruct ms = { .f = ` (line 19, col 25) -> suggests BAR
	LspPosition pos2 = { .line = 19, .character = 25 };
	CompletionItem[] items2 = completion::resolve(&proj, doc_uri, pos2)!!;

	bool has_bar2 = false;
	bool has_builtin2 = false;
	foreach (item : items2)
	{
		if (item.label == "BAR") has_bar2 = true;
		if (item.label == "any" || item.label == "bool" || item.label == "int") has_builtin2 = true;
	}
	assert(has_bar2);
	assert(!has_builtin2);

	// 3. `MyStruct ms2 = { .b = ` (line 20, col 26) -> suggests BAZ
	LspPosition pos3 = { .line = 20, .character = 26 };
	CompletionItem[] items3 = completion::resolve(&proj, doc_uri, pos3)!!;

	bool has_baz3 = false;
	bool has_builtin3 = false;
	foreach (item : items3)
	{
		if (item.label == "BAZ") has_baz3 = true;
		if (item.label == "any" || item.label == "bool" || item.label == "int") has_builtin3 = true;
	}
	assert(has_baz3);
	assert(!has_builtin3);
}

fn void test_issue_5_exclude_already_set_fields() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;

struct MyStruct {
    int foo;
    int bar;
}

fn void test() {
    MyStruct ms = {
        .foo = 0,
        .
    };
}
`;

	proj.workspace.process_file("/virtual/issue_5_set.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/issue_5_set.c3");
	defer doc_uri.free();

	// Cursor at line 10, col 9 (`        .`)
	LspPosition pos = { .line = 10, .character = 9 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	bool found_bar = false;
	bool found_foo = false;
	foreach (item : items)
	{
		if (item.label == "bar")
		{
			found_bar = true;
			test::eq(item.insertText, "bar = $1");
			test::eq(item.insertTextFormat, InsertTextFormat.SNIPPET);
		}
		if (item.label == "foo") found_foo = true;
	}

	assert(found_bar);
	assert(!found_foo);
}

fn void test_issue_5_optional_dot_and_auto_insertion() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;

struct MyStruct {
    int foo;
    int bar;
}

fn void test() {
    MyStruct ms = {
        
    };

    MyStruct ms2 = {
        .foo = 0,
        
    };
}
`;

	proj.workspace.process_file("/virtual/issue_5_opt.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/issue_5_opt.c3");
	defer doc_uri.free();

	// 1. Line 9, col 8 inside `MyStruct ms = { | }` (no dot present)
	LspPosition pos1 = { .line = 9, .character = 8 };
	CompletionItem[] items1 = completion::resolve(&proj, doc_uri, pos1)!!;

	bool found_foo1 = false;
	bool found_bar1 = false;
	bool found_global1 = false;

	foreach (item : items1)
	{
		if (item.label == "foo")
		{
			found_foo1 = true;
			test::eq(item.insertText, ".foo = $1");
			test::eq(item.insertTextFormat, InsertTextFormat.SNIPPET);
		}
		if (item.label == "bar") found_bar1 = true;
		if (item.label == "ms" || item.label == "while" || item.label == "import" || item.label.starts_with("@"))
		{
			found_global1 = true;
		}
	}

	assert(found_foo1);
	assert(found_bar1);
	assert(!found_global1);

	// 2. Line 14, col 8 inside `ms2` after `.foo = 0,` (no dot present)
	LspPosition pos2 = { .line = 14, .character = 8 };
	CompletionItem[] items2 = completion::resolve(&proj, doc_uri, pos2)!!;

	bool found_foo2 = false;
	bool found_bar2 = false;
	bool found_global2 = false;

	foreach (item : items2)
	{
		if (item.label == "foo") found_foo2 = true;
		if (item.label == "bar")
		{
			found_bar2 = true;
			test::eq(item.insertText, ".bar = $1");
			test::eq(item.insertTextFormat, InsertTextFormat.SNIPPET);
		}
		if (item.label == "ms" || item.label.starts_with("@")) found_global2 = true;
	}

	assert(!found_foo2);
	assert(found_bar2);
	assert(!found_global2);
}

fn void test_issue_11_designated_assignment_without_space_before_dot() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module allalaa;

enum Dir {
	NORTH
}

struct Game {
	int score;
	Dir dir;
}

fn int main(String[] args)
{
	Game g1 = {.dir = };
	Game g2 = { .score = 12,.dir = };
	Game g3 = {
		.score = 12,.dir = 
	}
	return 0;
}
`;

	proj.workspace.process_file("/virtual/issue_11.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/issue_11.c3");
	defer doc_uri.free();

	// 1. `g1 = {.dir = ` (line 13, col 19)
	LspPosition pos1 = { .line = 13, .character = 19 };
	CompletionItem[] items1 = completion::resolve(&proj, doc_uri, pos1)!!;
	bool found1 = false;
	foreach (item : items1)
	{
		if (item.label == "NORTH")
		{
			found1 = true;
			test::eq(item.sortText, "0000_NORTH");
		}
	}
	assert(found1);

	// 2. `g2 = { .score = 12,.dir = ` (line 14, col 32)
	LspPosition pos2 = { .line = 14, .character = 32 };
	CompletionItem[] items2 = completion::resolve(&proj, doc_uri, pos2)!!;
	bool found2 = false;
	foreach (item : items2)
	{
		if (item.label == "NORTH")
		{
			found2 = true;
			test::eq(item.sortText, "0000_NORTH");
		}
	}
	assert(found2);

	// 3. `g3 = {\n\t\t.score = 12,.dir = ` (line 16, col 21)
	LspPosition pos3 = { .line = 16, .character = 21 };
	CompletionItem[] items3 = completion::resolve(&proj, doc_uri, pos3)!!;
	bool found3 = false;
	foreach (item : items3)
	{
		if (item.label == "NORTH")
		{
			found3 = true;
			test::eq(item.sortText, "0000_NORTH");
		}
	}
	assert(found3);
}

fn void test_detect_completion_scope_edge_cases() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;

enum State {
	IDLE,
	RUNNING
}

struct Inner {
	State st;
}

struct Outer {
	int id;
	Inner in;
	State state;
}

fn void main() {
	Outer o1 = {.state = };
	Outer o2 = { .id = 1,.state = };
	Outer o3 = {
		.id = 2,.in = { .st = }
	};

	Outer o4;
	o4.state = 

	int a = 1,b = 

	if (a == 1) {}
}
`;

	proj.workspace.process_file("/virtual/scope_edges.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/scope_edges.c3");
	defer doc_uri.free();

	// 1. `{.state = ` -> suggests State enum (IDLE) (line 18, col 22)
	LspPosition pos1 = { .line = 18, .character = 22 };
	CompletionItem[] items1 = completion::resolve(&proj, doc_uri, pos1)!!;
	bool found_idle1 = false;
	foreach (item : items1)
	{
		if (item.label == "IDLE") found_idle1 = true;
	}
	assert(found_idle1);

	// 2. `.id = 1,.state = ` -> suggests State enum (RUNNING) (line 19, col 31)
	LspPosition pos2 = { .line = 19, .character = 31 };
	CompletionItem[] items2 = completion::resolve(&proj, doc_uri, pos2)!!;
	bool found_running2 = false;
	foreach (item : items2)
	{
		if (item.label == "RUNNING") found_running2 = true;
	}
	assert(found_running2);

	// 3. Nested designated `.st = ` -> suggests State enum (IDLE) (line 21, col 24)
	LspPosition pos3 = { .line = 21, .character = 24 };
	CompletionItem[] items3 = completion::resolve(&proj, doc_uri, pos3)!!;
	bool found_idle3 = false;
	foreach (item : items3)
	{
		if (item.label == "IDLE") found_idle3 = true;
	}
	assert(found_idle3);

	// 4. `o4.state = ` -> member assignment resolves to State enum (line 25, col 12)
	LspPosition pos4 = { .line = 25, .character = 12 };
	CompletionItem[] items4 = completion::resolve(&proj, doc_uri, pos4)!!;
	bool found_idle4 = false;
	foreach (item : items4)
	{
		if (item.label == "IDLE") found_idle4 = true;
	}
	assert(found_idle4);

	// 5. `int a = 1,b = ` -> compact multiple decl resolves to int (line 27, col 15)
	LspPosition pos5 = { .line = 27, .character = 15 };
	CompletionItem[] items5 = completion::resolve(&proj, doc_uri, pos5)!!;
	assert(items5.len > 0);

	// 6. `if (a == 1)` -> comparison expression must not be trapped as type assignment (line 29, col 12)
	LspPosition pos6 = { .line = 29, .character = 12 };
	CompletionItem[] items6 = completion::resolve(&proj, doc_uri, pos6)!!;
	assert(items6.len > 0);
}

fn void test_designated_initializer_no_space_comprehensive() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module allalaa;

enum Dir {
	NORTH,
	SOUTH
}

struct Game {
	int score;
	Dir dir;
}

fn void play(Game g) {}

fn void main() {
	Game g1 = {.;
	Game g2 = { .score = 12,.;
	Game g3 = {.d;
	Game g4 = { .score = 12,.d;
	Game g5 = {.dir = N;
	Game g6 = { .score = 12,.dir = N;
	play({.dir = );
	play({.score = 12,.dir = );
}
`;

	proj.workspace.process_file("/virtual/comprehensive_edges.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/comprehensive_edges.c3");
	defer doc_uri.free();

	// 1. Field completion on `{.` without space (line 15, col 13)
	LspPosition pos1 = { .line = 15, .character = 13 };
	CompletionItem[] items1 = completion::resolve(&proj, doc_uri, pos1)!!;
	bool found_score1 = false;
	bool found_dir1 = false;
	foreach (item : items1)
	{
		if (item.label == "score") found_score1 = true;
		if (item.label == "dir") found_dir1 = true;
	}
	assert(found_score1);
	assert(found_dir1);

	// 2. Field completion on `,.` without space (line 16, col 26) -> excludes already-set `score`
	LspPosition pos2 = { .line = 16, .character = 26 };
	CompletionItem[] items2 = completion::resolve(&proj, doc_uri, pos2)!!;
	bool found_score2 = false;
	bool found_dir2 = false;
	foreach (item : items2)
	{
		if (item.label == "score") found_score2 = true;
		if (item.label == "dir") found_dir2 = true;
	}
	assert(!found_score2);
	assert(found_dir2);

	// 3. Field prefix completion on `{.d` (line 17, col 14)
	LspPosition pos3 = { .line = 17, .character = 14 };
	CompletionItem[] items3 = completion::resolve(&proj, doc_uri, pos3)!!;
	bool found_dir3 = false;
	foreach (item : items3)
	{
		if (item.label == "dir") found_dir3 = true;
	}
	assert(found_dir3);

	// 4. Field prefix completion on `,.d` (line 18, col 27)
	LspPosition pos4 = { .line = 18, .character = 27 };
	CompletionItem[] items4 = completion::resolve(&proj, doc_uri, pos4)!!;
	bool found_dir4 = false;
	foreach (item : items4)
	{
		if (item.label == "dir") found_dir4 = true;
	}
	assert(found_dir4);

	// 5. Enum value completion with prefix `N` after `{.dir = N` (line 19, col 20)
	LspPosition pos5 = { .line = 19, .character = 20 };
	CompletionItem[] items5 = completion::resolve(&proj, doc_uri, pos5)!!;
	bool found_north5 = false;
	foreach (item : items5)
	{
		if (item.label == "NORTH") found_north5 = true;
	}
	assert(found_north5);

	// 6. Enum value completion with prefix `N` after `,.dir = N` (line 20, col 33)
	LspPosition pos6 = { .line = 20, .character = 33 };
	CompletionItem[] items6 = completion::resolve(&proj, doc_uri, pos6)!!;
	bool found_north6 = false;
	foreach (item : items6)
	{
		if (item.label == "NORTH") found_north6 = true;
	}
	assert(found_north6);

	// 7. Call arg designated initializer `play({.dir = ` (line 21, col 14)
	LspPosition pos7 = { .line = 21, .character = 14 };
	CompletionItem[] items7 = completion::resolve(&proj, doc_uri, pos7)!!;
	bool found_north7 = false;
	foreach (item : items7)
	{
		if (item.label == "NORTH") found_north7 = true;
	}
	assert(found_north7);

	// 8. Call arg designated initializer `play({.score = 12,.dir = ` (line 22, col 26)
	LspPosition pos8 = { .line = 22, .character = 26 };
	CompletionItem[] items8 = completion::resolve(&proj, doc_uri, pos8)!!;
	bool found_north8 = false;
	foreach (item : items8)
	{
		if (item.label == "NORTH") found_north8 = true;
	}
	assert(found_north8);
}

fn void test_enum_associated_param_completion()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source =
		"module my_test;\n"
		"enum StandaloneAssocEnum : int (String tag)\n"
		"{\n"
		"    FIRST  { \"first\" },\n"
		"    SECOND { \"second\" }\n"
		"}\n"
		"fn void main() {\n"
		"    StandaloneAssocEnum asd;\n"
		"    asd.\n"
		"    StandaloneAssocEnum.FIRST.\n"
		"}\n";
	Uri doc_uri = uri::from_file_path(mem, "/virtual/comp_assoc_enum.c3");
	defer doc_uri.free();

	proj.workspace.process_file("/virtual/comp_assoc_enum.c3", source);

	// 1. Instance dot completion `asd.` (line 8, col 8)
	LspPosition pos1 = { .line = 8, .character = 8 };
	CompletionItem[] items1 = completion::resolve(&proj, doc_uri, pos1)!!;
	bool found_tag_instance = false;
	bool found_variant_on_instance = false;
	foreach (item : items1)
	{
		if (item.label == "tag") found_tag_instance = true;
		if (item.label == "FIRST" || item.label == "SECOND") found_variant_on_instance = true;
	}
	assert(found_tag_instance);
	assert(!found_variant_on_instance);

	// 2. Enum constant dot completion `StandaloneAssocEnum.FIRST.` (line 9, col 30)
	LspPosition pos2 = { .line = 9, .character = 30 };
	CompletionItem[] items2 = completion::resolve(&proj, doc_uri, pos2)!!;
	bool found_tag_constant = false;
	foreach (item : items2)
	{
		if (item.label == "tag") found_tag_constant = true;
	}
	assert(found_tag_constant);
}

fn void test_fault_and_excuse_completion()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source =
		"module my_test;\n"
		"excuse SOME_EXCUSE;\n"
		"excuse {\n"
		"    UAUA1,\n"
		"    UAUA2\n"
		"}\n"
		"fn int? kaka() {\n"
		"    SOME_\n"
		"    UAUA\n"
		"    fault f = \n"
		"    return 0;\n"
		"}\n";
	Uri doc_uri = uri::from_file_path(mem, "/virtual/comp_fault.c3");
	defer doc_uri.free();

	proj.workspace.process_file("/virtual/comp_fault.c3", source);

	// 1. Global excuse completion `SOME_` (line 7, col 9)
	LspPosition pos1 = { .line = 7, .character = 9 };
	CompletionItem[] items1 = completion::resolve(&proj, doc_uri, pos1)!!;
	bool found_some = false;
	foreach (item : items1)
	{
		if (item.label == "SOME_EXCUSE") found_some = true;
	}
	assert(found_some);

	// 2. Block excuse completion `UAUA` (line 8, col 8)
	LspPosition pos2 = { .line = 8, .character = 8 };
	CompletionItem[] items2 = completion::resolve(&proj, doc_uri, pos2)!!;
	bool found_uaua = false;
	foreach (item : items2)
	{
		if (item.label == "UAUA1") found_uaua = true;
	}
	assert(found_uaua);

	// 3. Type assignment `fault f = ` (line 9, col 14)
	LspPosition pos3 = { .line = 9, .character = 14 };
	CompletionItem[] items3 = completion::resolve(&proj, doc_uri, pos3)!!;
	bool found_fault_assign = false;
	foreach (item : items3)
	{
		if (item.label == "SOME_EXCUSE" || item.label == "UAUA1") found_fault_assign = true;
	}
	assert(found_fault_assign);
}

fn void test_enum_completion_in_comparison_and_switch_case() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module test_enum;

enum Color
{
	RED,
	GREEN,
	BLUE,
	YELLOW
}

fn void test_completions(Color c)
{
	Color chosen = 

	if (c == ) {}

	switch (c)
	{
		case :
			break;
		default:
			break;
	}
}
`;

	proj.workspace.process_file("/virtual/test_enum.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/test_enum.c3");
	defer doc_uri.free();

	// 1. Completion after `Color chosen = ` (line 12, col 16)
	LspPosition pos1 = { .line = 12, .character = 16 };
	CompletionItem[] items1 = completion::resolve(&proj, doc_uri, pos1)!!;
	bool found_red1 = false;
	bool found_green1 = false;
	bool found_c1 = false;
	bool found_chosen1 = false;
	bool found_color_type1 = false;
	foreach (item : items1)
	{
		if (item.label == "RED") found_red1 = true;
		if (item.label == "GREEN") found_green1 = true;
		if (item.label == "c") found_c1 = true;
		if (item.label == "chosen") found_chosen1 = true;
		if (item.label == "Color") found_color_type1 = true;
	}
	assert(found_red1);
	assert(found_green1);
	assert(found_c1);
	assert(!found_chosen1, "offered in its own initializer");
	assert(found_color_type1);

	// 2. Completion after `if (c == )` (line 14, col 10)
	LspPosition pos2 = { .line = 14, .character = 10 };
	CompletionItem[] items2 = completion::resolve(&proj, doc_uri, pos2)!!;
	bool found_red2 = false;
	bool found_green2 = false;
	bool found_c2 = false;
	bool found_chosen2 = false;
	bool found_color_type2 = false;
	foreach (item : items2)
	{
		if (item.label == "RED") found_red2 = true;
		if (item.label == "GREEN") found_green2 = true;
		if (item.label == "c") found_c2 = true;
		if (item.label == "chosen") found_chosen2 = true;
		if (item.label == "Color") found_color_type2 = true;
	}
	assert(found_red2);
	assert(found_green2);
	assert(found_c2);
	assert(found_chosen2);
	assert(found_color_type2);

	// 3. Completion at `case :` inside `switch (c)` (line 18, col 7)
	LspPosition pos3 = { .line = 18, .character = 7 };
	CompletionItem[] items3 = completion::resolve(&proj, doc_uri, pos3)!!;
	bool found_red3 = false;
	bool found_green3 = false;
	bool found_c3 = false;
	bool found_chosen3 = false;
	bool found_color_type3 = false;
	foreach (item : items3)
	{
		if (item.label == "RED") found_red3 = true;
		if (item.label == "GREEN") found_green3 = true;
		if (item.label == "c") found_c3 = true;
		if (item.label == "chosen") found_chosen3 = true;
		if (item.label == "Color") found_color_type3 = true;
	}
	assert(found_red3);
	assert(found_green3);
	assert(found_c3);
	assert(found_chosen3);
	assert(found_color_type3);
}

fn void test_switch_case_excludes_already_handled_variants() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module test_enum;

enum Color
{
	RED,
	GREEN,
	BLUE,
	YELLOW
}

fn void test_completions(Color c)
{
	switch (c)
	{
		case RED:
			break;
		case :
			break;
		default:
			break;
	}
}
`;

	proj.workspace.process_file("/virtual/test_switch_filter.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/test_switch_filter.c3");
	defer doc_uri.free();

	// Line 16, col 7: cursor at `case :`
	LspPosition pos = { .line = 16, .character = 7 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	bool found_red = false;
	bool found_green = false;
	bool found_blue = false;
	bool found_yellow = false;

	foreach (item : items)
	{
		if (item.label == "RED") found_red = true;
		if (item.label == "GREEN") found_green = true;
		if (item.label == "BLUE") found_blue = true;
		if (item.label == "YELLOW") found_yellow = true;
	}

	assert(!found_red);
	assert(found_green);
	assert(found_blue);
	assert(found_yellow);
}

fn void test_switch_case_suppress_completion_after_completed_label_colon() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module test_enum;

enum Color
{
	RED,
	GREEN,
	BLUE,
	YELLOW
}

fn Color give_me_color() => BLUE;

fn void test_completions(Color c)
{
	switch (c)
	{
		case RED:
			break;
		case GREEN:
		case give_me_color():
		default:
			break;
	}
}
`;

	proj.workspace.process_file("/virtual/test_switch_suppress.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/test_switch_suppress.c3");
	defer doc_uri.free();

	// 1. Immediately after colon in `case GREEN:` (line 18, col 13) -> 0 items
	LspPosition pos_green = { .line = 18, .character = 13 };
	CompletionItem[] items_green = completion::resolve(&proj, doc_uri, pos_green)!!;
	test::eq(items_green.len, 0);

	// 2. Immediately after colon in `case give_me_color():` (line 19, col 23) -> 0 items
	LspPosition pos_call = { .line = 19, .character = 23 };
	CompletionItem[] items_call = completion::resolve(&proj, doc_uri, pos_call)!!;
	test::eq(items_call.len, 0);

	// 3. Immediately after colon in `default:` (line 20, col 10) -> 0 items
	LspPosition pos_def = { .line = 20, .character = 10 };
	CompletionItem[] items_def = completion::resolve(&proj, doc_uri, pos_def)!!;
	test::eq(items_def.len, 0);
}

fn void test_ternary_colon_does_not_suggest_static_alignment() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;
fn void run() {
	int a = (true) ? 1 : 
}
`;

	proj.workspace.process_file("/virtual/ternary_colon.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/ternary_colon.c3");
	defer doc_uri.free();

	// Line 2, character 22: right after `1 : `
	LspPosition pos = { .line = 2, .character = 22 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	bool found_alignment = false;
	foreach (item : items)
	{
		if (item.label == "alignment" || item.insertText.contains(":alignment"))
		{
			found_alignment = true;
			break;
		}
	}
	assert(!found_alignment);
}

fn void test_case_double_colon_offers_static_completion() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;
enum Color { RED, GREEN, BLUE, YELLOW }

fn void run(Color c) {
	switch (c)
	{
		case Color::
			break;
	}
}
`;

	proj.workspace.process_file("/virtual/case_double_colon.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/case_double_colon.c3");
	defer doc_uri.free();

	// Line 6, character 14: right after `case Color::`
	LspPosition pos = { .line = 6, .character = 14 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	bool found_red = false;
	bool found_green = false;
	bool found_values = false;
	foreach (item : items)
	{
		if (item.label == "RED") found_red = true;
		if (item.label == "GREEN") found_green = true;
		if (item.label == "values") found_values = true;
	}
	assert(!found_red);
	assert(!found_green);
	assert(found_values);
}

fn void test_recursive_import_submodule_static_completion() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String file_mod = `module std::io::file;
fn void* open(String path, String mode) { return null; }
fn void* load_temp(String path) { return null; }
`;

	String app_code = `module sometest;
import std;

fn void test_fn() {
	file::
}
`;

	proj.workspace.process_file("/virtual/file.c3", file_mod);
	proj.workspace.process_file("/virtual/sometest.c3", app_code);

	Uri doc_uri = uri::from_file_path(mem, "/virtual/sometest.c3");
	defer doc_uri.free();

	// Line 4, character 7: right after `file::`
	LspPosition pos = { .line = 4, .character = 7 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	bool found_open = false;
	bool found_load_temp = false;
	foreach (item : items)
	{
		if (item.label == "open") found_open = true;
		if (item.label == "load_temp") found_load_temp = true;
	}
	assert(found_open);
	assert(found_load_temp);
}

fn void test_module_completion_only_suggests_modules() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = "module ";
	proj.workspace.process_file("/virtual/mod_comp.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/mod_comp.c3");
	defer doc_uri.free();

	LspPosition pos = { .line = 0, .character = 7 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	foreach (item : items)
	{
		test::eq(item.kind, CompletionItemKind.MODULE);
		assert(item.label != "fn" && item.label != "int" && item.label != "while");
	}
}

fn void test_constset_keyword_in_completions() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = "module app;\nconst";
	proj.workspace.process_file("/virtual/constset_comp.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/constset_comp.c3");
	defer doc_uri.free();

	LspPosition pos = { .line = 1, .character = 5 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	bool found_const = false;
	bool found_constdef = false;
	bool found_constset = false;
	foreach (item : items)
	{
		if (item.label == "const") found_const = true;
		if (item.label == "constdef") found_constdef = true;
		if (item.label == "constset") found_constset = true;
	}

	assert(found_const);
	assert(found_constdef);
	assert(found_constset);
}

fn void test_type_position_excludes_functions_and_variables() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;

struct MyConfig { int id; }
fn void run_engine() {}
int global_counter = 0;

fn void main() {
    int local_var = 10;
    const 
}
`;

	proj.workspace.process_file("/virtual/type_filter.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/type_filter.c3");
	defer doc_uri.free();

	// Line 8: `    const ` (char 10)
	LspPosition pos = { .line = 8, .character = 10 };
	CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;

	bool found_my_config = false;
	bool found_int = false;
	bool found_run_engine = false;
	bool found_global_counter = false;
	bool found_local_var = false;

	foreach (item : items)
	{
		if (item.label == "MyConfig") found_my_config = true;
		if (item.label == "int") found_int = true;
		if (item.label == "run_engine") found_run_engine = true;
		if (item.label == "global_counter") found_global_counter = true;
		if (item.label == "local_var") found_local_var = true;
	}

	assert(found_my_config);
	assert(found_int);
	assert(!found_run_engine);
	assert(!found_global_counter);
	assert(!found_local_var);
}

fn void test_type_declaration_name_suppresses_completion() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = "module app;\nconstset \nstruct ";
	proj.workspace.process_file("/virtual/type_name_comp.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/type_name_comp.c3");
	defer doc_uri.free();

	// Line 1, col 9: after `constset `
	LspPosition pos1 = { .line = 1, .character = 9 };
	CompletionItem[] items1 = completion::resolve(&proj, doc_uri, pos1)!!;
	test::eq(items1.len, 0);

	// Line 2, col 7: after `struct `
	LspPosition pos2 = { .line = 2, .character = 7 };
	CompletionItem[] items2 = completion::resolve(&proj, doc_uri, pos2)!!;
	test::eq(items2.len, 0);
}

fn void test_constset_backing_type_completion() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = `module app;
fn void helper_func() {}
int global_val = 0;
struct CustomType { int x; }

constset KeyCode : 
constset Flags : inline 
`;
	proj.workspace.process_file("/virtual/constset_type.c3", source);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/constset_type.c3");
	defer doc_uri.free();

	// Line 5, col 19: after `constset KeyCode : `
	LspPosition pos1 = { .line = 5, .character = 19 };
	CompletionItem[] items1 = completion::resolve(&proj, doc_uri, pos1)!!;

	bool found_inline1 = false;
	bool found_uint1 = false;
	bool found_custom_type1 = false;
	bool found_helper_func1 = false;
	bool found_global_val1 = false;

	foreach (item : items1)
	{
		if (item.label == "inline") found_inline1 = true;
		if (item.label == "uint") found_uint1 = true;
		if (item.label == "CustomType") found_custom_type1 = true;
		if (item.label == "helper_func") found_helper_func1 = true;
		if (item.label == "global_val") found_global_val1 = true;
	}

	assert(found_inline1);
	assert(found_uint1);
	assert(found_custom_type1);
	assert(!found_helper_func1);
	assert(!found_global_val1);

	// Line 6, col 24: after `constset Flags : inline `
	LspPosition pos2 = { .line = 6, .character = 24 };
	CompletionItem[] items2 = completion::resolve(&proj, doc_uri, pos2)!!;

	bool found_uint2 = false;
	bool found_custom_type2 = false;
	bool found_helper_func2 = false;

	foreach (item : items2)
	{
		if (item.label == "uint") found_uint2 = true;
		if (item.label == "CustomType") found_custom_type2 = true;
		if (item.label == "helper_func") found_helper_func2 = true;
	}

	assert(found_uint2);
	assert(found_custom_type2);
	assert(!found_helper_func2);
}
fn void test_visible_module_names_in_expressions() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/mathx.c3", "module lib::mathx;\nstruct Vec { int x; }\nfn int twice(int x) => x * 2;\n");
	proj.workspace.process_file("/virtual/other.c3", "module lib::other;\nfn int once(int x) => x;\n");
	String src = "module app;\nimport lib::mathx;\nfn int f()\n{\n\tmathx::Vec v;\n\treturn mathx::twice(1);\n}\n";
	proj.workspace.process_file("/virtual/app.c3", src);
	Uri u = uri::from_file_path(tmem, "/virtual/app.c3");

	// `\tmat|hx::Vec` and `return mat|hx::twice`: imported, offered by its last segment.
	LspPosition[2] positions = { { 4, 4 }, { 5, 11 } };
	foreach (i, pos : positions)
	{
		bool found_mathx, found_other;
		foreach (item : completion::resolve(&proj, u, pos)!!)
		{
			if (item.label == "mathx") found_mathx = item.kind == MODULE;
			if (item.label == "other") found_other = true;
		}
		assert(found_mathx, "position %d", i);
		// Not imported.
		assert(!found_other, "position %d", i);
	}

	// `lib::|`: the next segment of a visible module.
	proj.workspace.process_file("/virtual/app.c3", "module app;\nimport lib::mathx;\nfn int f() => lib::mathx::twice(1);\n");
	bool found_sub;
	foreach (item : completion::resolve(&proj, u, { 2, 19 })!!)
	{
		if (item.label == "mathx") found_sub = item.kind == MODULE;
		assert(item.label != "other", "lib::other is not imported");
	}
	assert(found_sub);
}

fn void test_ct_switch_case_completion() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	String src = "module t;\nenum Mode { FAST, SLOW, SAFE }\nmacro pick(Mode $m)\n{\n\t$switch $m:\n\t\t$case FAST: return 1;\n\t\t$case \n\t$endswitch\n}\n";
	proj.workspace.process_file("/virtual/ct_switch.c3", src);
	Uri u = uri::from_file_path(tmem, "/virtual/ct_switch.c3");
	bool fast, slow, safe;
	foreach (item : completion::resolve(&proj, u, { 6, 8 })!!)
	{
		if (item.label == "FAST") fast = true;
		if (item.label == "SLOW") slow = true;
		if (item.label == "SAFE") safe = true;
	}
	assert(slow && safe, "slow=%s safe=%s", slow, safe);
	assert(!fast, "FAST is already handled");
}

const String MEMBER_SRC = `module t;
interface Alloc { fn void* acquire(sz n); }
struct Arena (Alloc) { int used; }
fn void* Arena.acquire(&self, sz n) @dynamic => null;
struct Iter { int count; int pos; }
fn int Iter.next(&self) => self.pos;
typedef KeyIter = Iter;
Arena arena;
Alloc current = &arena;
alias cur @builtin = current;
fn void f(KeyIter k, typeid t)
{
	k.count = 2;
	cur.acquire(1);
	bool b = t.kind == STRUCT;
}
`;

fn void test_member_completion_through_typedef_alias_and_typeid() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/members.c3", MEMBER_SRC);
	Uri u = uri::from_file_path(tmem, "/virtual/members.c3");

	// `k.|count`: fields of the struct a typedef wraps; its methods need `inline`.
	// `cur.|acquire`: an alias of a variable has the variable's type.
	// `t.|kind`: properties of a typeid value.
	LspPosition[3] positions = { { 12, 3 }, { 13, 5 }, { 14, 12 } };
	String[3] wanted = { "count", "acquire", "kind" };
	foreach (i, pos : positions)
	{
		bool found;
		foreach (item : completion::resolve(&proj, u, pos)!!)
		{
			if (item.label == wanted[i]) found = true;
			assert(i != 0 || item.label != "next", "methods of Iter are not methods of KeyIter");
		}
		assert(found, "%s", wanted[i]);
		String h = hover::hover(&proj, u, pos)!!;
		assert(h.contains(wanted[i]), "hover %s: %s", wanted[i], h);
	}
}

fn void test_assignment_ranks_expected_type_without_hiding_others() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	String src = "module t;\nstruct Box { int[4] st; }\nfn int count(Box* b) => b.st[0];\nfn void f(Box* self, int n)\n{\n\tint x = \n}\n";
	proj.workspace.process_file("/virtual/rank.c3", src);
	Uri u = uri::from_file_path(tmem, "/virtual/rank.c3");
	String self_sort, n_sort;
	bool has_count;
	foreach (item : completion::resolve(&proj, u, { 5, 9 })!!)
	{
		if (item.label == "self") self_sort = item.sortText;
		if (item.label == "n") n_sort = item.sortText;
		if (item.label == "count") has_count = true;
	}
	// `self.st[0]` and `count(self)` reach an int from other types.
	assert(self_sort.len > 0 && has_count, "self=%s count=%s", self_sort, has_count);
	assert(n_sort.len > 0 && n_sort.compare_to(self_sort) < 0, "n=%s self=%s", n_sort, self_sort);
}

fn void test_completion_after_slice_colon_cast_and_case_label() @test
{
	String[*] srcs = {
		// `[a:b]` slices; a single `:` is not a half-typed `::` after a variable.
		"module t;\nfn void f(char[] buffer, sz read, sz len)\n{\n\tchar[] x = buffer[read:len|];\n}\n",
		"module t;\nfn void f(sz capacity, double load_factor)\n{\n\tint t = (int)(capacity| * load_factor);\n}\n",
		"module t;\nfn void f(int n, int k3)\n{\n\tswitch (n)\n\t{\n\t\tcase 11: k3| ^= 1;\n\t\tdefault: break;\n\t}\n}\n",
	};
	String[*] wanted = { "len", "capacity", "k3" };
	foreach (i, src : srcs)
	{
		List{String} labels = bitstruct_hover_completion_test::labels_at(src);
		assert(labels.contains(wanted[i]), "%s: %s", wanted[i], labels);
	}
}

fn void test_completion_and_hover_in_contracts() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	String src = "module t;\n<*\n Scales.\n @require [a] a > 0 : \"a must be positive\"\n @require b.len > 0\n*>\nfn int scale(int a, int[] b) => a * b[0];\n";
	proj.workspace.process_file("/virtual/contract.c3", src);
	Uri u = uri::from_file_path(tmem, "/virtual/contract.c3");

	// Prose is a comment: nothing to complete.
	assert(completion::resolve(&proj, u, { 2, 4 })!!.len == 0);

	// `@require [a] |a > 0` offers the parameters, `b.|len` the slice's properties.
	bool has_a, has_b, has_len;
	foreach (item : completion::resolve(&proj, u, { 3, 14 })!!)
	{
		if (item.label == "a") has_a = true;
		if (item.label == "b") has_b = true;
	}
	foreach (item : completion::resolve(&proj, u, { 4, 12 })!!) if (item.label == "len") has_len = true;
	assert(has_a && has_b && has_len, "a=%s b=%s len=%s", has_a, has_b, has_len);

	// The pinpointed parameter `[|a]`.
	String h = hover::hover(&proj, u, { 3, 12 })!!;
	assert(h.contains("int a"), "hover: %s", h);
	LspLocation[] locs = definition::goto_definition(&proj, u, { 3, 12 })!!;
	assert(locs.len == 1 && locs[0].range.start.line == 6, "%s", locs);
}

fn void test_generic_parameters_are_offered() @test
{
	String[*] srcs = {
		// A generic struct's field, a method of it, a function's own and a module's parameters.
		"module t;\nstruct Box <Type>\n{\n\tTyp| value;\n}\n",
		"module t;\nstruct Box <Type>\n{\n\tType value;\n}\nmacro Typ| Box.get(&self) => self.value;\n",
		"module t;\nfn Ele| first(Elem[] list) <Elem> => list[0];\n",
		"module t <Item>;\nfn Ite| ident(Item i) => i;\n",
	};
	String[*] wanted = { "Type", "Type", "Elem", "Item" };
	foreach (i, src : srcs)
	{
		List{String} labels = bitstruct_hover_completion_test::labels_at(src);
		assert(labels.contains(wanted[i]), "%d %s: %s", i, wanted[i], labels);
	}
}

fn void test_type_properties_of_compile_time_and_generic_types() @test
{
	// `$Type` and a generic parameter stand for any type, so any property fits.
	String[*] srcs = {
		"module t;\nmacro sz f($Type)\n{\n\treturn $Type::si|;\n}\n",
		"module t;\nstruct Box <Type> { Type v; }\nfn sz Box.al(&self) => Type::al|;\n",
	};
	String[*] wanted = { "size", "alignment" };
	foreach (i, src : srcs)
	{
		List{String} labels = bitstruct_hover_completion_test::labels_at(src);
		assert(labels.contains(wanted[i]), "%s: %s", wanted[i], labels);
	}

	// `$Type::kind` is a TypeKind whatever `$Type` is.
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/types.c3", "module std::core::types;\nenum TypeKind { STRUCT, ENUM }\n");
	String src = "module t;\nmacro sz f($Type)\n{\n\t$switch $Type::kind:\n\t\t$case \n\t$endswitch\n}\n";
	proj.workspace.process_file("/virtual/ct_kind.c3", src);
	bool found;
	foreach (item : completion::resolve(&proj, uri::from_file_path(tmem, "/virtual/ct_kind.c3"), { 4, 8 })!!)
	{
		if (item.label == "STRUCT") found = true;
	}
	assert(found);
}

fn void test_macros_after_cast_and_statement_head() @test
{
	// After a cast, `if (x)` or an operator an expression or a statement follows, not an attribute.
	String[*] srcs = {
		"module t;\nmacro int @twice(#x) => #x * 2;\nfn float f(int x)\n{\n\treturn (float)@twi|(x);\n}\n",
		"module t;\nmacro void @scope(;@body) { @body(); }\nfn void f(bool dd)\n{\n\tif (dd) @sco|() {};\n}\n",
		"module t;\nmacro bool @good(#x) => true;\nfn void f()\n{\n\tint? v = 1;\n\tbool r = !@goo|(v);\n}\n",
		"module t;\nmacro bool @good(#x) => true;\nfn bool f()\n{\n\tint? v = 1;\n\treturn !@goo|(v);\n}\n",
	};
	String[*] wanted = { "@twice", "@scope", "@good", "@good" };
	foreach (i, src : srcs)
	{
		List{String} labels = bitstruct_hover_completion_test::labels_at(src);
		assert(labels.contains(wanted[i]), "%s: %s", wanted[i], labels);
	}
}

fn void test_macros_where_an_expression_follows() @test
{
	String[*] srcs = {
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nconst bool X @private = @|good(1);\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\tswitch (@|good(1))\n\t{\n\t\tdefault: break;\n\t}\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void g(bool x = @|good(1)) {}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void? g()\n{\n\tdefer catch @|act();\n\treturn;\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nalias @mine = @|good;\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f(int x)\n{\n\tswitch (x)\n\t{\n\t\tcase 1: nextcase @|good(1) ? 1 : 3;\n\t\tcase 3: break;\n\t\tdefault: break;\n\t}\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\tbool x @align(4) = @|good(1);\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\t$if @|good(1):\n\t$endif\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\n<*\n @require @|good(x)\n*>\nfn void f(int x) {}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\tint x @align(@|good(1) ? 8 : 4);\n\tx = 1;\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn bool f()\n{\n\treturn @|good(1);\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\tint? v = 1;\n\tbool b = @ok(v) && @|good(v);\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\tassert(@|good(1));\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\n$assert @|good(1);\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f(int x)\n{\n\tswitch (x)\n\t{\n\t\tcase 1: @|act();\n\t\tdefault: break;\n\t}\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f(bool c)\n{\n\tbool b = c ? @good(1) : @|good(2);\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nstruct Foo <Type> { Type a; }\nfn void f()\n{\n\tFoo{bool} x = { @|good(1) };\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nalias Cb = fn bool();\nfn void f()\n{\n\tCb c = fn bool() => @|good(1);\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void g(int a, bool b) {}\nfn void f()\n{\n\tg(1, @|good(1));\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\tbool[2] a = { @|good(1), true };\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\tif (@|good(1)) return;\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\twhile (@|good(1)) break;\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\tint y = 1;\n\t@|act();\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\tint y = 1; @|act();\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\tdefer @|act();\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\t{ @|act(); }\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f(bool c)\n{\n\tif (c) @|act();\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn int f()\n{\n\treturn (int)@|good(1);\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\tint[2] a;\n\ta[@|good(1) ? 1 : 0] = 1;\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\t@act()\n\t\t;\n\t@|act();\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nstruct Foo <Type> { Type a; }\nfn void f()\n{\n\tFoo{bool} x = { true };\n\tx.a = @|good(1);\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nstruct Foo <Type> { Type a; }\nfn void f()\n{\n\tFoo{bool} x;\n\tx = { @|good(1) };\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void g(int a, bool x = @|good(1)) {}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\tif (true && @|good(1)) return;\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn bool f() => @|good(1);\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\t$switch 1:\n\t\t$case 1: @|act();\n\t$endswitch\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\n<*\n @ensure @|good(return)\n*>\nfn int f() => 1;\n",
	};
	foreach (src : srcs)
	{
		List{String} labels = bitstruct_hover_completion_test::labels_at(src);
		assert(labels.contains("@good"), "%s: %s", src, labels);
		assert(!labels.contains("@deprecated") && !labels.contains("@jump"), "%s: %s", src, labels);
	}
}

fn void test_attributes_for_their_target() @test
{
	String[*] srcs = {
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\tint x @|noinit;\n\tx = 1;\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nint x @|private;\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nstruct Sx\n{\n\tint a @|align(8);\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f() @|inline {}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n\t@|inline\n{\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nstruct Sx @|packed\n{\n\tint a;\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nstruct Foo <Type> @|packed { Type a; }\n",
		"module t;\nimport std::io @|public;\nmacro bool @good(#x) => true;\nmacro void @act() {}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nenum Ex\n{\n\tA @|deprecated,\n\tB\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn int g() => 1;\nfn void f()\n{\n\tg() @|pure;\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nconst X @|private = 1;\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nalias Cb @|private = fn void();\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfaultdef OOPS @|private;\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nbitstruct Bx : int @|overlap\n{\n\tbool a : 0;\n\tbool b : 0;\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\ninterface Ix\n{\n\tfn void m() @|optional;\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nstruct Sx { int a; }\nfn void Sx.m(&self) @|inline {}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nstruct Foo <Type> { Type a; }\nfn void Foo.m(&self) @|inline {}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nmacro m() @|builtin {}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\tint x @align(8) @|noinit;\n\tx = 1;\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\tstatic int x @|align(8);\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\ttlocal int x @|align(8);\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nstruct Foo <Type> { Type a; }\nfn void f()\n{\n\tFoo{int} x @|noinit;\n\tx.a = 1;\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nalias Cb = fn void();\nfn void f()\n{\n\tCb c = fn void() @|inline {};\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f(int x @|unused) {}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\ntypedef Id @|constinit = int;\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nattrdef @Hot = @|inline;\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f(int x)\n{\n\tswitch (x) @|jump\n\t{\n\t\tdefault: break;\n\t}\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nextern fn void g() @|cname(\"gg\");\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f() @deprecated(\"x\") @|inline {}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nmacro int @m() => 1;\nfn void f()\n{\n\t@m() @|pure;\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn int g() => 1;\nfn void f()\n{\n\tint x = g() @|pure;\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nenum Ex : (String s) @|deprecated\n{\n\tA { \"x\" }\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nenum Ex : int @|deprecated\n{\n\tA\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nconst int X @|private = 1;\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nstruct Sx { int a; }\nint x @|private;\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nenum Ex { A, B }\nint x @|private;\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nstruct Foo <Type> { Type a; }\nfn Foo{int} g() @|inline => {};\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nstruct Sx\n\t@|packed\n{\n\tint a;\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f(int v)\n{\n\tswitch (v)\n\t{\n\t\tcase 1: int x @|noinit; x = 1;\n\t\tdefault: break;\n\t}\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nstruct Sx\n{\n\tint a;\n\tint b @|align(8);\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f(int a, int* b @|noalias) {}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nalias Cb = fn void(int);\nfn void f()\n{\n\tCb c = fn void(int x @|unused) {};\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nenum Ex : (String s)\n{\n\tA { \"x\" },\n\tB @|deprecated { \"y\" }\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\ninterface Ix { fn void m(); }\nstruct Sx (Ix) @|packed { int a; }\nfn void Sx.m(&self) @dynamic {}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfaultdef OOPS, BAD @|private;\n",
		"module t @|private;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\tint* p @|noinit;\n\tp = null;\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\tint? p @|noinit;\n\tp = 1;\n}\n",
		"module t;\nimport std::io;\nmacro bool @good(#x) => true;\nmacro void @act() {}\nfn void f()\n{\n\tint[2] p @|noinit;\n\tp[0] = 1;\n}\n",
	};
	String[*] wanted = { "noinit", "private", "align", "inline", "inline", "packed", "packed", "public", "deprecated", "pure", "private", "private", "private", "overlap", "optional", "inline", "inline", "builtin", "noinit", "align", "align", "noinit", "inline", "unused", "constinit", "inline", "jump", "cname", "inline", "pure", "pure", "deprecated", "deprecated", "private", "private", "private", "inline", "packed", "noinit", "align", "noalias", "unused", "deprecated", "packed", "private", "private", "noinit", "noinit", "noinit" };
	foreach (i, src : srcs)
	{
		List{String} labels = bitstruct_hover_completion_test::labels_at(src);
		assert(labels.contains(string::tformat("@%s", wanted[i])), "%s: %s", src, labels);
		assert(!labels.contains("@good"), "%s: %s", src, labels);
	}
	// `@inline` is not a parameter attribute.
	assert(!bitstruct_hover_completion_test::labels_at(srcs[23]).contains("@inline"));
}

fn void test_no_attributes_c3c_rejects_there() @test
{
	String[*] srcs = {
		"module t;\nfn void f() @|inline {}\n",
		"module t;\nstruct Sx @|packed { int a; }\n",
		"module t;\nint g @|private;\n",
		"module t;\nstruct Sx { int a @|align(8); }\n",
	};
	String[][*] rejected = {
		{ "@extern", "@obfuscate", "@pure", "@safeinfer" },
		{ "@structlike", "@obfuscate", "@simd" },
		{ "@constinit", "@wasm", "@extern" },
		{ "@noinit" },
	};
	foreach (i, src : srcs)
	{
		List{String} labels = bitstruct_hover_completion_test::labels_at(src);
		assert(labels.len() > 0, "%s", src);
		foreach (name : rejected[i]) assert(!labels.contains(name), "%s offered in %s", name, src);
	}
}

fn void test_attributes_c3c_accepts_there() @test
{
	String[*] srcs = {
		"module t @|private;\n",
		"module t;\nenum Ex { A @|deprecated }\n",
		"module t;\nstruct Sx { int a @|align(8); }\n",
		"module t;\nenum Ex @|private { A }\n",
		"module t;\nstruct Sx @|packed { int a; }\n",
		"module t;\nfn void f() @|inline {}\n",
		"module t;\nint g @|private;\n",
	};
	String[][*] accepted = {
		{ "@benchmark", "@cname", "@export" },
		{ "@feat", "@weak" },
		{ "@nopadding" },
		{ "@tag", "@unused", "@used", "@weak" },
		{ "@weak" },
		{ "@stackprobe", "@stackprotector", "@weaklink" },
		{ "@weaklink" },
	};
	foreach (i, src : srcs)
	{
		List{String} labels = bitstruct_hover_completion_test::labels_at(src);
		foreach (name : accepted[i]) assert(labels.contains(name), "%s missing in %s", name, src);
	}
}

fn void test_if_attribute_only_where_not_deprecated() @test
{
	// c3c deprecates `@if` on top-level declarations that are not generic.
	String[*] offered = {
		"module t;\nfn void f()\n{\n\tint x @|if(true);\n\tx = 1;\n}\n",
		"module t;\nfn void f()\n{\n\tstatic int x @|if(true);\n\tx = 1;\n}\n",
		"module t;\nstruct Sx\n{\n\tint a @|if(true);\n}\n",
		"module t;\nenum Ex\n{\n\tA @|if(true)\n}\n",
		"module t;\ninterface Ix\n{\n\tfn void m() @|if(true);\n}\n",
		"module t;\nstruct Foo <Type> @|if(true)\n{\n\tType a;\n}\nfn void main()\n{\n\tFoo{int} x;\n\tx.a = 1;\n}\n",
		"module t;\nstruct Foo <Type>\n{\n\tType a;\n}\nfn void Foo.m(&self) @|if(true) {}\nfn void main()\n{\n\tFoo{int} x;\n\tx.m();\n}\n",
		"module t;\nfn void main()\n{\n\tg::f{int}();\n}\nmodule t::g <Type>;\nfn void f() @|if(true) {}\n",
		"module t;\nfn void main()\n{\n\tint y = g::v{int};\n}\nmodule t::g <Type>;\nint v @|if(true) = 1;\n",
		"module t;\nfn void main()\n{\n\tg::Bar{int} b;\n\tb.m();\n}\nmodule t::g <Type>;\nstruct Bar\n{\n\tType a;\n}\nmodule t::g;\nfn void Bar.m(&self) @|if(true) {}\n",
	};
	String[*] not_offered = {
		"module t;\nfn void f() @|inline {}\n",
		"module t;\nstruct Sx @|packed\n{\n\tint a;\n}\n",
		"module t;\nint g @|private;\n",
		"module t @|private;\n",
		"module t;\nstruct Sx\n{\n\tint a;\n}\nfn void Sx.m(&self) @|inline {}\n",
		"module t;\nalias Cb = fn void();\nfn void main()\n{\n\tCb c = fn void() @|inline {};\n\tc();\n}\n",
		"module t;\nenum Ex @|private\n{\n\tA\n}\n",
	};
	foreach (src : offered) assert(bitstruct_hover_completion_test::labels_at(src).contains("@if"), "%s", src);
	foreach (src : not_offered)
	{
		List{String} labels = bitstruct_hover_completion_test::labels_at(src);
		assert(labels.len() > 0 && !labels.contains("@if"), "%s: %s", src, labels);
	}
}

fn void test_simd_after_vector_type() @test
{
	String[*] offered = {
		"module t;\nalias Vec4 = int[<4>] @|simd;\n",
		"module t;\nfn void f()\n{\n\tint[<4>] @|simd v;\n\tv[0] = 1;\n}\n",
		"module t;\nstruct Sx\n{\n\tint[<4>] @|simd a;\n}\n",
		"module t;\nfn void f(int[<4>] @|simd v) {}\n",
		"module t;\nconst N = 4;\nalias Vec = int[<N>] @|simd;\n",
		"module t;\nalias Vec = int[<0x8>] @|simd;\n",
		"module t;\nfn int[<4>] @|simd f() => {};\n",
		"module t;\nattrdef @Hot = @inline;\nfn void f() @Hot {}\nalias Vec4 = int[<4>] @|simd;\n",
	};
	// A @simd vector needs a fixed length that is a power of two.
	String[*] not_offered = {
		"module t;\nalias Vec3 = int[<3>] @|;\n",
		"module t;\nfn void f()\n{\n\tint[<*>] @| v = { 1, 2 };\n}\n",
	};
	foreach (src : offered)
	{
		List{String} labels = bitstruct_hover_completion_test::labels_at(src);
		assert(labels.len() == 1 && labels.contains("@simd"), "%s: %s", src, labels);
	}
	foreach (src : not_offered) assert(!bitstruct_hover_completion_test::labels_at(src).contains("@simd"), "%s", src);
}

fn void test_fault_attributes() @test
{
	String[*] srcs = {
		"module t;\nfaultdef OOPS @|obfuscate, BAD;\nfn void main()\n{\n\tfault f = OOPS;\n\tfault g = BAD;\n\t(void)f;\n\t(void)g;\n}\n",
		"module t;\nfaultdef OOPS, BAD @|obfuscate;\nfn void main()\n{\n\tfault f = OOPS;\n\tfault g = BAD;\n\t(void)f;\n\t(void)g;\n}\n",
		"module t;\nexcuse OOPS @|obfuscate, BAD;\nfn void main()\n{\n\tfault f = OOPS;\n\tfault g = BAD;\n\t(void)f;\n\t(void)g;\n}\n",
		"module t;\nexcuse\n{\n\tOOPS @|obfuscate,\n\tBAD\n}\nfn void main()\n{\n\tfault f = OOPS;\n\tfault g = BAD;\n\t(void)f;\n\t(void)g;\n}\n",
	};
	foreach (src : srcs)
	{
		List{String} labels = bitstruct_hover_completion_test::labels_at(src);
		assert(labels.contains("@obfuscate") && labels.contains("@if") && labels.contains("@private"), "%s: %s", src, labels);
		assert(!labels.contains("@align") && !labels.contains("@noinit"), "%s: %s", src, labels);
	}
}

fn void test_contract_tags_for_the_declaration() @test
{
	String[*] srcs = {
		"module t;\n<*\n @|param x : \"the x\"\n*>\nfn int f(int x) => x;\nfn void main()\n{\n\tf(1);\n}\n",
		"module t;\n<*\n @param x : \"the x\"\n @|require x > 0\n*>\nfn int f(int x) => x;\nfn void main()\n{\n\tf(1);\n}\n",
		"module t;\n<* Returns x.\n @|require x > 0\n*>\nfn int f(int x) => x;\nfn void main()\n{\n\tf(1);\n}\n",
		"module t;\ninterface Ix\n{\n\t<*\n\t @|require x > 0\n\t*>\n\tfn int m(int x);\n}\nfn void main()\n{\n\tIx i = null;\n\t(void)i;\n}\n",
		"module t;\n<*\n @|deprecated \"old\"\n*>\nstruct Sx\n{\n\tint a;\n}\nfn void main() @allow_deprecated\n{\n\tSx s;\n\ts.a = 1;\n}\n",
		"module t;\n<*\n @|require $defined((Type){})\n*>\nstruct Sx <Type>\n{\n\tType a;\n}\nfn void main()\n{\n\tSx{int} s;\n\ts.a = 1;\n}\n",
		"module t;\nfn void main()\n{\n\tg::f{int}();\n}\n<*\n @|require $defined((Type){})\n*>\nmodule t::g <Type>;\nfn void f() {}\n",
		"module t;\nstruct Sx\n{\n\t<*\n\t @|deprecated \"old\"\n\t*>\n\tint a;\n}\nfn void main()\n{\n\tSx s;\n\ts.a = 1;\n}\n",
		"module t;\n<*\n @|deprecated \"old\"\n*>\nalias Ax = int;\nfn void main() @allow_deprecated\n{\n\tAx a = 1;\n\t(void)a;\n}\n",
		"module t;\n<*\n @|deprecated \"old\"\n*>\nint g;\nfn void main() @allow_deprecated\n{\n\tg = 1;\n}\n",
	};
	String[*] wanted = {
		"@deprecated @ensure @param @pure @require @return @return?",
		"@deprecated @ensure @param @pure @require @return @return?",
		"@deprecated @ensure @param @pure @require @return @return?",
		"@deprecated @ensure @param @pure @require @return @return?",
		"@deprecated",
		"@deprecated @require",
		"@require",
		"@deprecated @return",
		"@deprecated @return",
		"@deprecated",
	};
	foreach (i, src : srcs)
	{
		List{String} labels = bitstruct_hover_completion_test::labels_at(src);
		sort::quicksort(labels.array_view());
		test::eq(string::tjoin(labels.array_view(), " "), wanted[i]);
	}
}

fn void test_variable_attributes_after_name() @test
{
	String[*] srcs = {
		"module t;\nfn void f()\n{\n\tint x @noi|;\n}\n",
		"module t;\nint x @noi|;\n",
	};
	foreach (src : srcs)
	{
		List{String} labels = bitstruct_hover_completion_test::labels_at(src);
		assert(labels.contains("@noinit"), "%s", labels);
	}
}

fn void untyped_macro_argument_has_the_type_where_it_is_expanded() @test
{
	// c3c types `#init` where the body uses it: as `Opts`, not as the `$Type` passed.
	String source = "module m;\nstruct Opts { int debug_mode; }\nstruct Other { int unrelated; }\nmacro Opts make($Type, #init) @safemacro\n{\n\tOpts o = #init;\n\treturn o;\n}\nmacro set($Type, #init) @safemacro\n{\n\tOpts o;\n\to = #init;\n}\nfn void main()\n{\n\tOpts x = make(Other, { . });\n\tset(Other, { . });\n}\n";
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/init.c3", source);
	Uri u = uri::from_file_path(tmem, "/virtual/init.c3");
	foreach (pos : (LspPosition[2]){ { 15, 25 }, { 16, 15 } })
	{
		bool expected;
		foreach (item : completion::resolve(&proj, u, pos)!!)
		{
			assert(item.label != "unrelated", "%d: field of $Type offered", pos.line);
			if (item.label == "debug_mode") expected = true;
		}
		assert(expected, "%d: debug_mode missing", pos.line);
	}
}

fn void test_import_attribute_completion_excludes_private()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	proj.workspace.process_file("/virtual/imp_attr.c3", "module app;\nimport std::io @\n");
	Uri doc_uri = uri::from_file_path(mem, "/virtual/imp_attr.c3");
	defer doc_uri.free();

	CompletionItem[] items = completion::resolve(&proj, doc_uri, { .line = 1, .character = 16 })!!;
	bool has_public;
	bool has_norecurse;
	foreach (item : items)
	{
		assert(!item.label.ends_with("private"), "%s", item.label);
		if (item.label.ends_with("public")) has_public = true;
		if (item.label.ends_with("norecurse")) has_norecurse = true;
	}
	assert(has_public && has_norecurse);
}

fn void test_feature_lists_complete_feature_names()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = "module t;\n<* Mine *>\n$featdef MY_FEAT;\nconst MY_CONST = 1;\nfn void my_fn() {}\nfn void f() @feat(MY_) {}\nfn void main() { $if $feat(!LIN): $endif }\n$featdef DER = MY_;\n";
	Uri doc_uri = uri::from_file_path(mem, "/virtual/feat_comp.c3");
	defer doc_uri.free();
	proj.workspace.process_file("/virtual/feat_comp.c3", source);

	LspPosition[] positions = { { 5, 21 }, { 6, 31 }, { 7, 18 } };
	String[] wanted = { "MY_FEAT", "LINUX", "MY_FEAT" };
	foreach (i, pos : positions)
	{
		CompletionItem[] items = completion::resolve(&proj, doc_uri, pos)!!;
		bool found;
		foreach (item : items)
		{
			assert(item.label != "MY_CONST" && item.label != "my_fn" && item.label != "main", "%s offered at %d", item.label, i);
			found = found || item.label == wanted[i];
		}
		assert(found, "%s missing at %d", wanted[i], i);
	}
}
