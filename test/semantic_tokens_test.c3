module lsp::semantic_tokens_test @test;

import lsp::core;
import lsp::analysis::semantic_tokens;
import lsp;
import uri;
import std::io;
import analyzer::core::constants;

fn void test_semantic_tokens_generation()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = "module my_tokens;\nconst int MAX_COUNT = 100;\nfn void process_item(int id) {\n  int val = id * 2;\n}\n";
	Uri doc_uri = uri::from_file_path(mem, "/virtual/tokens.c3");
	defer doc_uri.free();

	proj.workspace.process_file("/virtual/tokens.c3", source);

	SemanticTokensResult res = semantic_tokens::compute_semantic_tokens(&proj, doc_uri)!!;
	assert(res.data.len > 0);
	assert(res.data.len % 5 == 0);
}

fn void test_semantic_tokens_delta_invariants()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = "module delta_test;\nstruct Foo {\n  int a;\n  float b;\n}\nfn void foo() {}\n";
	Uri doc_uri = uri::from_file_path(mem, "/virtual/delta.c3");
	defer doc_uri.free();

	proj.workspace.process_file("/virtual/delta.c3", source);

	SemanticTokensResult res = semantic_tokens::compute_semantic_tokens(&proj, doc_uri)!!;
	assert(res.data.len >= 15);

	for (sz i = 0; i < res.data.len; i += 5)
	{
		uint len = res.data[i + 2];
		uint token_type = res.data[i + 3];

		assert(len > 0);
		assert(token_type < SemanticTokenType::values.len);
	}
}

fn void test_semantic_tokens_operators_and_comments()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = "// Line comment\nfn int calc() {\n  return 10 + 20 * 3;\n}\n";
	Uri doc_uri = uri::from_file_path(mem, "/virtual/ops.c3");
	defer doc_uri.free();

	proj.workspace.process_file("/virtual/ops.c3", source);

	SemanticTokensResult res = semantic_tokens::compute_semantic_tokens(&proj, doc_uri)!!;
	assert(res.data.len > 0);

	bool found_op = false;
	bool found_num = false;
	for (sz i = 0; i < res.data.len; i += 5)
	{
		if (res.data[i + 3] == SemanticTokenType.OPERATOR.ordinal) found_op = true;
		if (res.data[i + 3] == SemanticTokenType.NUMBER.ordinal) found_num = true;
	}
	assert(found_op);
	assert(found_num);
}

fn void test_semantic_tokens_readonly_modifier_on_constants()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = "module app;\nconst int BUFFER_CAP = 1024;\n";
	Uri doc_uri = uri::from_file_path(mem, "/virtual/const_token.c3");
	defer doc_uri.free();

	proj.workspace.process_file("/virtual/const_token.c3", source);

	SemanticTokensResult res = semantic_tokens::compute_semantic_tokens(&proj, doc_uri)!!;
	assert(res.data.len > 0);

	bool found_readonly_const = false;
	for (sz i = 0; i < res.data.len; i += 5)
	{
		uint token_type = res.data[i + 3];
		uint token_mods = res.data[i + 4];

		if (token_type == SemanticTokenType.ENUM_MEMBER.ordinal && (token_mods & (1 << SemanticTokenModifier.READONLY.ordinal)) != 0)
		{
			found_readonly_const = true;
		}
	}
	assert(found_readonly_const);
}

