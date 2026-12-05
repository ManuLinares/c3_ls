module lsp::formatter_cli_test @test;
import lsp, std::io;

fn void format_cli_rewrites_files_and_folders_in_place()
{
	Path root = path::temp_directory(tmem)!!.tappend("c3_ls_format_cli_test")!!;
	(void)path::rmtree(root);
	(void)path::mkdir(root.tappend("sub")!!, recursive: true);
	defer (void)path::rmtree(root);

	String single = root.tappend("single.c3")!!;
	String nested = root.tappend("sub", "nested.c3")!!;
	String broken = root.tappend("sub", "broken.c3")!!;
	file::save(single, "module a;fn void f(){int x=1;}")!!;
	file::save(nested, "module b;fn void g(){int y=2;}")!!;
	file::save(broken, "module c;fn void h({")!!;

	test::eq(lsp::run_format_cli({ single, root.tappend("sub")!! }), 1);

	test::eq((String)file::load(tmem, single)!!, "module a;\nfn void f()\n{\n\tint x = 1;\n}");
	test::eq((String)file::load(tmem, nested)!!, "module b;\nfn void g()\n{\n\tint y = 2;\n}");
	test::eq((String)file::load(tmem, broken)!!, "module c;fn void h({");
}
