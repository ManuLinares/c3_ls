module shared_source_file_tests;
import analyzer::core;
import analyzer::sema::registry;

fn void unregistering_a_file_from_one_context_keeps_it_in_another() @test
{
	AnalyzerContext* owner = context::create(mem);
	defer context::free(owner);
	AnalyzerContext* other = context::create(mem);
	defer context::free(other);
	context::parse_and_register(owner, "module shared;\nfn void f() {}\n", "shared.c3");
	SourceFile* sf = owner.files.get("shared.c3")!!;
	registry::register(other, sf);

	source_file::unregister_source_file(owner, sf);
	assert(other.registry.functions.has_key("shared::f"));
	assert(other.modules.get("shared")!!.nodes.len() > 0);
	source_file::unregister_source_file(other, sf);
	assert(!other.registry.functions.has_key("shared::f"));
	assert(!other.modules.has_key("shared"));
}

fn void freeing_a_borrowing_context_keeps_the_owners_file() @test
{
	AnalyzerContext* owner = context::create(mem);
	defer context::free(owner);
	context::parse_and_register(owner, "module shared;\nfn void f() {}\n", "shared.c3");
	SourceFile* sf = owner.files.get("shared.c3")!!;

	AnalyzerContext* other = context::create(mem);
	context::register_borrowed(other, sf);
	assert(other.files.get("shared.c3")!! == sf);
	assert(other.registry.functions.has_key("shared::f"));
	context::free(other);

	assert(owner.files.get("shared.c3")!! == sf);
	assert(owner.registry.functions.has_key("shared::f"));
	assert(sf.content.starts_with("module shared;"));
}

fn void nodes_of_a_file_borrowed_after_newer_files_are_found() @test
{
	AnalyzerContext* owner = context::create(mem);
	defer context::free(owner);
	context::parse_and_register(owner, "module shared;\nfn void f() {}\n", "shared.c3");
	SourceFile* shared = owner.files.get("shared.c3")!!;

	AnalyzerContext* other = context::create(mem);
	defer context::free(other);
	context::parse_and_register(other, "module own;\nfn void g() {}\n", "own.c3");
	SourceFile* own = other.files.get("own.c3")!!;
	context::register_borrowed(other, shared);

	assert(source_file::file_of(other, shared.ast.statements[1])!! == shared);
	assert(source_file::file_of(other, own.ast.statements[1])!! == own);
}