fn void test_semantic_tokens_base_types_and_numbers()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	DString src = dstring::temp();
	src.append("module t;\nfn void main()\n{\n");
	foreach (i, p : PrimitiveType::values)
	{
		if (p.name != "void" && p.name != "untypedlist") src.appendf("\t%s v%d;\n", p.name, i);
	}
	src.append("\t$assert $Typeof({ 1, 2 }) == untypedlist;\n");
	src.append("\tint a = 10;\n\tint b = 0x1F;\n\tint c = 0o17;\n\tint d = 0b101;\n\tdouble e = 1.5;\n\tdouble g = 0x1.8p1;\n}\n");
	String source = src.str_view();
	Uri doc_uri = uri::from_file_path(tmem, "/virtual/base_types.c3");
	proj.workspace.process_file("/virtual/base_types.c3", source);

	SemanticTokensResult res = semantic_tokens::compute_semantic_tokens(&proj, doc_uri)!!;
	String[] lines = source.tsplit("\n");
	uint line = 0;
	uint col = 0;
	int types = 0;
	int numbers = 0;
	bool untyped_list_seen;
	for (usz k = 0; k < res.data.len; k += 5)
	{
		if (res.data[k] != 0) col = 0;
		line += res.data[k];
		col += res.data[k + 1];
		String text = lines[line][col : res.data[k + 2]];
		uint kind = res.data[k + 3];
		if (text == "fn") assert(kind == SemanticTokenType.KEYWORD.ordinal, "fn: %d", kind);
		if (text == "untypedlist")
		{
			assert(kind == SemanticTokenType.TYPE.ordinal, "untypedlist: %d", kind);
			untyped_list_seen = true;
		}
		if (text[0].is_digit())
		{
			assert(kind == SemanticTokenType.NUMBER.ordinal, "%s: %d", text, kind);
			numbers++;
		}
		foreach (p : PrimitiveType::values)
		{
			if (text == p.name)
			{
				assert(kind == SemanticTokenType.TYPE.ordinal, "%s: %d", text, kind);
				types++;
			}
		}
	}
	assert(untyped_list_seen);
	assert(numbers == 8, "%d numbers", numbers);
	assert(types == PrimitiveType::values.len + 6, "%d types", types);
}

fn void test_semantic_tokens_builtin_is_one_token()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = "module b;\nfn void f()\n{\n\tint x;\n\t$$volatile_load(&x);\n\tString s = $$FILE;\n}\n";
	Uri doc_uri = uri::from_file_path(mem, "/virtual/builtin.c3");
	defer doc_uri.free();

	proj.workspace.process_file("/virtual/builtin.c3", source);

	SemanticTokensResult res = semantic_tokens::compute_semantic_tokens(&proj, doc_uri)!!;

	uint line;
	uint col;
	int found;
	for (sz i = 0; i < res.data.len; i += 5)
	{
		line += res.data[i];
		col = res.data[i] == 0 ? col + res.data[i + 1] : res.data[i + 1];
		if (line == 4 && col == 1)
		{
			test::eq(res.data[i + 2], 15u);
			test::eq(res.data[i + 3], SemanticTokenType.FUNCTION.ordinal);
			assert(res.data[i + 4] & (1 << SemanticTokenModifier.DEFAULT_LIBRARY.ordinal));
			found++;
		}
		if (line == 5 && col == 12)
		{
			test::eq(res.data[i + 2], 6u);
			test::eq(res.data[i + 3], SemanticTokenType.ENUM_MEMBER.ordinal);
			assert(res.data[i + 4] & (1 << SemanticTokenModifier.DEFAULT_LIBRARY.ordinal));
			found++;
		}
		assert(!(line == 4 && col == 3) && !(line == 5 && col == 14));
	}
	test::eq(found, 2);
}

fn void test_semantic_tokens_legend_order()
{
	String[] types = { "namespace", "type", "class", "enum", "interface", "struct", "typeParameter", "parameter", "variable", "property", "enumMember", "event", "function", "method", "macro", "keyword", "modifier", "comment", "string", "number", "operator", "regexp" };
	String[] modifiers = { "declaration", "definition", "readonly", "static", "deprecated", "abstract", "async", "modification", "documentation", "defaultLibrary" };
	test::eq(semantic_tokens::get_token_types().len, types.len);
	foreach (i, t : types) test::eq(semantic_tokens::get_token_types()[i], t);
	test::eq(semantic_tokens::get_token_modifiers().len, modifiers.len);
	foreach (i, m : modifiers) test::eq(semantic_tokens::get_token_modifiers()[i], m);
}

