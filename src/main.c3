module lsp;

import lsp::server;
import lsp::bindgen;
import lsp::analysis::formatting;
import lsp::utils;

import std;
import std::os::argparse;

const sz MAX_CLI_INCLUDES = 32;
const sz MAX_CLI_DEFINES = 32;

struct FormatCliOptions
{
	bool in_place;
	bool stdin;
	String stdin_filepath;
	bool stdout;
	String config_path;
	bool use_default;
	bool check;
}

struct CliArgs
{
	String stdlib_path;
	String compiler_path;
	String log_path;
	String cache_path;
	LogLevel log_level;
	uint diagnostics_delay;
	bool send_crash_reports;
	bool stdio;
	bool version;
	bool help;
	bool format;
	FormatCliOptions format_options;

	// Bindgen options
	String bindgen;
	String bindgen_out;
	String bindgen_mod;
	String bindgen_type_prefix;
	String bindgen_strip_prefix;
	String clang_path;
	String target;
	bool list_targets;
	String[MAX_CLI_INCLUDES] includes;
	String[MAX_CLI_DEFINES] defines;
}

fn int main(String[] args)
{
	$if $feat(ANALYZER_CLI):
		for (sz i = 1; i < args.len; i++)
		{
			if (args[i] == "--analyze")
			{
				if (i + 1 >= args.len)
				{
					io::eprintfn("Error: --analyze requires a file path argument.");
					return 1;
				}
				return run_analyzer_cli(args[i + 1]);
			}
		}
	$endif

	CliArgs cli = {
		.log_level = ERROR
	};
	// c3fmt off
	sz? result = argparse::@parse(args,
		"v", "version", "Print version",                                             &cli.version,
		"h*", "help*", "Show help manual",                                           &cli.help,
		argparse::EMPTY_LINE,
		"",  "stdlib-path", "Path to C3 standard library",                           &cli.stdlib_path,
		"",  "compiler-path", "Path to c3c executable",                              &cli.compiler_path,
		"",  "log-path", "Path to log file",                                         &cli.log_path,
		"",  "cache-path", "Override where cache files are stored",                  &cli.cache_path,
		"",  "log-level", "Minimum log level (debug|info|warn|error)",               &cli.log_level,
		"",  "diagnostics-delay", "Delay in ms before calculating diagnostics",      &cli.diagnostics_delay,
		"",  "send-crash-reports", "Send crash reports",                             &cli.send_crash_reports,
		"",  "stdio", "Run server via standard I/O (default)",                       &cli.stdio,
		argparse::EMPTY_LINE,
		"",  "format", "Format the given files and folders, or stdin",              &cli.format,
		"i", "in-place", "Format files in place",                                    &cli.format_options.in_place,
		"",  "stdin", "Read input from stdin (default without files)",               &cli.format_options.stdin,
		"",  "stdin-filepath", "File path hint for stdin, used to find .c3fmt",      &cli.format_options.stdin_filepath,
		"",  "stdout", "Output result to stdout (default)",                          &cli.format_options.stdout,
		"c", "config", "Config file to use instead of the nearest .c3fmt",           &cli.format_options.config_path,
		"",  "default", "Use the default config, ignoring any config file",          &cli.format_options.use_default,
		"",  "check", "Fail and show a diff for files that are not formatted",       &cli.format_options.check,
		argparse::EMPTY_LINE,
		"",  "bindgen", "Generate C3 bindings from <header.h>",                      &cli.bindgen,
		"o", "output", "Output file path (.c3 or .c3i)",                             &cli.bindgen_out,
		"m", "module", "Module name for generated bindings (default: header name)",  &cli.bindgen_mod,
		"",  "type-prefix", "Type prefix for generated types (e.g. RL)",             &cli.bindgen_type_prefix,
		"",  "strip-prefix", "Function prefix to strip (default: <module>_)",        &cli.bindgen_strip_prefix,
		"",  "clang-path", "Path to clang executable",                               &cli.clang_path,
		"",  "target", "Target to generate bindings for (default: host), see --list-targets", &cli.target,
		"",  "list-targets", "List the targets accepted by --target",                &cli.list_targets,
		"I", "include", "Include directory for clang (can be repeated)",             &cli.includes,
		"D", "define", "Macro definition for clang (can be repeated)",               &cli.defines
	);
	// c3fmt on
	if (catch err = result)
	{
		if (err == argparse::HELP_REQUESTED)
		{
			return 0;
		}
		io::eprintfn("Command-line error: %s (unrecognized option: '%s', args: %s)", err, argparse::last_opt, args);
		return 1;
	}

	if (cli.version)
	{
		io::printfn("c3ls %s", env::PROJECT_VERSION);
		return 0;
	}

	if (cli.format)
	{
		return run_format_cli(args[result..], cli.format_options, io::stdin(), io::stdout());
	}

	if (cli.list_targets)
	{
		io::printf("Available targets:\n%s", bindgen::target_names());
		return 0;
	}

	if (cli.bindgen.len > 0)
	{
		String target_triple;
		if (cli.target.len > 0)
		{
			String? triple = bindgen::target_triple(cli.target);
			if (catch triple)
			{
				io::eprintf("Error: unknown target '%s'. Available targets:\n%s", cli.target, bindgen::target_names());
				return 1;
			}
			target_triple = triple;
		}
		List{String} inc_list;
		inc_list.tinit();
		foreach (s : cli.includes)
		{
			if (s.len > 0)
			{
				inc_list.push(s);
			}
		}

		List{String} def_list;
		def_list.tinit();
		foreach (s : cli.defines)
		{
			if (s.len > 0)
			{
				def_list.push(s);
			}
		}

		String mod_name = cli.bindgen_mod;
		if (mod_name.len == 0)
		{
			String clean_target = cli.bindgen.trim_right("/\\");
			sz last_slash = 0;
			if (try idx = clean_target.rindex_of_char('/'))
			{
				last_slash = idx + 1;
			}
			else if (try idx = clean_target.rindex_of_char('\\'))
			{
				last_slash = idx + 1;
			}

			String file_base = clean_target[last_slash..];
			if (try dot_idx = file_base.index_of_char('.'))
			{
				file_base = file_base[:dot_idx];
			}
			mod_name = file_base;
		}

		mod_name = bindgen::sanitize_module_name(tmem, mod_name);

		BindgenOptions opts = {
			.header_path = cli.bindgen,
			.output_path = cli.bindgen_out,
			.module_name = mod_name,
			.type_prefix = cli.bindgen_type_prefix,
			.strip_func_prefix = cli.bindgen_strip_prefix,
			.clang_path = cli.clang_path,
			.target = target_triple,
			.include_dirs = inc_list.array_view(),
			.defines = def_list.array_view()
		};

		return bindgen::run_bindgen(opts, is_cli: true);
	}

	server::start(cli);
	return 0;
}



