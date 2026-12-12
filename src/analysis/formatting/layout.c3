module lsp::analysis::formatting;
import std::collections::list, std::sort;

<*
 Whether `w`'s group is a forced group of `marks` or holds one.
*>
fn bool holds_forced(WrapPoint* w, WrapMark[] marks) @local
{
	foreach (mark : marks)
	{
		if (mark.wrap.forced && mark.wrap.group_start >= w.group_start && mark.wrap.group_end <= w.group_end) return true;
	}
	return false;
}

<*
 Column of `offset` in `text`, which starts at `start_col`. Newlines in
 `text` are inside raw strings or block comments: the text after one
 starts at column 0.
 @require offset >= 0
*>
fn sz column_at(String text, sz offset, sz start_col) @local
{
	String before = text[:offset];
	if (try newline = before.rindex_of_char('\n')) return before[newline + 1..].utf8_codepoints();
	return start_col + before.utf8_codepoints();
}

<*
 Whether `text`, starting at `start_col`, fits in max_line_length. Only
 the first and last of the lines of a raw string or block comment in
 `text` count: the others are kept as written.
*>
fn bool fits_line(String text, sz start_col, FormatConfig config) @local
{
	sz max = config.max_line_length;
	return !max || (column_at(text, text.index_of_char('\n') ?? text.len, start_col) <= max && column_at(text, text.len, start_col) <= max);
}

<*
 Appends `text[from:to - from]` on a new line unless `first`, at indent
 `level` plus `pad` spaces, wrapped at the `marks` in it outside `group`.
*>
fn void append_piece(DString* out, String text, sz from, sz to, sz level, sz pad, ulong group, WrapMark[] marks, bool* first, FormatConfig config) @local
{
	List{WrapMark} inner;
	inner.tinit();
	foreach (mark : marks)
	{
		if (mark.wrap.group == group || mark.offset < from || mark.offset >= to) continue;
		if (mark.offset == from && !mark.wrap.is_anchor) continue;
		inner.push({ mark.offset - from, mark.wrap });
	}
	if (!*first) out.append_char('\n');
	append_wrapped(out, text[from:to - from], level, pad, inner.array_view(), config);
	*first = false;
}

<*
 Appends `text` at indent `level` plus `pad` spaces, broken at the wrap
 points of `marks` while longer than max_line_length. Mark offsets are
 relative to `text`. Only the first and last of the lines of a raw string
 or block comment in `text` count for its length: the others are kept as
 written.
*>
fn void append_wrapped(DString* out, String text, sz level, sz pad, WrapMark[] marks, FormatConfig config) @local
{
	sz start_col = config.indent_columns(level) + pad;
	bool fits = fits_line(text, start_col, config);
	bool forced = false;
	bool breakable = false;
	foreach (mark : marks)
	{
		forced |= mark.wrap.forced;
		breakable |= !mark.wrap.is_anchor;
	}
	if (config.brace_style != ALLMAN)
	{
		List{WrapMark} kept;
		kept.tinit();
		foreach (mark : marks)
		{
			if (!mark.wrap.before_brace) kept.push(mark);
		}
		marks = kept.array_view();
	}
	if (!breakable || (fits && !forced))
	{
		append_indent(out, level, config);
		out.append_char_repeat(' ', pad);
		out.append(text);
		return;
	}
	WrapPoint* best = null;
	foreach (&mark : marks)
	{
		WrapPoint* w = &mark.wrap;
		if (w.is_anchor) continue;
		if (fits && !holds_forced(w, marks)) continue;
		if (best && w.priority < best.priority) continue;
		if (best && w.priority == best.priority && (w.group_start > best.group_start || (w.group_start == best.group_start && w.group_end <= best.group_end))) continue;
		best = w;
	}
	ulong group = best.group;
	sz align_col = 0;
	if (best.aligns_to_group && config.align_string_concat)
	{
		foreach (mark : marks)
		{
			if (mark.wrap.group == group && mark.wrap.is_anchor) align_col = column_at(text, mark.offset, start_col);
		}
	}

	bool fills = best.fills && !best.forced && config.initializer_wrap == FILL;
	sz piece_start = 0;
	sz piece_indent = 0;
	sz piece_pad = pad;
	bool first = true;
	bool has_line = false;
	sz line_start;
	sz line_end;
	sz line_indent;
	sz line_pad;
	for (sz k = 0; k <= marks.len; k++)
	{
		if (k < marks.len && (marks[k].wrap.group != group || marks[k].wrap.is_anchor)) continue;
		sz piece_end = k < marks.len ? marks[k].offset : text.len;
		String piece = text[piece_start:piece_end - piece_start];
		sz from = piece_start + piece.len - piece.trim_left(" \t").len;
		sz to = from + piece.trim(" \t").len;
		if (to > from)
		{
			bool joins = has_line && fills && piece_indent && line_indent && fits_line(text[line_start:to - line_start], config.indent_columns(level + line_indent) + line_pad, config);
			foreach (mark : marks)
			{
				if (joins && mark.wrap.forced && mark.wrap.group != group && mark.offset >= line_start && mark.offset < to) joins = false;
			}
			if (joins)
			{
				line_end = to;
			}
			else
			{
				if (has_line) append_piece(out, text, line_start, line_end, level + line_indent, line_pad, group, marks, &first, config);
				has_line = true;
				line_start = from;
				line_end = to;
				line_indent = piece_indent;
				line_pad = piece_pad;
			}
		}
		if (k < marks.len)
		{
			piece_start = marks[k].offset;
			piece_indent = marks[k].wrap.indent;
			piece_pad = pad;
			if (align_col)
			{
				piece_indent = 0;
				piece_pad = align_col - config.indent_columns(level);
			}
		}
	}
	if (has_line) append_piece(out, text, line_start, line_end, level + line_indent, line_pad, group, marks, &first, config);
}

