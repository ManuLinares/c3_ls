module lsp::formatter_config_test @test;
import lsp, std::io;

fn void parse_config_reads_every_key()
{
	FormatConfig config = formatting::parse_config(`# comment
use_tabs: false
tab_size: 8
indent_width: 2   # trailing comment
max_blank_line_between_statements: 1
max_line_length: 80
brace_style: C_K&R
else_on_newline: false
newline_at_eof: true
spaces_before_trailing_comment: 2
align_assignments: false
align_comments: false
align_case_bodies: false
align_string_concat: true
initializer_wrap: one_per_line
`)!!;
	assert(!config.use_tabs);
	test::eq(config.tab_size, 8);
	test::eq(config.indent_width, 2);
	test::eq(config.max_blank_line_between_statements, 1);
	test::eq(config.max_line_length, 80);
	assert(config.brace_style == C_K_AND_R);
	assert(!config.else_on_newline);
	assert(config.newline_at_eof);
	test::eq(config.spaces_before_trailing_comment, 2);
	assert(!config.align_assignments);
	assert(!config.align_comments);
	assert(!config.align_case_bodies);
	assert(config.align_string_concat);
	assert(config.initializer_wrap == ONE_PER_LINE);
}

fn void knr_brace_style_keeps_else_on_the_brace_line()
{
	FormatConfig config = formatting::parse_config("brace_style: K&R\n")!!;
	assert(config.brace_style == K_AND_R);
	assert(!config.else_on_newline);
}

fn void parse_config_rejects_unknown_keys_and_values()
{
	assert(@catch(formatting::parse_config("indent: 4\n")) == formatting::INVALID_CONFIG);
	assert(@catch(formatting::parse_config("use_tabs: yes\n")) == formatting::INVALID_CONFIG);
	assert(@catch(formatting::parse_config("tab_size: -1\n")) == formatting::INVALID_CONFIG);
	assert(@catch(formatting::parse_config("brace_style: GNU\n")) == formatting::INVALID_CONFIG);
	assert(@catch(formatting::parse_config("use_tabs\n")) == formatting::INVALID_CONFIG);
}

fn void nearest_config_file_overrides_editor_options()
{
	Path root = path::temp_directory(tmem)!!.tappend("c3_ls_format_config_test")!!;
	(void)path::rmtree(root);
	Path nested = root.tappend("a", "b")!!;
	(void)path::mkdir(nested, recursive: true);
	defer (void)path::rmtree(root);

	FormattingOptions options = { .tab_size = 2, .insert_spaces = true, .insert_final_newline = true };
	String file_path = nested.tappend("x.c3")!!;

	FormatConfig without_file = formatting::config_for_file(file_path, options)!!;
	assert(!without_file.use_tabs);
	test::eq(without_file.indent_width, 2);
	assert(without_file.newline_at_eof);

	file::save(root.tappend(".c3fmt")!!, "max_line_length: 100\n")!!;
	FormatConfig with_file = formatting::config_for_file(file_path, options)!!;
	assert(with_file.use_tabs);
	test::eq(with_file.indent_width, 4);
	assert(!with_file.newline_at_eof);
	test::eq(with_file.max_line_length, 100);
}

fn void config_problem_names_the_file_and_line()
{
	Path root = path::temp_directory(tmem)!!.tappend("c3_ls_format_config_problem_test")!!;
	(void)path::rmtree(root);
	(void)path::mkdir(root, recursive: true);
	defer (void)path::rmtree(root);

	String config_path = root.tappend(".c3fmt")!!;
	file::save(config_path, "use_tabs: true\nindent: 4\n")!!;
	test::eq(formatting::config_problem(tmem, config_path), string::tformat("Invalid %s line 2: indent: 4 (unknown key, expected one of: use_tabs, tab_size, indent_width, max_blank_line_between_statements, max_line_length, brace_style, else_on_newline, newline_at_eof, spaces_before_trailing_comment, align_assignments, align_comments, align_case_bodies, align_string_concat, initializer_wrap)", config_path));
}

fn void config_problem_says_what_a_key_expects()
{
	Path root = path::temp_directory(tmem)!!.tappend("c3_ls_format_config_expect_test")!!;
	(void)path::rmtree(root);
	(void)path::mkdir(root, recursive: true);
	defer (void)path::rmtree(root);
	String config_path = root.tappend(".c3fmt")!!;

	file::save(config_path, "use_tabs: yes\n")!!;
	test::eq(formatting::config_problem(tmem, config_path), string::tformat("Invalid %s line 1: use_tabs: yes (expected true or false)", config_path));
	file::save(config_path, "tab_size: -1\n")!!;
	test::eq(formatting::config_problem(tmem, config_path), string::tformat("Invalid %s line 1: tab_size: -1 (expected a non-negative integer)", config_path));
	file::save(config_path, "brace_style: GNU\n")!!;
	test::eq(formatting::config_problem(tmem, config_path), string::tformat("Invalid %s line 1: brace_style: GNU (expected ALLMAN, K&R, C_K&R or LINUX)", config_path));
	file::save(config_path, "initializer_wrap: dense\n")!!;
	test::eq(formatting::config_problem(tmem, config_path), string::tformat("Invalid %s line 1: initializer_wrap: dense (expected fill or one_per_line)", config_path));
	file::save(config_path, "use_tabs\n")!!;
	test::eq(formatting::config_problem(tmem, config_path), string::tformat("Invalid %s line 1: use_tabs (expected key: value)", config_path));
}

fn void relative_dir_finds_config_above_it()
{
	Path root = path::temp_directory(tmem)!!.tappend("c3_ls_format_relative_config_test")!!;
	(void)path::rmtree(root);
	(void)path::mkdir(root.tappend("cwd", "src")!!, recursive: true);
	defer (void)path::rmtree(root);
	file::save(root.tappend(".c3fmt")!!, "max_line_length: 100\n")!!;

	Path previous = path::tcwd()!!;
	path::chdir(root.tappend("cwd")!!)!!;
	defer (void)path::chdir(previous);

	test::eq(formatting::find_config_file(tmem, "src")!!, (String)root.tappend(".c3fmt")!!);
}