<*
 Formats `input` to `output` when `paths` is empty or with `--stdin`, otherwise
 each file and each source file under each folder, as c3fmt does with the same
 flags. 1 when any failed or, with `--check`, is not formatted.
*>
fn int run_format_cli(String[] paths, FormatCliOptions options, InStream input, OutStream output)
{
	if (options.stdin || !paths.len)
	{
		String? source = (String)io::read_fully(tmem, input);
		if (catch err = source)
		{
			io::eprintfn("Error reading stdin: %s", err);
			return 1;
		}
		options.in_place = false;
		options.check = false;
		options.stdout = true;
		return format_cli_source("stdin", options.stdin_filepath.len ? options.stdin_filepath : ".", source, options, output);
	}
	if (!options.in_place && !options.check) options.stdout = true;
	int status;
	foreach (entry : paths)
	{
		if (!file::is_dir(entry))
		{
			status |= format_cli_file(entry, options, output);
			continue;
		}
		foreach (file : utils::find_source_files(tmem, path::tnew(entry)!!))
		{
			status |= format_cli_file(file, options, output);
		}
	}
	return status;
}

fn int format_cli_file(String file_path, FormatCliOptions options, OutStream output) => @pool()
{
	String? source = (String)file::load(tmem, file_path);
	if (catch err = source)
	{
		io::eprintfn("Error reading '%s': %s", file_path, err);
		return 1;
	}
	return format_cli_source(file_path, file_path, source, options, output);
}

<*
 Formats `source` of `name` with the config `options` picks, the nearest `.c3fmt` above `config_from` by default.
*>
fn int format_cli_source(String name, String config_from, String source, FormatCliOptions options, OutStream output)
{
	FormatConfig? config;
	switch
	{
		case options.use_default: config = formatting::DEFAULT_CONFIG;
		case options.config_path.len > 0: config = formatting::load_config(options.config_path);
		default: config = formatting::resolve_config(config_from, formatting::DEFAULT_CONFIG);
	}
	if (catch config)
	{
		String config_path = options.config_path.len ? options.config_path : formatting::find_config_file(tmem, config_from) ?? "";
		io::eprintn(formatting::config_problem(tmem, config_path));
		return 1;
	}
	String? formatted = formatting::format_source(tmem, source, config);
	if (catch err = formatted)
	{
		io::eprintfn("Error formatting '%s': %s", name, err);
		return 1;
	}
	switch
	{
		case options.in_place:
			if (formatted == source) return 0;
			if (catch err = file::save(name, formatted))
			{
				io::eprintfn("Error writing '%s': %s", name, err);
				return 1;
			}
		case options.stdout:
			(void)output.write(formatted);
		case options.check:
			if (formatted == source) return 0;
			io::eprintfn("Format mismatch: %s", name);
			Process? diff = process::spawn({ "diff", "--unified=0", "-p", "--color=always", "--label", name, "--label", "formatted", name, "-" }, INHERIT_ENV, out: process::INHERIT);
			if (try diff)
			{
				(void)diff.write_stdin(formatted);
				(void)diff.join();
				diff.destroy();
			}
			return 1;
	}
	return 0;
}

///

module lsp @feat(ANALYZER_CLI);
import analyzer, std;

fn int run_analyzer_cli(String path)
{
	bool is_dir = file::is_dir(path);
	String[] paths = { path };
	if (is_dir) paths = utils::find_source_files(tmem, path::tnew(path)!!);

	AnalyzerContext* ctx = context::create(mem);
	defer context::free(ctx);
	foreach (p : paths)
	{
		String? content = (String)file::load(tmem, p);
		if (catch err = content)
		{
			io::eprintfn("Error reading '%s': %s", p, err);
			return 1;
		}
		(void)context::parse_and_register(ctx, content, p);
	}
	foreach (p : paths) (void)context::analyze_file(ctx, p);

	if (is_dir) io::print("{\n");
	foreach (f, p : paths)
	{
		SourceFile* sf = ctx.files.get(p)!!;
		if (is_dir)
		{
			if (f > 0) io::print(",\n");
			DString key = dstring::temp();
			serialize::ser_str(&key, p);
			io::printf("%s: ", key);
		}
		io::print("[\n");
		for (sz i = 0; i < sf.ast.statements.len(); i++)
		{
			if (i > 0) io::print(",\n");
			io::print(sf.ast.statements.get(i).serialize(tmem, 2));
		}
		io::print("\n]");
	}
	io::print(is_dir ? "\n}\n" : "\n");
	return 0;
}
