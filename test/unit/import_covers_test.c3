module lsp::import_covers_test @test;
import analyzer;

fn void import_covers_the_module_its_submodules_and_modules_ending_in_it()
{
	assert(sema::import_covers("std::io", "std::io"));
	assert(sema::import_covers("std::io", "std::io::file"));
	assert(sema::import_covers("io", "std::io"));
	assert(!sema::import_covers("std::io", "std::iox"));
	assert(!sema::import_covers("io", "std::ion"));
	assert(!sema::import_covers("io", "radio"));
	assert(!sema::import_covers("std::io", "std"));
}
