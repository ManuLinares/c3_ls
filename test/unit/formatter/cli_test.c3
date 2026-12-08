module lsp::formatter_cli_test @test;
import lsp, std::io;

const String UNFORMATTED = "module a;fn void f(){int x=1;}";
const String FORMATTED = "module a;\nfn void f()\n{\n\tint x = 1;\n}";

macro Path @fresh_dir(String name)
{
	Path root = path::temp_directory(tmem)!!.tappend(name)!!;
	(void)path::rmtree(root);
	(void)path::mkdir(root.tappend("sub")!!, recursive: true);
	return root;
}

macro int @run(String[] paths, FormatCliOptions options, String input, ByteWriter* output)
{
	ByteReader reader;
	*output = {};
	output.tinit();
	return lsp::run_format_cli(paths, options, reader.init(input), output);
}

fn void format_cli_in_place_rewrites_files_and_folders()
{
	Path root = @fresh_dir("c3_ls_format_cli_test");
	defer (void)path::rmtree(root);

	String single = root.tappend("single.c3")!!;
	String nested = root.tappend("sub", "nested.c3")!!;
	String broken = root.tappend("sub", "broken.c3")!!;
	file::save(single, UNFORMATTED)!!;
	file::save(nested, "module b;fn void g(){int y=2;}")!!;
	file::save(broken, "module c;fn void h({")!!;

	ByteWriter output;
	test::eq(@run({ single, root.tappend("sub")!! }, { .in_place = true }, "", &output), 1);

	test::eq((String)file::load(tmem, single)!!, FORMATTED);
	test::eq((String)file::load(tmem, nested)!!, "module b;\nfn void g()\n{\n\tint y = 2;\n}");
	test::eq((String)file::load(tmem, broken)!!, "module c;fn void h({");
	test::eq(output.str_view(), "");
}

fn void format_cli_prints_files_by_default()
{
	Path root = @fresh_dir("c3_ls_format_cli_stdout_test");
	defer (void)path::rmtree(root);
	String single = root.tappend("single.c3")!!;
	file::save(single, UNFORMATTED)!!;

	ByteWriter output;
	test::eq(@run({ single }, {}, "", &output), 0);

	test::eq(output.str_view(), FORMATTED);
	test::eq((String)file::load(tmem, single)!!, UNFORMATTED);
}

fn void format_cli_check_fails_only_on_unformatted_files()
{
	Path root = @fresh_dir("c3_ls_format_cli_check_test");
	defer (void)path::rmtree(root);
	String clean = root.tappend("clean.c3")!!;
	String dirty = root.tappend("dirty.c3")!!;
	file::save(clean, FORMATTED)!!;
	file::save(dirty, UNFORMATTED)!!;

	ByteWriter output;
	test::eq(@run({ clean }, { .check = true }, "", &output), 0);
	test::eq(@run({ dirty }, { .check = true }, "", &output), 1);

	test::eq((String)file::load(tmem, dirty)!!, UNFORMATTED);
}

fn void format_cli_reads_stdin_with_config_near_stdin_filepath()
{
	Path root = @fresh_dir("c3_ls_format_cli_stdin_test");
	defer (void)path::rmtree(root);
	file::save(root.tappend(".c3fmt")!!, "use_tabs: false\nindent_width: 2\n")!!;
	String hint = root.tappend("sub", "file.c3")!!;

	ByteWriter output;
	test::eq(@run({}, { .stdin = true, .stdin_filepath = hint }, UNFORMATTED, &output), 0);
	test::eq(output.str_view(), "module a;\nfn void f()\n{\n  int x = 1;\n}");

	test::eq(@run({}, { .stdin = true, .stdin_filepath = hint, .use_default = true }, UNFORMATTED, &output), 0);
	test::eq(output.str_view(), FORMATTED);
}

fn void format_cli_config_file_replaces_nearest_c3fmt()
{
	Path root = @fresh_dir("c3_ls_format_cli_config_test");
	defer (void)path::rmtree(root);
	file::save(root.tappend(".c3fmt")!!, "use_tabs: false\nindent_width: 2\n")!!;
	String custom = root.tappend("custom.cfg")!!;
	file::save(custom, "use_tabs: false\nindent_width: 3\n")!!;
	String single = root.tappend("sub", "single.c3")!!;
	file::save(single, UNFORMATTED)!!;

	ByteWriter output;
	test::eq(@run({ single }, { .config_path = custom }, "", &output), 0);
	test::eq(output.str_view(), "module a;\nfn void f()\n{\n   int x = 1;\n}");

	test::eq(@run({ single }, { .config_path = custom, .use_default = true }, "", &output), 0);
	test::eq(output.str_view(), FORMATTED);
}
