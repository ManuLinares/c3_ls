module lsp::analysis::formatting;
import lsp, std::io, std::io::path;

faultdef INVALID_CONFIG;

const String CONFIG_FILE_NAME = ".c3fmt";

enum BraceStyle : char
{
	ALLMAN,
	K_AND_R,
	C_K_AND_R
}

<*
 How an initializer list too long for one line breaks.
*>
enum InitializerWrap : char
{
	<* As many items per line as fit. *>
	FILL,
	ONE_PER_LINE,
}

struct FormatConfig
{
	bool use_tabs;
	sz tab_size;
	sz indent_width;
	sz max_blank_line_between_statements;
	sz max_line_length;
	BraceStyle brace_style;
	bool else_on_newline;
	bool newline_at_eof;
	sz spaces_before_trailing_comment;
	bool align_assignments;
	bool align_comments;
	bool align_case_bodies;
	bool align_string_concat;
	InitializerWrap initializer_wrap;
}

const FormatConfig DEFAULT_CONFIG = {
	.use_tabs = true,
	.tab_size = 4,
	.indent_width = 4,
	.max_blank_line_between_statements = 2,
	.max_line_length = 120,
	.brace_style = ALLMAN,
	.else_on_newline = true,
	.newline_at_eof = false,
	.spaces_before_trailing_comment = 1,
	.align_assignments = true,
	.align_comments = true,
	.align_case_bodies = true,
	.align_string_concat = false,
	.initializer_wrap = FILL,
};

<*
 Code shown in hover and completion: space indented, never wrapped.
*>
const FormatConfig SNIPPET_CONFIG = { .use_tabs = false, .tab_size = 4, .indent_width = 4 };

<*
 Columns taken by `level` levels of indentation.
*>
fn sz FormatConfig.indent_columns(&self, sz level) => level * (self.use_tabs ? self.tab_size : self.indent_width);

fn void append_indent(DString* out, sz level, FormatConfig config)
{
	if (config.use_tabs)
	{
		out.append_char_repeat('\t', level);
	}
	else
	{
		out.append_char_repeat(' ', level * config.indent_width);
	}
}

<*
 Defaults with the editor's indentation and final newline.
*>
fn FormatConfig config_from_options(FormattingOptions options)
{
	FormatConfig config = DEFAULT_CONFIG;
	config.use_tabs = !options.insert_spaces;
	if (options.tab_size)
	{
		config.tab_size = options.tab_size;
		config.indent_width = options.tab_size;
	}
	config.newline_at_eof = options.insert_final_newline;
	return config;
}

fn bool? parse_bool(String value) @local
{
	switch (value)
	{
		case "true": return true;
		case "false": return false;
		default: return INVALID_CONFIG~;
	}
}

fn sz? parse_size(String value) @local
{
	sz? size = value.to_long();
	if (catch size) return INVALID_CONFIG~;
	return size < 0 ? INVALID_CONFIG~ : size;
}

<*
 Parses `.c3fmt` text: `key: value` lines, `#` starts a comment.
 Keys left out keep the value they have in `base`.