<*
 `text` with every line longer than max_line_length broken at the wrap
 points of `marks`, whose offsets are into `text`, in order. A line goes
 on past the `verbatim_newlines`, inside raw strings and block comments.
*>
fn String wrap_lines(Allocator allocator, String text, WrapMark[] marks, sz[] verbatim_newlines, FormatConfig config)
{
	DString out;
	out.init(allocator, text.len + 64);
	sz next_mark = 0;
	sz next_verbatim = 0;
	sz line_start = 0;
	while (true)
	{
		sz line_end = text.index_of_char_from('\n', line_start) ?? text.len;
		while (next_verbatim < verbatim_newlines.len && verbatim_newlines[next_verbatim] < line_end) next_verbatim++;
		while (next_verbatim < verbatim_newlines.len && verbatim_newlines[next_verbatim] == line_end)
		{
			next_verbatim++;
			line_end = text.index_of_char_from('\n', line_end + 1) ?? text.len;
		}
		String line = text[line_start:line_end - line_start];
		sz first_mark = next_mark;
		while (next_mark < marks.len && marks[next_mark].offset < line_end) next_mark++;
		if (first_mark == next_mark)
		{
			out.append(line);
		}
		else
		{
			sz indent_len = 0;
			char indent_char = config.use_tabs ? '\t' : ' ';
			while (indent_len < line.len && line[indent_len] == indent_char) indent_len++;
			sz level = config.use_tabs ? indent_len : indent_len / max(config.indent_width, (sz)1);
			List{WrapMark} local;
			local.tinit();
			foreach (mark : marks[first_mark:next_mark - first_mark])
			{
				if (mark.offset > line_start + indent_len || mark.wrap.is_anchor) local.push({ mark.offset - line_start - indent_len, mark.wrap });
			}
			append_wrapped(&out, line[indent_len..], level, 0, local.array_view(), config);
		}
		if (line_end >= text.len) break;
		out.append_char('\n');
		line_start = line_end + 1;
	}
	return out.str_view();
}

struct LineSpan @local
{
	sz start;
	sz content;
	sz end;
	sz indent_cols;
}

struct Insertion @local
{
	sz offset;
	sz count;
}

<*
 Pads `text` so that, in each run of consecutive declaration lines,
 the `=` (align_assignments) and trailing comments (align_comments)
 line up, and so do the bodies of consecutive one-line cases
 (align_case_bodies). Shifts `wraps` and `verbatim_newlines` to the
 padded text.
