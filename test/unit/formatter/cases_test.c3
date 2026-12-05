module lsp::formatter_cases_test @test;
import lsp, std::io;

const String CASES_DIR = "test/formatter";

<*
 Each `<name>.c3` formats to `<name>_f.c3`, which formats to itself,
 with the config in `<name>.c3fmt` or the default one.
 Trailing newlines are not compared.
*>
fn void every_case_formats_to_its_expected_output()
{
	PathList files = path::ls(tmem, path::tnew(CASES_DIR)!!, no_dirs: true)!!;
	int failures;
	int cases;
	foreach (file : files)
	{
		if (!file.has_extension("c3") || file.ends_with("_f.c3")) continue;
		cases++;
		String name = ((String)file)[:^".c3".len];
		String base = string::tformat("%s/%s", CASES_DIR, name);
		String input = (String)file::load(tmem, base.tconcat(".c3"))!!;
		String expected = ((String)file::load(tmem, base.tconcat("_f.c3"))!!).trim_right("\n");
		FormatConfig config = formatting::DEFAULT_CONFIG;
		if (try text = file::load(tmem, base.tconcat(".c3fmt"))) config = formatting::parse_config((String)text)!!;

		foreach (stage, source : (String[]){ input, expected })
		{
			String? formatted = formatting::format_source(tmem, source, config);
			if (catch err = formatted)
			{
				io::eprintfn("[%s] %s: %s", name, stage ? "expected" : "input", err);
				failures++;
				continue;
			}
			String got = formatted.trim_right("\n");
			if (got == expected) continue;
			failures++;
			String[] want_lines = expected.tsplit("\n");
			String[] got_lines = got.tsplit("\n");
			sz line = 0;
			while (line < want_lines.len && line < got_lines.len && want_lines[line] == got_lines[line]) line++;
			io::eprintfn("[%s] formatting the %s differs at line %d:\n  want: %s\n  got:  %s", name, stage ? "expected output" : "input", line + 1,
				line < want_lines.len ? want_lines[line] : "<end>", line < got_lines.len ? got_lines[line] : "<end>");
		}
	}
	assert(cases > 0);
	test::eq(failures, 0);
}