*>
fn FormatConfig? parse_config(String text, FormatConfig base = DEFAULT_CONFIG)
{
	FormatConfig config = base;
	foreach (raw_line : text.tsplit("\n"))
	{
		String line = raw_line[:raw_line.index_of_char('#') ?? raw_line.len].trim();
		if (!line.len) continue;
		sz colon = line.index_of_char(':') ?? INVALID_CONFIG~!;
		String key = line[:colon].trim();
		String value = line[colon + 1..].trim();
		switch (key)
		{
			case "use_tabs": config.use_tabs = parse_bool(value)!;
			case "tab_size": config.tab_size = parse_size(value)!;
			case "indent_width": config.indent_width = parse_size(value)!;
			case "max_blank_line_between_statements": config.max_blank_line_between_statements = parse_size(value)!;
			case "max_line_length": config.max_line_length = parse_size(value)!;
			case "brace_style":
				switch (value)
				{
					case "ALLMAN":
						config.brace_style = ALLMAN;
					case "K&R":
						config.brace_style = K_AND_R;
						config.else_on_newline = false;
					case "C_K&R":
					case "LINUX":
						config.brace_style = C_K_AND_R;
					default:
						return INVALID_CONFIG~;
				}
			case "else_on_newline": config.else_on_newline = parse_bool(value)!;
			case "newline_at_eof": config.newline_at_eof = parse_bool(value)!;
			case "spaces_before_trailing_comment": config.spaces_before_trailing_comment = parse_size(value)!;
			case "align_assignments": config.align_assignments = parse_bool(value)!;
			case "align_comments": config.align_comments = parse_bool(value)!;
			case "align_case_bodies": config.align_case_bodies = parse_bool(value)!;
			case "align_string_concat": config.align_string_concat = parse_bool(value)!;
			case "initializer_wrap":
				switch (value)
				{
					case "fill": config.initializer_wrap = FILL;
					case "one_per_line": config.initializer_wrap = ONE_PER_LINE;
					default: return INVALID_CONFIG~;
				}
			default: return INVALID_CONFIG~;
		}
	}
	return config;
}

<*
 What is wrong with the config file at `config_path`, for the user:
 its first line that is not valid and what that line expects.
*>
fn String config_problem(Allocator allocator, String config_path) => @pool()
{
	String? text = (String)file::load(tmem, config_path);
	if (catch err = text) return string::format(allocator, "Cannot read %s: %s", config_path, err);
	foreach (i, raw_line : text.tsplit("\n"))
	{
		if (@ok(parse_config(raw_line))) continue;
		String line = raw_line[:raw_line.index_of_char('#') ?? raw_line.len].trim();
		String key = line[:line.index_of_char(':') ?? 0].trim();
		String expected;
		switch
		{
			case !key.len:
				expected = "key: value";
			case @ok(parse_config(key.tconcat(": true"))):
				expected = "true or false";
			case @ok(parse_config(key.tconcat(": 0"))):
				expected = "a non-negative integer";
			case @ok(parse_config(key.tconcat(": ALLMAN"))):
				expected = "ALLMAN, K&R, C_K&R or LINUX";
			case @ok(parse_config(key.tconcat(": fill"))):
				expected = "fill or one_per_line";
			default:
				DString keys;
				keys.tinit();
				keys.append("unknown key, expected one of: ");
				$foreach $i, $member : FormatConfig::members:
					$if $i > 0:
						keys.append(", ");
					$endif
					keys.append($member.name);
				$endforeach
				return string::format(allocator, "Invalid %s line %d: %s (%s)", config_path, i + 1, line, keys);
		}
		return string::format(allocator, "Invalid %s line %d: %s (expected %s)", config_path, i + 1, line, expected);
	}
	return string::format(allocator, "Invalid %s", config_path);
}

<*
 Path of the nearest `.c3fmt` in `path`, a folder or file, or a folder above it.
*>
fn String? find_config_file(Allocator allocator, String path)
{
	Path current = path::tnew(path)!.absolute(tmem)!;
	while (true)
	{
		Path candidate = current.tappend(CONFIG_FILE_NAME)!;
		if (path::is_file(candidate)) return ((String)candidate).copy(allocator);
		current = current.parent() ?? NOT_FOUND~!;
	}
}

<*
 The nearest `.c3fmt` above `path` applied over `fallback`, or `fallback` when there is none.
*>
fn FormatConfig? resolve_config(String path, FormatConfig fallback) => @pool()
{
	String? config_path = find_config_file(tmem, path);
	if (catch config_path) return fallback;
	return load_config(config_path);
}

fn FormatConfig? load_config(String config_path) => @pool()
{
	return parse_config((String)file::load(tmem, config_path)!);
}