*>
fn String align_lines(Allocator allocator, String text, AlignMark[] aligns, List{WrapMark}* wraps, List{sz}* verbatim_newlines, FormatConfig config)
{
	List{LineSpan} lines;
	lines.tinit();
	sz line_start = 0;
	while (true)
	{
		sz line_end = text.index_of_char_from('\n', line_start) ?? text.len;
		sz content = line_start;
		sz cols = 0;
		while (content < line_end && (text[content] == '\t' || text[content] == ' '))
		{
			cols += text[content] == '\t' ? config.tab_size : 1;
			content++;
		}
		lines.push({ line_start, content, line_end, cols });
		if (line_end >= text.len) break;
		line_start = line_end + 1;
	}

	AlignMark[][] by_line = alloc::new_array(tmem, AlignMark[], lines.len());
	sz first_mark = 0;
	foreach (k, span : lines)
	{
		sz end_mark = first_mark;
		while (end_mark < aligns.len && (aligns[end_mark].offset <= span.end || k + 1 == lines.len())) end_mark++;
		by_line[k] = aligns[first_mark:end_mark - first_mark];
		first_mark = end_mark;
	}

	List{Insertion} inserts;
	inserts.tinit();
	align_declarations(text, lines.array_view(), by_line, &inserts, config);
	if (config.align_case_bodies) align_case_bodies(text, lines.array_view(), by_line, &inserts);
	if (!inserts.len()) return text;

	quicksort(inserts.array_view(), fn int(Insertion a, Insertion b) => a.offset < b.offset ? -1 : a.offset > b.offset ? 1 : 0);
	DString out;
	out.init(allocator, text.len + 64);
	sz copied = 0;
	foreach (insert : inserts)
	{
		out.append(text[copied:insert.offset - copied]);
		out.append_char_repeat(' ', insert.count);
		copied = insert.offset;
	}
	out.append(text[copied..]);

	sz next = 0;
	sz shift = 0;
	foreach (&mark : wraps.array_view())
	{
		while (next < inserts.len() && inserts[next].offset <= mark.offset) shift += inserts[next++].count;
		mark.offset += shift;
	}
	next = 0;
	shift = 0;
	foreach (&newline : verbatim_newlines.array_view())
	{
		while (next < inserts.len() && inserts[next].offset <= *newline) shift += inserts[next++].count;
		*newline += shift;
	}
	return out.str_view();
}

<*
 Alignment never pushes a column past this.
*>
const sz ALIGN_MAX_COLUMN = 80;

<*
 Offset right after the text of `span` before `offset`, trailing spaces aside.
*>
fn sz code_end_before(String text, LineSpan span, sz offset) @local => span.content + text[span.content:offset - span.content].trim_right().len;

<*
 Column of `offset`, a position in `span`.
*>
fn sz column_of(String text, LineSpan span, sz offset) @local => span.indent_cols + text[span.content:offset - span.content].utf8_codepoints();

<*
 Column right after the text of `span` before `offset`, trailing spaces aside.
*>
fn sz column_before(String text, LineSpan span, sz offset) @local => column_of(text, span, code_end_before(text, span, offset));

fn AlignMark? find_align(AlignMark[] marks, AlignKind kind) @local
{
	foreach (mark : marks)
	{
		if (mark.kind == kind || (kind == ASSIGN && mark.kind == ASSIGN_CALL)) return mark;
	}
	return NOT_FOUND~;
}

fn bool starts_declaration(LineSpan[] lines, AlignMark[][] by_line, sz line) @local
{
	return (find_align(by_line[line], DECL_START).offset ?? -1) == lines[line].content;
}

<*
 The line where the declaration starting on `line` ends, past the
 declarations nested in it.
*>
fn sz declaration_end(AlignMark[][] by_line, sz line) @local
{
	sz depth = 0;
	for (sz i = line; i < by_line.len; i++)
	{
		foreach (mark : by_line[i])
		{
			if (mark.kind == DECL_START) depth++;
			if (mark.kind == DECL_END && !--depth) return i;
		}
	}
	return line;
}

struct RunEntry @local
{
	sz line;
	sz end;
	bool is_declaration;
}

