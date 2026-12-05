module lsp;

import lsp::server;
import lsp::bindgen;
import lsp::analysis::formatting;
import lsp::utils;

import std;
import std::os::argparse;

const sz MAX_CLI_INCLUDES = 32;
const sz MAX_CLI_DEFINES = 32;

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
	sz? result = argparse::@parse(args,
		"h*", "help*", "Show help manual",                                           &cli.help,
		"",  "stdlib-path", "Path to C3 standard library",                           &cli.stdlib_path,
		"",  "compiler-path", "Path to c3c executable",                              &cli.compiler_path,
		"",  "log-path", "Path to log file",                                         &cli.log_path,
		"",  "cache-path", "Override where cache files are stored",                  &cli.cache_path,
		"",  "log-level", "Minimum log level (debug|info|warn|error)",               &cli.log_level,
		"",  "diagnostics-delay", "Delay in ms before calculating diagnostics",      &cli.diagnostics_delay,
		"",  "send-crash-reports", "Send crash reports",                             &cli.send_crash_reports,
		"",  "stdio", "Run server via standard I/O (default)",                       &cli.stdio,
		"v", "version", "Print version",                                             &cli.version,
		"",  "format", "Format the given files and folders in place, or stdin to stdout", &cli.format,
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
		io::printfn("c3_ls %s", env::PROJECT_VERSION);
		return 0;
	}

	if (cli.format)
	{
		return run_format_cli(args[result..]);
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
 Formats stdin to stdout when `paths` is empty, otherwise each file and
 each source file under each folder in place. 1 when any failed.
*>
fn int run_format_cli(String[] paths)
{
	if (!paths.len)
	{
		String? source = (String)io::read_fully(tmem, io::stdin());
		if (catch err = source)
		{
			io::eprintfn("Error reading stdin: %s", err);
			return 1;
		}
		String? dir = path::tcwd();
		FormatConfig? config = formatting::resolve_config(dir ?? ".", formatting::DEFAULT_CONFIG);
		if (catch err = config)
		{
			io::eprintfn("Error in %s: %s", formatting::CONFIG_FILE_NAME, err);
			return 1;
		}
		String? formatted = formatting::format_source(tmem, source, config);
		if (catch err = formatted)
		{
			io::eprintfn("Error formatting stdin: %s", err);
			return 1;
		}
		io::print(formatted);
		return 0;
	}
	int status;
	foreach (entry : paths)
	{
		if (!file::is_dir(entry))
		{
			status |= format_file_in_place(entry);
			continue;
		}
		foreach (file : utils::find_source_files(tmem, path::tnew(entry)!!))
		{
			status |= format_file_in_place(file);
		}
	}
	return status;
}

fn int format_file_in_place(String file_path) => @pool()
{
	String? source = (String)file::load(tmem, file_path);
	if (catch err = source)
	{
		io::eprintfn("Error reading '%s': %s", file_path, err);
		return 1;
	}
	FormatConfig? config = formatting::resolve_config(file_path.path_tdirname() ?? ".", formatting::DEFAULT_CONFIG);
	if (catch err = config)
	{
		io::eprintfn("Error in %s for '%s': %s", formatting::CONFIG_FILE_NAME, file_path, err);
		return 1;
	}
	String? formatted = formatting::format_source(tmem, source, config);
	if (catch err = formatted)
	{
		io::eprintfn("Error formatting '%s': %s", file_path, err);
		return 1;
	}
	if (formatted == source) return 0;
	if (catch err = file::save(file_path, formatted))
	{
		io::eprintfn("Error writing '%s': %s", file_path, err);
		return 1;
	}
	return 0;
}

///

module lsp @feat(ANALYZER_CLI);
import analyzer, std;

fn int run_analyzer_cli(String path)
{
	String? content = (String)file::load(tmem, path);
	if (catch err = content)
	{
		io::eprintfn("Error reading '%s': %s", path, err);
		return 1;
	}

	AnalyzerContext* ctx = context::create(mem);
	defer context::free(ctx);
	(void)context::process(ctx, content, path);

	SourceFile*? sf = ctx.files.get(path);
	if (catch sf)
	{
		io::eprintfn("Error: File not found in context: '%s'", path);
		return 1;
	}

	io::print("[\n");
	for (sz i = 0; i < sf.ast.statements.len(); i++)
	{
		Node* stmt = sf.ast.statements.get(i);
		if (!stmt) continue;
		if (i > 0) io::print(",\n");
		io::print(stmt.serialize(tmem, 2));
	}
	io::print("\n]\n");
	return 0;
}