fn void test_semantic_tokens_module_names_are_namespaces()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();

	String source = "module app;\nimport std::io, std::math @norecurse;\nfn void main()\n{\n\tio::printn(\"x\");\n\tstd::io::File* f;\n\tint x = std::math::abs(-1);\n}\n";
	Uri doc_uri = uri::from_file_path(mem, "/virtual/namespaces.c3");
	defer doc_uri.free();
	proj.workspace.process_file("/virtual/namespaces.c3", source);

	SemanticTokensResult res = semantic_tokens::compute_semantic_tokens(&proj, doc_uri)!!;
	String[] lines = source.tsplit("\n");
	String[] namespaces = { "app", "std", "io", "math" };
	uint line;
	uint col;
	int found;
	for (sz i = 0; i < res.data.len; i += 5)
	{
		line += res.data[i];
		col = res.data[i] == 0 ? col + res.data[i + 1] : res.data[i + 1];
		String text = lines[line][col : res.data[i + 2]];
		bool is_namespace = res.data[i + 3] == SemanticTokenType.NAMESPACE.ordinal;
		bool should_be;
		foreach (n : namespaces) if (text == n) should_be = true;
		assert(is_namespace == should_be, "%s at %d:%d", text, line, col);
		if (is_namespace) found++;
	}
	test::eq(found, 10);
}

// `🤣️` is 7 bytes but 3 UTF-16 units; LSP columns and lengths count UTF-16 units.
const String EMOJI_SOURCE = "module mytmp;\nfn void main()\n{\n\tString name = \"Stefanos\";\n\tio::printfn(\"%s🤣️ \", name);\n}\n";

fn void semantic_tokens_count_utf16_units()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/emoji_tokens.c3", EMOJI_SOURCE);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/emoji_tokens.c3");
	defer doc_uri.free();

	uint[] data = semantic_tokens::compute_semantic_tokens(&proj, doc_uri)!!.data;
	uint line;
	uint col;
	uint string_len;
	uint name_col;
	for (sz i = 0; i < data.len; i += 5)
	{
		line += data[i];
		col = data[i] == 0 ? col + data[i + 1] : data[i + 1];
		if (line != 4) continue;
		if (col == 13) string_len = data[i + 2];
		if (data[i + 3] == SemanticTokenType.VARIABLE.ordinal) name_col = col;
	}
	test::eq(string_len, (uint)8);
	test::eq(name_col, (uint)23);
}

fn void hover_after_emoji_uses_utf16_columns()
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/emoji_hover.c3", EMOJI_SOURCE);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/emoji_hover.c3");
	defer doc_uri.free();

	String text = hover::hover(&proj, doc_uri, { .line = 4, .character = 24 })!!;
	assert(text.contains("String name"), "%s", text);
}

const String MULTILINE_COMMENTS_SOURCE = "module m;\n<*\n first line\r\n second line\n*>\nfn void f() {}\n";

macro String comment_tokens(bool multiline_tokens)
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/multiline_comments.c3", MULTILINE_COMMENTS_SOURCE);
	Uri doc_uri = uri::from_file_path(mem, "/virtual/multiline_comments.c3");
	defer doc_uri.free();

	uint[] data = semantic_tokens::compute_semantic_tokens(&proj, doc_uri, multiline_tokens)!!.data;
	DString out = dstring::temp();
	uint line;
	uint col;
	for (sz i = 0; i < data.len; i += 5)
	{
		line += data[i];
		col = data[i] == 0 ? col + data[i + 1] : data[i + 1];
		if (data[i + 3] == SemanticTokenType.COMMENT.ordinal) out.appendf("%d:%d:%d ", line, col, data[i + 2]);
	}
	return out.str_view();
}

fn void semantic_tokens_split_multiline_comments()
{
	test::eq(comment_tokens(false), "1:0:2 2:1:10 3:0:12 4:0:2 ");
}

fn void semantic_tokens_keep_multiline_comments_when_supported()
{
	test::eq(comment_tokens(true), "1:0:2 2:1:25 4:0:2 ");
}
