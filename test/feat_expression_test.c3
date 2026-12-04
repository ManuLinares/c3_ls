module lsp::feat_expression_test;
import lsp, analyzer::core, analyzer::sema::query;

<*
 Whether the function `name` declared in `source` is compiled with `features`.
*>
macro bool enabled(String source, String name, String[] features)
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/feat.c3", source);
	SourceFile* sf = proj.workspace.get_source_file_by_path("/virtual/feat.c3")!!;
	foreach (stmt : sf.ast.statements)
	{
		if (stmt && stmt.kind == FN_DECL && stmt.as(FnDecl).name.is(name)) return query::feat_enabled_with(proj.workspace.ctx, features, null, stmt);
	}
	unreachable("no function %s", name);
}

const String[2] LINUX = { "LINUX", "POSIX" };

fn void feature_operators_c3c_accepts() @test
{
	assert(enabled("module m;\nfn void f() @feat(LINUX & POSIX) {}\n", "f", &LINUX));
	assert(enabled("module m;\nfn void f() @feat(WIN32 | LINUX) {}\n", "f", &LINUX));
	assert(enabled("module m;\nfn void f() @feat(WIN32, LINUX) {}\n", "f", &LINUX));
	assert(enabled("module m;\nfn void f() @feat(!WIN32 & (LINUX)) {}\n", "f", &LINUX));

}

fn void expressions_c3c_rejects_never_hold() @test
{
	assert(!enabled("module m;\nfn void f() @feat(LINUX && POSIX) {}\n", "f", &LINUX), "&&");
	assert(!enabled("module m;\nfn void f() @feat(WIN32 || LINUX) {}\n", "f", &LINUX), "||");
	assert(!enabled("module m;\nfn void f() @feat(!(LINUX ^ WIN32)) {}\n", "f", &LINUX), "^");
	assert(!enabled("module m;\nfn void f() @feat(!linux) {}\n", "f", &LINUX), "lowercase name");
	assert(!enabled("module m;\nfn void f() @feat(~WIN32) {}\n", "f", &LINUX), "only '!' negates");
	assert(!enabled("module m;\nfn void f() @feat(LINUX | -WIN32) {}\n", "f", &LINUX), "an invalid part fails the list");
}

const String FEATDEFS = "module m;\n$featdef ON default true;\n$featdef OFF default false;\n$featdef PLAIN;\n$featdef BOTH = ON & !OFF & !PLAIN;\n$featdef ON_LINUX = LINUX & ON;\nfn void on() @feat(ON) {}\nfn void off() @feat(OFF) {}\nfn void plain() @feat(PLAIN) {}\nfn void both() @feat(BOTH) {}\nfn void on_linux() @feat(ON_LINUX) {}\n";

fn void featdef_defaults_and_derived_features_hold_like_c3c() @test
{
	assert(enabled(FEATDEFS, "on", &LINUX));
	assert(!enabled(FEATDEFS, "off", &LINUX));
	assert(!enabled(FEATDEFS, "plain", &LINUX));
	assert(enabled(FEATDEFS, "both", &LINUX));
	assert(enabled(FEATDEFS, "on_linux", &LINUX));
	assert(!enabled(FEATDEFS, "on_linux", { "WIN32" }));
}

fn void features_set_for_the_build_feed_derived_features() @test
{
	String[3] with_plain = { "LINUX", "POSIX", "PLAIN" };
	assert(enabled(FEATDEFS, "plain", &with_plain));
	assert(!enabled(FEATDEFS, "both", &with_plain));
}

fn void derived_feature_cycle_never_holds() @test
{
	assert(!enabled("module m;\n$featdef A = B;\n$featdef B = A;\nfn void f() @feat(A) {}\n", "f", &LINUX));
}

fn void featdef_of_another_file_counts_until_removed() @test
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/defs.c3", "module defs;\n$featdef ON default true;\n");
	proj.workspace.process_file("/virtual/use.c3", "module use;\nfn void f() @feat(ON) {}\n");
	SourceFile* sf = proj.workspace.get_source_file_by_path("/virtual/use.c3")!!;
	Node* f = sf.ast.statements[1];
	assert(query::feat_enabled_with(proj.workspace.ctx, &LINUX, null, f));
	proj.workspace.process_file("/virtual/defs.c3", "module defs;\n");
	assert(!query::feat_enabled_with(proj.workspace.ctx, &LINUX, null, f));
}

fn void stdlib_gfx_is_compiled_through_its_derived_feature() @test
{
	stdlib_fixture::@with_stdlib_project(; LspProject* proj)
	{
		Module* gfx = proj.workspace.ctx.modules.get("std::gfx")!!;
		foreach (node : gfx.nodes)
		{
			// gfx.c3 is the section declared `module std::gfx @feat(GFX_ENABLED)`.
			if (node.kind != FN_DECL || !(source_file::file_of(proj.workspace.ctx, node).path.ends_with("gfx.c3") ?? false)) continue;
			assert(query::feat_enabled(proj.workspace.ctx, null, node), "%s", node.as(FnDecl).name.text());
			return;
		}
		unreachable("std::gfx has no function");
	};
}