fn void align_declarations(String text, LineSpan[] lines, AlignMark[][] by_line, List{Insertion}* inserts, FormatConfig config) @local
{
	List{RunEntry} run;
	run.tinit();
	bool[] in_run = alloc::new_array(tmem, bool, lines.len);
	for (sz k = 0; k < lines.len; k++)
	{
		if (in_run[k] || !starts_declaration(lines, by_line, k)) continue;
		run.clear();
		sz i = k;
		while (i < lines.len && lines[i].content != lines[i].end)
		{
			if (starts_declaration(lines, by_line, i))
			{
				sz end = declaration_end(by_line, i);
				run.push({ i, end, true });
				in_run[i] = true;
				i = end + 1;
				continue;
			}
			if (!text[lines[i].content:lines[i].end - lines[i].content].starts_with("//")) break;
			run.push({ i, i, false });
			in_run[i] = true;
			i++;
		}

		sz max_op_col = 0;
		bool negatives = false;
		if (config.align_assignments)
		{
			foreach (entry : run)
			{
				if (!entry.is_declaration) continue;
				AlignMark? op = find_align(by_line[entry.line], ASSIGN);
				if (catch op) continue;
				max_op_col = max(max_op_col, column_before(text, lines[entry.line], op.offset));
				if (text[op.offset] == '=' && text[op.offset + 1..].trim_left().starts_with("-")) negatives = true;
			}
			if (max_op_col > ALIGN_MAX_COLUMN) max_op_col = 0;
			foreach (entry : run)
			{
				if (!max_op_col || !config.max_line_length) break;
				if (!entry.is_declaration) continue;
				AlignMark? op = find_align(by_line[entry.line], ASSIGN_CALL);
				if (catch op) continue;
				if (op.kind != ASSIGN_CALL) continue;
				LineSpan span = lines[entry.line];
				sz op_col = column_before(text, span, op.offset);
				sz code_end = span.end;
				if (try comment = find_align(by_line[entry.line], TRAILING_COMMENT)) code_end = comment.offset;
				sz line_col = column_of(text, span, code_end);
				if (max_op_col > op_col && line_col <= config.max_line_length && line_col + max_op_col - op_col > config.max_line_length) max_op_col = 0;
			}
		}

		sz[] pads = alloc::new_array(tmem, sz, run.len());
		foreach (index, entry : run)
		{
			if (!max_op_col || !entry.is_declaration) continue;
			AlignMark? op = find_align(by_line[entry.line], ASSIGN);
			if (catch op) continue;
			LineSpan span = lines[entry.line];
			sz col = column_before(text, span, op.offset);
			if (max_op_col > col)
			{
				inserts.push({ code_end_before(text, span, op.offset), max_op_col - col });
				pads[index] += max_op_col - col;
			}
			if (negatives && text[op.offset] == '=')
			{
				sz value = op.offset + 1;
				while (value < span.end && text[value] == ' ') value++;
				if (value < span.end && text[value] != '-')
				{
					inserts.push({ value, 1 });
					pads[index]++;
				}
			}
		}

		if (!config.align_comments) continue;
		sz[] comment_cols = alloc::new_array(tmem, sz, run.len());
		sz max_comment_col = 0;
		foreach (index, entry : run)
		{
			if (!entry.is_declaration) continue;
			AlignMark? comment = find_align(by_line[entry.end], TRAILING_COMMENT);
			if (catch comment) continue;
			LineSpan span = lines[entry.end];
			comment_cols[index] = column_of(text, span, comment.offset) + (entry.end == entry.line ? pads[index] : 0);
			max_comment_col = max(max_comment_col, comment_cols[index]);
		}
		if (!max_comment_col) continue;
		bool follows_comment = false;
		foreach (index, entry : run)
		{
			LineSpan span = lines[entry.end];
			if (!entry.is_declaration)
			{
				sz target = max_comment_col + config.spaces_before_trailing_comment;
				if (follows_comment && target > span.indent_cols) inserts.push({ span.content, target - span.indent_cols });
				continue;
			}
			AlignMark? comment = find_align(by_line[entry.end], TRAILING_COMMENT);
			follows_comment = @ok(comment);
			if (catch comment) continue;
			if (max_comment_col > comment_cols[index]) inserts.push({ comment.offset, max_comment_col - comment_cols[index] });
		}
	}
}

const sz CASE_ALIGN_MAX_PADDING = 32;

fn void align_case_bodies(String text, LineSpan[] lines, AlignMark[][] by_line, List{Insertion}* inserts) @local
{
	sz k = 0;
	while (k < lines.len)
	{
		if (!@ok(find_align(by_line[k], CASE_BODY))) { k++; continue; }
		sz run_end = k + 1;
		while (run_end < lines.len && @ok(find_align(by_line[run_end], CASE_BODY))) run_end++;
		if (run_end - k >= 2)
		{
			sz max_col = 0;
			sz min_col = sz::max;
			for (sz i = k; i < run_end; i++)
			{
				sz col = column_before(text, lines[i], find_align(by_line[i], CASE_BODY).offset!!);
				max_col = max(max_col, col);
				min_col = min(min_col, col);
			}
			if (max_col - min_col <= CASE_ALIGN_MAX_PADDING && max_col <= ALIGN_MAX_COLUMN)
			{
				for (sz i = k; i < run_end; i++)
				{
					sz body = find_align(by_line[i], CASE_BODY).offset!!;
					sz col = column_before(text, lines[i], body);
					if (max_col > col) inserts.push({ body, max_col - col });
				}
			}
		}
		k = run_end;
	}
}
