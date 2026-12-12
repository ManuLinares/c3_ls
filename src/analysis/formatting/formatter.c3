module lsp::analysis::formatting;
import analyzer, lsp, uri, std::collections::list, std::io;

enum GroupKind : char
{
	INLINE_INIT,
	MULTILINE_INIT,
	PAREN,
	GENERIC,
	BLOCK,
	EMPTY_BLOCK,
	ENUM_BLOCK,
	SWITCH_BLOCK,
}

<*
 An open `(` or `{`.
*>
struct Group
{
	GroupKind kind;
	bool exploded;
	bool indented;
	bool joins_lines;
	bool keeps_lines;
}

<*
 How a `(` or `{` lays out its items.
*>
bitstruct GroupShape : char
{
	<* Each item on its own line, as the group holds a line comment. *>
	bool exploded;
}

struct WrapMark
{
	sz offset;
	WrapPoint wrap;
}

enum AlignKind : char
{
	DECL_START,
	ASSIGN,
	ASSIGN_CALL,
	TRAILING_COMMENT,
	CASE_BODY,
	DECL_END,
}

<*
 A place in the output that alignment may pad.
*>
struct AlignMark
{
	sz offset;
	AlignKind kind;
}

struct FormatterContext
{
	String buffer;
	FormatConfig config;
	DString out;
	Token[] tokens;
	TokenSyntax syntax;
	<* Line breaks come from the source, as hover shows code as written. *>
	bool keep_lines;
	List{WrapMark} wrap_marks;
	List{AlignMark} align_marks;
	<* Output offsets of the newlines inside raw strings and block comments. *>
	List{sz} verbatim_newlines;
	bool case_body_next;
	sz token_idx;
	int indent_level;
	int paren_depth;
	int bracket_depth;
	bool in_case_body;
	List{bool} enclosing_switch_in_case_body;
	<* Shape of each `(` and `{`, from the token at `shapes_base` on. *>
	GroupShape[] shapes;
	sz shapes_base;
	List{Group} groups;
	bool at_line_start;
	bool single_line;
	bool in_contract;
	sz contract_start;
	int consecutive_newlines;
	sz disabled_out_start;
	sz disabled_source_start;
	bool disabled;
	Token prev_prev_token;
	Token prev_token;
	Token curr_token;
	Token next_token;
}

<*
 The innermost open `(` or `{`.
*>
fn Group FormatterContext.group(&self) => self.groups.last() ?? {};

fn GroupShape FormatterContext.shape(&self, sz index) => index >= self.shapes_base && index - self.shapes_base < self.shapes.len ? self.shapes[index - self.shapes_base] : {};

<*
 The `(` and `{` of `tokens` that put each item on its own line are
 those holding a line comment, and those holding such a group outside
 a block.
*>
fn GroupShape[] group_shapes(Token[] tokens)
{
	GroupShape[] shapes = alloc::new_array(tmem, GroupShape, tokens.len);
	bool[] is_block = alloc::new_array(tmem, bool, tokens.len);
	List{sz} open;
	open.tinit();
	foreach (i, tok : tokens)
	{
		switch (tok.kind)
		{
			case LINE_COMMENT:
				if (open.len()) shapes[open.last()!!].exploded = true;
				continue;
			case BLOCK_COMMENT:
				continue;
			case LPAREN:
			case LBRACE:
				open.push(i);
			case EOS:
				if (open.len()) is_block[open.last()!!] = true;
			case RPAREN:
			case RBRACE:
				if (!open.len()) break;
				sz opener = open.pop()!!;
				if (shapes[opener].exploded && !is_block[opener] && open.len()) shapes[open.last()!!].exploded = true;
			default:
				break;
		}
	}
	return shapes;
}

fn TokenKind next_code_kind(Token[] tokens, sz index)
{
	for (sz n = index + 1; n < tokens.len; n++)
	{
		if (tokens[n].kind != LINE_COMMENT && tokens[n].kind != BLOCK_COMMENT) return tokens[n].kind;
	}
	return EOF;
}

fn bool is_case_label(TokenKind kind) => kind == CASE || kind == DEFAULT || kind == CT_CASE || kind == CT_DEFAULT;

<*
 Whether writing `next` right after `prev` would lex as another token,
 as `- -x` would become `--x`.
*>
fn bool would_merge(Token prev, Token next)
{
	if (!prev.value.len || !next.value.len) return false;
	char last = prev.value[^1];
	char first = next.value[0];
	if (last != first && !(last == '&' && first == '&')) return false;
	switch (first)
	{
		case '+':
		case '-':
		case '&':
		case '|':
		case '<':
		case '>':
		case '=':
		case '!':
		case '?':
		case ':':
		case '.':
			return prev.kind != STRING_LITERAL && next.kind != STRING_LITERAL;
		default:
			return false;
	}
}

fn bool comment_follows(Token tok, Token next) => (next.kind == LINE_COMMENT || next.kind == BLOCK_COMMENT) && next.range.start.line == tok.range.end.line;

fn bool is_word_token(TokenKind k)
{
	if (k.is_keyword() || k.is_base_type() || k.is_identifier() || k.is_int_literal() || k.is_float_literal())
	{
		return true;
	}
	switch (k)
	{
		case CT_FOR:
		case CT_IF:
		case CT_ELSE:
		case CT_ENDIF:
		case CT_ENDFOR:
		case CT_FOREACH:
		case CT_ENDFOREACH:
		case CT_SWITCH:
		case CT_ENDSWITCH:
		case CT_CASE:
		case CT_DEFAULT:
		case CT_ASSERT:
		case CT_ECHO:
		case CT_ERROR:
		case CT_EVAL:
		case CT_STRINGIFY:
		case CT_TYPEOF:
		case CT_TYPEFROM:
		case CT_VAARG:
		case CT_FEATURE:
		case CT_FEATDEF:
		case STRING_LITERAL:
		case CHAR_LITERAL:
		case BYTES_LITERAL:
		case TRUE:
		case FALSE:
		case NULL:
			return true;
		default:
			return false;
	}
}

fn bool is_strictly_binary_operator(TokenKind kind)
{
	switch (kind)
	{
		case DIV:
		case MOD:
		case BIT_OR:
		case EQ:
		case EQEQ:
		case NOT_EQUAL:
		case LESS_EQ:
		case GREATER_EQ:
		case OR:
		case AND:
		case PLUS_ASSIGN:
		case MINUS_ASSIGN:
		case MULT_ASSIGN:
		case DIV_ASSIGN:
		case MOD_ASSIGN:
		case BIT_AND_ASSIGN:
		case BIT_OR_ASSIGN:
		case BIT_XOR_ASSIGN:
		case LSHIFT_ASSIGN:
		case RSHIFT_ASSIGN:
		case LSHIFT:
		case RSHIFT:
		case IMPLIES:
		case ARROW:
		case ELVIS:
		case QUESTQUEST:
		case CT_CONCAT_OP:
		case CT_CONCAT_ASSIGN:
		case CT_AND_OP:
		case CT_OR_OP:
		case CT_TERNARY:
			return true;
		default:
			return false;
	}
}

fn bool is_type_name_token(TokenKind k)
{
	if (k.is_base_type()) return true;
	switch (k)
	{
		case TYPE_IDENT:
		case CT_TYPE_IDENT:
		case CT_TYPEOF:
		case CT_TYPEFROM:
			return true;
		default:
			return false;
	}
}

fn bool is_type_ending_token(TokenKind k)
{
	if (is_type_name_token(k)) return true;
	switch (k)
	{
		case RBRACKET:
		case RVEC:
		case ASTERISK:
			return true;
		default:
			return false;
	}
}

fn bool is_control_or_statement_keyword(TokenKind k)
{
	switch (k)
	{
		case IF:
		case WHILE:
		case FOR:
		case FOREACH:
		case FOREACH_R:
		case SWITCH:
		case RETURN:
		case CASE:
		case DEFAULT:
		case CATCH:
		case TRY:
		case DEFER:
		case CT_IF:
		case CT_FOR:
		case CT_FOREACH:
		case CT_SWITCH:
		case CT_CASE:
		case CT_DEFAULT:
		case CT_ELSE:
			return true;
		default:
			return false;
	}
}

fn bool is_assignment_operator(TokenKind k)
{
	switch (k)
	{
		case EQ:
		case PLUS_ASSIGN:
		case MINUS_ASSIGN:
		case MULT_ASSIGN:
		case DIV_ASSIGN:
		case MOD_ASSIGN:
		case BIT_AND_ASSIGN:
		case BIT_OR_ASSIGN:
		case BIT_XOR_ASSIGN:
		case LSHIFT_ASSIGN:
		case RSHIFT_ASSIGN:
		case CT_CONCAT_ASSIGN:
			return true;
		default:
			return false;
	}
}

fn bool is_expr_operand_end(TokenKind k)
{
	if (is_word_token(k)) return true;
	switch (k)
	{
		case RPAREN:
		case RBRACKET:
		case RVEC:
		case RBRACE:
			return true;
		default:
			return false;
	}
}

<*
 Whether the comment `tok` is the directive `// name` or `/* name */`.
*>
fn bool is_directive(Token tok, String name)
{
	return tok.value.trim().strip_prefix("//").strip_prefix("/*").strip_suffix("*/").trim().starts_with(name);
}

<*
 Starts copying the source after the comment `tok` as written.
 @param [&inout] ctx
*>
fn void pause_after(FormatterContext* ctx, Token tok)
{
	ctx.disabled = true;
	ctx.disabled_out_start = ctx.out.len();
	ctx.disabled_source_start = utils::token_offset(ctx.buffer, tok) + tok.value.trim_right("\r\n").len;
}

<*
 Replaces what was formatted since `pause_after` with the source up to
 `source_end`, without the indentation and line break before it.
 @param [&inout] ctx
*>
fn void resume_at(FormatterContext* ctx, sz source_end)
{
	String raw = ctx.buffer[ctx.disabled_source_start:source_end - ctx.disabled_source_start].trim_right(" \t");
	raw = raw.strip_suffix("\n").strip_suffix("\r");
	ctx.out.chop(ctx.disabled_out_start);
	while (ctx.wrap_marks.len() && ctx.wrap_marks.last()!!.offset >= ctx.disabled_out_start) (void)ctx.wrap_marks.pop();
	while (ctx.align_marks.len() && ctx.align_marks.last()!!.offset >= ctx.disabled_out_start) (void)ctx.align_marks.pop();
	while (ctx.verbatim_newlines.len() && ctx.verbatim_newlines.last()!! >= ctx.disabled_out_start) (void)ctx.verbatim_newlines.pop();
	ctx.out.append(raw);
	ctx.disabled = false;
	ctx.consecutive_newlines = 0;
	ctx.at_line_start = false;
}

<*
 Appends `text`, a token kept as written, noting the newlines in it.
*>
fn void append_verbatim(FormatterContext* ctx, String text)
{
	foreach (i, c : text)
	{
		if (c == '\n') ctx.verbatim_newlines.push(ctx.out.len() + i);
	}
	ctx.out.append(text);
}

fn bool is_contract_start(Token[] tokens, sz index) => tokens[index].value.starts_with("@") && tokens[index].range.start.line > tokens[index - 1].range.end.line;

<*
 Starts a new line of a doc comment holding `text`, after a space when
 it is prose, or a blank line.
 @param [&inout] ctx
*>
fn void doc_line(FormatterContext* ctx, String text, bool prose = false)
{
	ctx.out.append_char('\n');
	ctx.at_line_start = true;
	if (!text.len) return;
	indent(ctx);
	if (prose) ctx.out.append_char(' ');
	ctx.out.append(text);
}

<*
 Appends the prose of a doc comment whose `<*` line is indented with
 `base_indent`. Lines indented by one space are prose: each gets one
 space and is wrapped at max_line_length, never before a word starting
 with `@`, which would start a contract. Lines indented further, or
 with a tab, are kept as written.
 @param [&inout] ctx
*>
fn void format_doc_prose(FormatterContext* ctx, String[] lines, String base_indent)
{
	sz indent_cols = ctx.config.indent_columns(ctx.indent_level);
	sz width = ctx.config.max_line_length > indent_cols + 1 ? ctx.config.max_line_length - indent_cols - 1 : 0;
	foreach (raw_line : lines)
	{
		String line = raw_line.trim();
		if (!line.len)
		{
			doc_line(ctx, "");
			continue;
		}
		String rest = raw_line.starts_with(base_indent) ? raw_line[base_indent.len..] : line;
		bool is_code = rest.len > 1 && (rest[0] == '\t' || (rest[0] == ' ' && (rest[1] == ' ' || rest[1] == '\t')));
		if (is_code)
		{
			doc_line(ctx, rest.trim_right());
			continue;
		}
		if (!width || line.utf8_codepoints() <= width)
		{
			doc_line(ctx, line, prose: true);
			continue;
		}
		DString wrapped;
		wrapped.tinit();
		foreach (word : line.tsplit(" "))
		{
			if (!word.len) continue;
			if (wrapped.len() && word[0] != '@' && wrapped.str_view().utf8_codepoints() + 1 + word.utf8_codepoints() > width)
			{
				doc_line(ctx, wrapped.str_view(), prose: true);
				wrapped.clear();
			}
			if (wrapped.len()) wrapped.append_char(' ');
			wrapped.append(word);
		}
		if (wrapped.len()) doc_line(ctx, wrapped.str_view(), prose: true);
	}
}

<*
 A contract line of a doc comment: `text` is `head` followed by the
 description `literals`.
*>
struct DocContract
{
	String text;
	String head;
	Token[] literals;
	Range range;
}

fn bool is_quoted_string(Token tok) => tok.kind == STRING_LITERAL && tok.value.starts_with("\"");

<*
 Bytes of the string literal contents `content` to put in a literal of at
 most `width` columns: all of it, or up to a space, or when no space fits,
 its first word.
*>
fn sz literal_cut(String content, sz width) @local
{
	if (content.utf8_codepoints() + 2 <= width) return content.len;
	sz cut;
	sz cols;
	for (sz end = 1; end < content.len; end++)
	{
		if ((content[end - 1] & 0xC0) != 0x80) cols++;
		if (cols + 2 > width) break;
		if (content[end - 1] == ' ' && (end < 2 || content[end - 2] != '\\')) cut = end;
	}
	if (cut) return cut;
	if (try space = content.index_of_char(' ')) return space + 1;
	return content.len;
}

<*
 Appends `contract` on a new line. When it is longer than max_line_length,
 each description literal goes on its own line, cut after spaces to fit.
 Continuation lines align under the first literal with align_string_concat,
 else they are indented one level.
 @param [&inout] ctx
*>
fn void format_contract(FormatterContext* ctx, DocContract contract)
{
	sz max = ctx.config.max_line_length;
	sz prefix = ctx.config.indent_columns(ctx.indent_level) + 1;
	if (!contract.literals.len || !max || prefix + contract.text.utf8_codepoints() <= max)
	{
		doc_line(ctx, contract.text, prose: true);
		return;
	}
	sz head_cols = contract.head.utf8_codepoints();
	sz head_room = max > prefix + head_cols + 1 ? max - prefix - head_cols - 1 : 0;
	String first_content = contract.literals[0].value[1..^2];
	bool on_head_line = first_content[:literal_cut(first_content, head_room)].utf8_codepoints() + 2 <= head_room;
	sz continuation = on_head_line && ctx.config.align_string_concat ? head_cols + 1 : ctx.config.indent_columns(1);
	sz room = max > prefix + continuation ? max - prefix - continuation : 0;
	doc_line(ctx, contract.head, prose: true);
	bool same_line = on_head_line;
	foreach (literal : contract.literals)
	{
		String content = literal.value[1..^2];
		do
		{
			sz cut = literal_cut(content, same_line ? head_room : room);
			if (same_line)
			{
				ctx.out.append_char(' ');
			}
			else
			{
				doc_line(ctx, "");
				indent(ctx);
				ctx.out.append_char(' ');
				if (on_head_line && ctx.config.align_string_concat)
				{
					ctx.out.append_char_repeat(' ', continuation);
				}
				else
				{
					append_indent(&ctx.out, 1, ctx.config);
				}
			}
			ctx.out.appendf("\"%s\"", content[:cut]);
			content = content[cut..];
			same_line = false;
		}
		while (content.len);
	}
}

<*
 Appends the doc comment whose opening and closing tokens are at `first` and `last`.
 @param [&inout] ctx
 @require first >= 0
*>
fn void format_doc(FormatterContext* ctx, sz first, sz last)
{
	Token[] tokens = ctx.tokens;
	sz contract_start = first + 1;
	String[] prose_lines;
	int prose_end_line = tokens[first].range.start.line;
	if (contract_start < last && tokens[contract_start].kind == DOCS_TEXT)
	{
		Token text = tokens[contract_start++];
		prose_lines = text.value.tsplit("\n");
		sz start = 0;
		while (start < prose_lines.len && !prose_lines[start].trim().len) start++;
		sz end = prose_lines.len;
		while (end > start && !prose_lines[end - 1].trim().len) end--;
		prose_end_line = text.range.start.line + (int)end - 1;
		prose_lines = prose_lines[start:end - start];
	}

	List{DocContract} contracts;
	contracts.tinit();
	sz i = contract_start;
	while (i < last)
	{
		sz next = i + 1;
		while (next < last && !is_contract_start(tokens, next)) next++;
		sz literals = next;
		while (literals - 1 > i && is_quoted_string(tokens[literals - 1])) literals--;
		if (literals > i + 1 && tokens[literals - 1].kind != COLON) literals = next;
		contracts.push({
			.text = format_tokens_range(tmem, ctx.buffer, tokens, i, next - 1, ctx.config, true, ctx.syntax, contract: true).trim(),
			.head = literals < next ? format_tokens_range(tmem, ctx.buffer, tokens, i, literals - 1, ctx.config, true, ctx.syntax, contract: true).trim() : "",
			.literals = tokens[literals:next - literals],
			.range = { tokens[i].range.start, tokens[next - 1].range.end },
		});
		i = next;
	}

	bool single_line = tokens[first].range.start.line == tokens[last].range.end.line;
	if (single_line)
	{
		DString line;
		line.tinit();
		line.append("<*");
		foreach (prose : prose_lines) line.appendf(" %s", prose.trim());
		foreach (contract : contracts) line.appendf(" %s", contract.text);
		line.append(" *>");
		if (!ctx.config.max_line_length || ctx.config.indent_columns(ctx.indent_level) + line.str_view().utf8_codepoints() <= ctx.config.max_line_length)
		{
			ctx.out.append(line.str_view());
			return;
		}
	}

	sz doc_offset = utils::token_offset(ctx.buffer, tokens[first]);
	sz line_start = doc_offset;
	while (line_start > 0 && ctx.buffer[line_start - 1] != '\n') line_start--;
	String base_indent = ctx.buffer[line_start:doc_offset - line_start];
	if (base_indent.trim().len) base_indent = "";
	ctx.out.append("<*");
	format_doc_prose(ctx, prose_lines, base_indent);
	int previous_end = prose_end_line;
	foreach (index, contract : contracts)
	{
		int max_blank = index == 0 && prose_lines.len ? 1 : (int)ctx.config.max_blank_line_between_statements;
		int blank = min(contract.range.start.line - previous_end - 1, max_blank);
		if (index == 0 && !prose_lines.len) blank = 0;
		for (int b = 0; b < blank; b++) doc_line(ctx, "");
		format_contract(ctx, contract);
		previous_end = contract.range.end.line;
	}
	doc_line(ctx, "*>");
}

fn void indent(FormatterContext* ctx)
{
	if (!ctx.at_line_start) return;
	append_indent(&ctx.out, ctx.indent_level, ctx.config);
	ctx.at_line_start = false;
}

fn void shift_prev(FormatterContext* ctx, Token tok)
{
	ctx.prev_prev_token = ctx.prev_token;
	ctx.prev_token = tok;
}

fn void dedent(FormatterContext* ctx)
{
	if (ctx.indent_level > 0) ctx.indent_level--;
}

fn void newline(FormatterContext* ctx, int count = 1)
{
	if (ctx.single_line) return;
	int max_newlines = (int)ctx.config.max_blank_line_between_statements + 1;
	int to_emit = count;
	if (ctx.consecutive_newlines + count > max_newlines)
	{
		to_emit = max_newlines - ctx.consecutive_newlines;
	}
	if (to_emit <= 0) return;
	ctx.out.append_char_repeat('\n', to_emit);
	ctx.consecutive_newlines += to_emit;
	ctx.at_line_start = true;
}

fn void end_line(FormatterContext* ctx)
{
	if (!ctx.at_line_start) newline(ctx);
}

<*
 Ends the line after the current token unless a comment follows it there.
 @param [&inout] ctx
*>
fn void end_line_before_code(FormatterContext* ctx)
{
	if (!comment_follows(ctx.curr_token, ctx.next_token)) newline(ctx);
}

<*
 Ends the cases of a switch body or `$switch`.
 @param [&inout] ctx
*>
fn void close_switch(FormatterContext* ctx)
{
	if (ctx.in_case_body) dedent(ctx);
	ctx.leave_switch();
	dedent(ctx);
	end_line(ctx);
}

<*
 Source lines from the end of the previous token to the start of `tok`,
 0 for the first one.
*>
fn int lines_since_prev(FormatterContext* ctx, Token tok) => ctx.prev_token.kind != ERROR ? tok.range.start.line - ctx.prev_token.range.end.line : 0;

<*
 Ends the line with `lines - 1` blank lines after it, as far as
 max_blank_line_between_statements allows, counting breaks already made.
 @param [&inout] ctx
*>
fn void break_lines(FormatterContext* ctx, int lines)
{
	newline(ctx, lines - ctx.consecutive_newlines);
}

fn TokenRole FormatterContext.role(&self) => self.syntax.role(self.token_idx);

fn TokenRole FormatterContext.prev_role(&self)
{
	for (sz i = self.token_idx; i > 0; i--)
	{
		TokenKind kind = self.tokens[i - 1].kind;
		if (kind == LINE_COMMENT || kind == BLOCK_COMMENT) continue;
		return self.syntax.role(i - 1);
	}
	return NONE;
}

<*
 Paren and bracket nesting of the current token.
*>
fn int FormatterContext.nesting(&self) @inline => self.paren_depth * 256 + self.bracket_depth;

<*
 Starts the cases of a nested switch, saving the enclosing switch's case state.
*>
fn void FormatterContext.enter_switch(&self)
{
	self.enclosing_switch_in_case_body.push(self.in_case_body);
	self.in_case_body = false;
}

<*
 Ends a switch's cases, restoring the enclosing switch's case state.
*>
fn void FormatterContext.leave_switch(&self)
{
	self.in_case_body = self.enclosing_switch_in_case_body.pop() ?? false;
}

fn bool should_space_between(FormatterContext* ctx, TokenKind prev, TokenKind curr)
{
	if (ctx.at_line_start) return false;
	// What an unexpected character means is unknown, so keep the source spacing around it.
	if (prev == ERROR || curr == ERROR) return ctx.prev_token.range.end != ctx.curr_token.range.start;
	if (prev == BLOCK_COMMENT) return ctx.prev_token.range.end != ctx.curr_token.range.start;
	if (prev == ELLIPSIS) return is_type_ending_token(ctx.prev_prev_token.kind) && is_word_token(curr);
	TokenRole prev_role = ctx.prev_role();
	TokenRole curr_role = ctx.role();
	if (curr_role == POINTER_STAR) return false;
	if (prev_role == POINTER_STAR)
	{
		switch (curr)
		{
			case ASTERISK:
			case QUESTION:
			case BANG:
			case RPAREN:
			case RBRACKET:
			case RBRACE:
			case LBRACKET:
			case LVEC:
			case RVEC:
			case COMMA:
			case EOS:
			case GREATER:
			case DOT:
			case SCOPE:
				return false;
			default:
				return true;
		}
	}
	if (curr_role == SLICE_COLON || prev_role == SLICE_COLON) return false;
	bool operand_follows = is_word_token(curr) || curr == LPAREN || curr == LBRACKET || curr == LBRACE || curr == BUILTIN || curr_role == UNARY_OP;
	if (prev_role == UNARY_OP && operand_follows) return false;
	if (ctx.in_contract)
	{
		if (ctx.token_idx == ctx.contract_start + 1) return curr != QUESTION;
		bool closes_params = ctx.tokens[ctx.contract_start + 1].kind == LBRACKET && ctx.token_idx - 1 == matching_close(ctx.tokens, ctx.contract_start + 1);
		if (closes_params) return true;
		if (curr == COLON && ctx.nesting() == 0 && curr_role != TERNARY_COLON) return true;
	}
	switch (curr)
	{
		case COMMA:
		case EOS:
		case RPAREN:
		case RBRACKET:
		case RVEC:
		case SCOPE:
			return false;
		case DOT:
			if (prev == LBRACE || prev == COMMA) return true;
			return false;
		default:
			break;
	}
	switch (prev)
	{
		case DOT:
		case SCOPE:
		case LPAREN:
		case LBRACKET:
		case LVEC:
			return false;
		default:
			break;
	}
	if (is_control_or_statement_keyword(prev))
	{
		if (curr == EOS || curr == COLON) return false;
		return true;
	}
	if (is_strictly_binary_operator(prev) || is_assignment_operator(prev))
	{
		return true;
	}
	if (curr_role == DECL_GENERIC_OPEN) return true;
	if (prev_role == DECL_GENERIC_OPEN || curr_role == DECL_GENERIC_CLOSE) return false;
	if (prev_role == DECL_GENERIC_CLOSE && (is_word_token(curr) || is_assignment_operator(curr) || curr == LBRACE || curr == LPAREN)) return true;
	if (curr == LESS || curr == GREATER)
	{
		if (is_expr_operand_end(prev))
		{
			return true;
		}
	}
	if ((prev == LESS || prev == GREATER) && prev_role != DECL_GENERIC_OPEN && prev_role != DECL_GENERIC_CLOSE) return true;
	if (prev == BUILTIN) return false;
	if (curr == BUILTIN)
	{
		if (prev == RETURN || is_word_token(prev) || is_strictly_binary_operator(prev) || prev == COMMA) return true;
		return false;
	}
	if (prev == RBRACKET && curr == EQ && ctx.prev_prev_token.kind == LBRACKET)
	{
		return false;
	}
	if (curr == BIT_NOT)
	{
		if (prev == CONST_IDENT || prev == IDENT || prev == SCOPE || prev == RBRACE || prev == RPAREN || prev == RBRACKET)
		{
			return false;
		}
	}
	if (prev == BIT_NOT)
	{
		if (curr == BANG || curr == BANGBANG || curr == EOS || curr == COMMA || curr == RPAREN || curr == RBRACKET || curr == RBRACE)
		{
			return false;
		}
	}
	if (curr == BANG || curr == BANGBANG)
	{
		if (prev == BIT_NOT || prev == IDENT || prev == CONST_IDENT || prev == RPAREN || prev == RBRACKET)
		{
			return false;
		}
	}
	if (curr_role == TERNARY_QUESTION || prev_role == TERNARY_QUESTION) return true;
	if (curr == QUESTION)
	{
		if (prev == ASTERISK || is_type_ending_token(prev) || prev == RBRACE)
		{
			return false;
		}
		return true;
	}

	if (prev == QUESTION)
	{
		if ((is_type_ending_token(ctx.prev_prev_token.kind) || ctx.prev_prev_token.kind == RBRACE) && is_word_token(curr))
		{
			return true;
		}
		if (is_type_ending_token(ctx.prev_prev_token.kind) || ctx.prev_prev_token.kind == RBRACE)
		{
			return false;
		}
		return true;
	}
	if (prev == RPAREN)
	{
		if (prev_role == CAST_CLOSE) return false;
		if (is_word_token(curr) || is_strictly_binary_operator(curr) || curr == AMP || curr == AND || curr == PLUS || curr == MINUS || curr == ASTERISK) return true;
	}
	bool curr_dual = curr == PLUS || curr == MINUS || curr == ASTERISK || curr == AMP || curr == BIT_XOR;
	bool prev_dual = prev == PLUS || prev == MINUS || prev == ASTERISK || prev == AMP || prev == BIT_XOR;
	if (curr_dual && curr_role != UNARY_OP) return true;
	if (prev_dual && curr != LBRACKET) return true;
	if (curr_role == DECL_PAREN) return true;
	if (curr == LBRACE)
	{
		if (prev == RPAREN && (is_type_ending_token(ctx.prev_prev_token.kind) || ctx.prev_prev_token.kind == RBRACE))
		{
			return false;
		}
		return curr_role != GENERIC_OPEN;
	}

	if (curr == RBRACE) return curr_role != GENERIC_CLOSE && prev != LBRACE;
	if (prev == LBRACE && prev_role != GENERIC_OPEN) return true;
	if (curr == LPAREN)
	{
		if (prev == RBRACE) return false;
		if (prev == COMMA) return true;
		if (prev == RETURN) return true;
		if (prev == COLON) return ctx.bracket_depth == 0;
		if (is_strictly_binary_operator(prev)) return true;
		if (is_control_or_statement_keyword(prev)) return true;
		return false;
	}
	if (curr == COLON)
	{
		if (curr_role == BIT_RANGE_COLON) return true;
		if (curr_role == TERNARY_COLON) return true;
		if (prev == DEFAULT || prev == CT_DEFAULT || prev == CASE || prev == CT_CASE) return false;
		if (curr_role == FOREACH_COLON) return true;
		if (curr_role == CASE_COLON || curr_role == CT_HEADER_COLON || curr_role == CT_SWITCH_COLON) return false;
		if (ctx.bracket_depth > 0)
		{
			if (prev == LBRACKET || ctx.next_token.kind == RBRACKET || ctx.next_token.kind == BIT_XOR) return false;
			return true;
		}
		if (ctx.paren_depth > 0 && (prev == IDENT || prev == CT_IDENT || prev == HASH_IDENT || prev == AT_IDENT))
		{
			return false;
		}
		if (prev == CONST_IDENT) return false;
		return curr_role == BACKING_COLON;
	}

	if (prev == COLON)
	{
		if (curr == COLON || curr == SCOPE) return false;
		if (ctx.bracket_depth > 0)
		{
			if (ctx.prev_prev_token.kind == LBRACKET || curr == BIT_XOR || curr == LPAREN)
			{
				return false;
			}
		}
		return true;
	}

	if (prev == COMMA) return true;

	if (curr == LBRACKET || curr == LVEC) return false;
	if (curr == ELLIPSIS && (prev == LBRACE || prev == COMMA))
	{
		return true;
	}
	if (is_word_token(prev) && is_word_token(curr)) return true;
	if ((prev == RBRACE || prev == RBRACKET || prev == RVEC) && is_word_token(curr))
	{
		return true;
	}

	if (prev == EOS && (ctx.paren_depth > 0 || curr != EOF)) return true;

	if (is_strictly_binary_operator(curr)) return true;
	if (prev == DOCS_END) return true;

	return false;
}

fn String format_tokens_range(
	Allocator output_allocator,
	String full_buffer,
	Token[] tokens,
	sz start_idx,
	sz end_idx,
	FormatConfig config,
	bool single_line = false,
	TokenSyntax syntax = {},
	bool contract = false,
	bool keep_lines = false
)
{
	FormatterContext ctx = {
		.buffer = full_buffer,
		.config = config,
		.tokens = tokens,
		.shapes = group_shapes(tokens[start_idx..min(end_idx, tokens.len - 1)]),
		.shapes_base = start_idx,
		.syntax = syntax,
		.keep_lines = keep_lines,
		.at_line_start = true,
		.single_line = single_line,
		.in_contract = contract,
		.contract_start = start_idx,
	};
	ctx.out.init(output_allocator);
	ctx.wrap_marks.tinit();
	ctx.align_marks.tinit();
	ctx.verbatim_newlines.tinit();
	ctx.groups.tinit();
	ctx.enclosing_switch_in_case_body.tinit();

	for (sz i = start_idx; i <= end_idx && i < tokens.len; i++)
	{
		Token tok = tokens[i];
		if (tok.kind == EOF) break;

		Token next_tok = (i + 1 < tokens.len) ? tokens[i + 1] : (Token){.kind = EOF };

		ctx.curr_token = tok;
		ctx.next_token = next_tok;
		ctx.token_idx = i;
		if (tok.kind == MODULE && !ctx.groups.len())
		{
			ctx.indent_level = 0;
		}

		if (tok.kind == DOCS_START)
		{
			int line_diff = lines_since_prev(&ctx, tok);
			if (line_diff >= 2 || (line_diff == 1 && !ctx.at_line_start)) break_lines(&ctx, line_diff);

			if (ctx.at_line_start) indent(&ctx);

			sz end_doc_idx = i;
			while (end_doc_idx < tokens.len && tokens[end_doc_idx].kind != DOCS_END && tokens[end_doc_idx].kind != EOF)
			{
				end_doc_idx++;
			}

			format_doc(&ctx, i, end_doc_idx);

			ctx.consecutive_newlines = 0;
			newline(&ctx, 1);
			i = end_doc_idx;
			shift_prev(&ctx, tokens[end_doc_idx]);
			continue;
		}

		if (tok.kind == LINE_COMMENT || tok.kind == BLOCK_COMMENT)
		{
			bool is_line = tok.kind == LINE_COMMENT;
			bool stays_inline = !is_line && ctx.group().joins_lines;
			int line_diff = lines_since_prev(&ctx, tok);

			if (ctx.disabled && is_directive(tok, "c3fmt on"))
			{
				resume_at(&ctx, utils::token_offset(ctx.buffer, tok));
				newline(&ctx, 1);
				indent(&ctx);
			}
			else if (line_diff >= 1 && !stays_inline)
			{
				if (line_diff >= 2 || !ctx.at_line_start) break_lines(&ctx, line_diff);
				bool labels_case = ctx.in_case_body && line_diff >= 2 && is_case_label(next_code_kind(tokens, i));
				if (labels_case) dedent(&ctx);
				indent(&ctx);
				if (labels_case) ctx.indent_level++;
			}
			else if (ctx.at_line_start)
			{
				indent(&ctx);
			}
			else if (is_line)
			{
				if (!ctx.disabled) ctx.align_marks.push({ ctx.out.len(), TRAILING_COMMENT });
				ctx.out.append_char_repeat(' ', ctx.config.spaces_before_trailing_comment);
			}
			else if (ctx.prev_token.range.end != tok.range.start)
			{
				ctx.out.append_char(' ');
			}

			append_verbatim(&ctx, is_line ? tok.value.trim_right() : tok.value);
			ctx.consecutive_newlines = 0;
			if (!ctx.disabled && is_directive(tok, "c3fmt off")) pause_after(&ctx, tok);

			int next_line_diff = next_tok.kind != EOF ? next_tok.range.start.line - tok.range.end.line : 1;
			if (is_line)
			{
				break_lines(&ctx, max(next_line_diff, 1));
			}
			else if (!stays_inline && next_tok.kind != EOF && next_line_diff > 0)
			{
				break_lines(&ctx, next_line_diff);
			}
			shift_prev(&ctx, tok);
			continue;
		}

		switch (tok.kind)
		{
			case CT_ELSE:
			case CT_ENDIF:
			case CT_ENDFOR:
			case CT_ENDFOREACH:
				dedent(&ctx);
				end_line(&ctx);
			case CT_ENDSWITCH:
				close_switch(&ctx);
			default:
				break;
		}
		GroupKind closed = INLINE_INIT;

		bool closes_joined = false;
		if (tok.kind == RBRACE)
		{
			closed = ctx.groups.pop().kind ?? INLINE_INIT;
			switch (closed)
			{
				case SWITCH_BLOCK:
					close_switch(&ctx);
				case BLOCK:
				case ENUM_BLOCK:
				case MULTILINE_INIT:
					dedent(&ctx);
					end_line(&ctx);
				default:
					break;
			}
		}

		if (tok.kind == RPAREN)
		{
			Group group = ctx.groups.pop() ?? {};
			closes_joined = group.joins_lines;
			if (group.indented) dedent(&ctx);
			if (group.exploded && !ctx.at_line_start) newline(&ctx);
			if (ctx.paren_depth > 0) ctx.paren_depth--;
		}

		if (tok.kind == RBRACKET || tok.kind == RVEC)
		{
			if (ctx.bracket_depth > 0) ctx.bracket_depth--;
		}

		if (tok.kind == LBRACKET || tok.kind == LVEC)
		{
			ctx.bracket_depth++;
		}

		if (tok.kind != RBRACE && ctx.prev_token.kind != ERROR &&
		ctx.prev_token.kind != LINE_COMMENT && ctx.prev_token.kind != BLOCK_COMMENT && ctx.prev_token.kind != DOCS_END)
		{
			int line_diff = lines_since_prev(&ctx, tok);
			bool opens_statement = ctx.prev_token.kind == EOS || (ctx.prev_token.kind == RBRACE && ctx.prev_role() != INIT_CLOSE) || ctx.prev_token.kind == LBRACE;
			bool joins_brace = tok.kind == ELSE && ctx.prev_token.kind == RBRACE;
			bool at_boundary = ctx.keep_lines || opens_statement || tok.kind == RBRACE || ctx.at_line_start || ctx.group().keeps_lines;
			if (!at_boundary || (tok.kind == LBRACE && !opens_statement && !ctx.group().keeps_lines) || joins_brace || ctx.group().joins_lines || closes_joined)
			{
			}
			else if (line_diff >= 2 || (line_diff == 1 && !ctx.at_line_start))
			{
				break_lines(&ctx, line_diff);
			}
		}

		TokenRole brace = tok.kind == LBRACE ? ctx.role() : NONE;
		bool is_generic = brace == GENERIC_OPEN;
		bool is_init = brace == INIT_OPEN;
		if (tok.kind == LBRACE)
		{
			bool same_line = ctx.config.brace_style == K_AND_R || (ctx.config.brace_style == C_K_AND_R && ctx.role() != FN_BODY_BRACE);
			if (!is_generic && !is_init && next_tok.kind != RBRACE && !ctx.at_line_start && !same_line)
			{
				newline(&ctx);
			}
		}

		if (ctx.role() == CASE_START)
		{
			if (ctx.in_case_body)
			{
				dedent(&ctx);
				ctx.in_case_body = false;
			}
			end_line(&ctx);
		}

		if (ctx.at_line_start)
		{
			indent(&ctx);
		}
		else if (should_space_between(&ctx, ctx.prev_token.kind, tok.kind) || would_merge(ctx.prev_token, tok))
		{
			ctx.out.append_char(' ');
		}

		TokenInfo info = ctx.syntax.info(i);
		WrapPoint wrap = info.wrap;
		if (wrap.group && !ctx.disabled)
		{
			bool starts_kept_item = ctx.group().keeps_lines && wrap.priority == LIST && (ctx.prev_token.kind == COMMA || ctx.prev_token.kind == LBRACE);
			if (starts_kept_item) wrap.indent = 0;
			ctx.wrap_marks.push({ ctx.out.len(), wrap });
		}
		if (info.anchor.group && !ctx.disabled) ctx.wrap_marks.push({ ctx.out.len(), info.anchor });
		AlignFlags flags = info.align;
		if (flags && !ctx.disabled)
		{
			if (flags.start) ctx.align_marks.push({ ctx.out.len(), DECL_START });
			if (flags.op) ctx.align_marks.push({ ctx.out.len(), flags.op_call ? ASSIGN_CALL : ASSIGN });
			if (flags.end) ctx.align_marks.push({ ctx.out.len(), DECL_END });
		}
		if (ctx.case_body_next)
		{
			ctx.case_body_next = false;
			if (!ctx.disabled) ctx.align_marks.push({ ctx.out.len(), CASE_BODY });
		}
		append_verbatim(&ctx, tok.value);
		ctx.consecutive_newlines = 0;

		if (tok.kind == RBRACE && (closed == BLOCK || closed == EMPTY_BLOCK || closed == ENUM_BLOCK || closed == SWITCH_BLOCK))
		{
			bool else_on_newline = ctx.config.else_on_newline && ctx.config.brace_style != K_AND_R;
			if ((next_tok.kind != ELSE || else_on_newline) && next_tok.kind != WHILE && next_tok.kind != EOS && next_tok.kind != EOF && !comment_follows(tok, next_tok))
			{
				newline(&ctx, 1);
			}
		}

		switch (ctx.role())
		{
			case CT_SWITCH_COLON:
				ctx.indent_level++;
				ctx.enter_switch();
				end_line_before_code(&ctx);
			case CT_HEADER_COLON:
				ctx.indent_level++;
				end_line_before_code(&ctx);
			case CASE_COLON:
				sz body_index = i + 1;
				while (body_index < tokens.len && comment_follows(tok, tokens[body_index])) body_index++;
				Token body = body_index < tokens.len ? tokens[body_index] : (Token){ .kind = EOF };
				if (body.kind != EOF && !is_case_label(body.kind) && body.range.start.line > tok.range.end.line)
				{
					ctx.indent_level++;
					ctx.in_case_body = true;
					end_line_before_code(&ctx);
				}
				else if (body.kind != EOF && !is_case_label(body.kind) && !comment_follows(tok, next_tok))
				{
					ctx.case_body_next = true;
				}
			default:
				break;
		}

		if (tok.kind == CT_ELSE)
		{
			ctx.indent_level++;
			end_line_before_code(&ctx);
		}

		if ((tok.kind == CT_ENDIF || tok.kind == CT_ENDFOR || tok.kind == CT_ENDFOREACH || tok.kind == CT_ENDSWITCH) && !comment_follows(tok, next_tok))
		{
			newline(&ctx, 1);
		}

		if (tok.kind == LPAREN)
		{
			ctx.paren_depth++;
			bool exploded = ctx.shape(i).exploded;
			sz close = ctx.keep_lines ? matching_close(tokens, i) : tokens.len;
			bool indented = exploded || (close < tokens.len && tokens[close].range.start.line > tok.range.start.line);
			if (indented) ctx.indent_level++;
			ctx.groups.push({ .kind = PAREN, .exploded = exploded, .indented = indented, .joins_lines = !ctx.keep_lines && !exploded });
			if (exploded) end_line_before_code(&ctx);
		}

		if (tok.kind == LBRACE)
		{
			bool exploded = ctx.shape(i).exploded;
			bool keeps_lines = ctx.keep_lines && next_tok.kind != EOF;
			Group group = { .exploded = is_init && exploded, .joins_lines = is_init && !exploded && !keeps_lines, .keeps_lines = is_init && keeps_lines };
			switch
			{
				case is_generic:
					group.kind = GENERIC;
				case next_tok.kind == RBRACE:
					group.kind = is_init ? INLINE_INIT : EMPTY_BLOCK;
				case is_init:
					group.kind = exploded || (keeps_lines && next_tok.range.start.line > tok.range.end.line) ? MULTILINE_INIT : INLINE_INIT;
				case brace == SWITCH_OPEN:
					group.kind = SWITCH_BLOCK;
				default:
					group.kind = brace == ENUM_BODY_OPEN ? ENUM_BLOCK : BLOCK;
			}
			ctx.groups.push(group);
			switch (group.kind)
			{
				case MULTILINE_INIT:
					ctx.indent_level++;
					end_line_before_code(&ctx);
				case SWITCH_BLOCK:
					ctx.indent_level++;
					ctx.enter_switch();
					newline(&ctx);
				case BLOCK:
				case ENUM_BLOCK:
					ctx.indent_level++;
					newline(&ctx);
				default:
					break;
			}
		}

		bool in_enum_body = ctx.group().kind == ENUM_BLOCK && ctx.nesting() == 0;
		if (tok.kind == COMMA && (ctx.group().exploded || in_enum_body))
		{
			end_line_before_code(&ctx);
		}

		if (tok.kind == EOS)
		{
			if (ctx.paren_depth == 0 && ctx.role() != CT_FOR_SEMICOLON) end_line_before_code(&ctx);
		}

		shift_prev(&ctx, tok);
	}

	if (ctx.disabled)
	{
		sz last = min(end_idx, tokens.len - 1);
		while (last > start_idx && tokens[last].kind == EOF) last--;
		resume_at(&ctx, utils::token_offset(full_buffer, tokens[last]) + tokens[last].value.len);
		ctx.out.chop(ctx.out.str_view().trim_right("\r\n").len);
	}

	if (config.newline_at_eof && !ctx.at_line_start)
	{
		newline(&ctx);
	}

	String text = ctx.out.str_view();
	if (single_line) return text;
	if (ctx.align_marks.len()) text = align_lines(output_allocator, text, ctx.align_marks.array_view(), &ctx.wrap_marks, &ctx.verbatim_newlines, config);
	if (!ctx.wrap_marks.len()) return text;
	return wrap_lines(output_allocator, text, ctx.wrap_marks.array_view(), ctx.verbatim_newlines.array_view(), config);
}

fn List{String} split_lines_with_newline(Allocator allocator, String s) @local
{
	List{String} lines;
	lines.init(allocator);
	if (s.len == 0) return lines;

	sz start = 0;
	for (sz i = 0; i < s.len; i++)
	{
		if (s[i] == '\n')
		{
			lines.push(s[start .. i]);
			start = i + 1;
		}
	}
	if (start < s.len)
	{
		lines.push(s[start..]);
	}
	return lines;
}

fn LspRange get_line_range(List{String} old_lines, sz from_line, sz to_line) @local
{
	LspPosition start_pos = { .line = (uint)from_line, .character = 0 };
	LspPosition end_pos;

	if (to_line < old_lines.len())
	{
		end_pos = { .line = (uint)to_line, .character = 0 };
	}
	else
	{
		sz last_idx = old_lines.len() > 0 ? old_lines.len() - 1 : 0;
		if (old_lines.len() > 0 && !old_lines[last_idx].ends_with("\n"))
		{
			end_pos = { .line = (uint)last_idx, .character = (uint)old_lines[last_idx].len };
		}
		else
		{
			end_pos = { .line = (uint)to_line, .character = 0 };
		}
	}

	return { .start = start_pos, .end = end_pos };
}

fn TextEdit[] compute_line_edits(Allocator allocator, String original, String formatted)
{
	if (original == formatted) return {};

	List{String} old_lines = split_lines_with_newline(tmem, original);
	List{String} new_lines = split_lines_with_newline(tmem, formatted);

	sz old_len = old_lines.len();
	sz new_len = new_lines.len();

	// 1. Common prefix
	sz prefix = 0;
	while (prefix < old_len && prefix < new_len && old_lines[prefix] == new_lines[prefix])
	{
		prefix++;
	}

	if (prefix == old_len && prefix == new_len) return {};

	// 2. Common suffix
	sz old_end = old_len;
	sz new_end = new_len;
	while (old_end > prefix && new_end > prefix && old_lines[old_end - 1] == new_lines[new_end - 1])
	{
		old_end--;
		new_end--;
	}

	List{TextEdit} edits;
	edits.init(allocator);

	// If the changed section has the same number of lines, emit fine-grained per-line edits
	if (old_end - prefix == new_end - prefix)
	{
		sz i = prefix;
		while (i < old_end)
		{
			if (old_lines[i] == new_lines[i])
			{
				i++;
				continue;
			}
			sz edit_start = i;
			while (i < old_end && old_lines[i] != new_lines[i])
			{
				i++;
			}
			edits.push({
				.range = get_line_range(old_lines, edit_start, i),
				.newText = string::join(allocator, new_lines.array_view()[edit_start:i - edit_start], "")
			});
		}
	}
	else
	{
		edits.push({
			.range = get_line_range(old_lines, prefix, old_end),
			.newText = string::join(allocator, new_lines.array_view()[prefix:new_end - prefix], "")
		});
	}

	return edits.to_array(allocator);
}

fn String apply_text_edits(Allocator allocator, String content, TextEdit[] edits)
{
	if (edits.len == 0) return content.copy(allocator);

	List{String} lines = split_lines_with_newline(tmem, content);
	DString out;
	out.tinit(content.len);

	sz edit_idx = 0;
	sz num_lines = lines.len();

	for (sz i = 0; i < num_lines; i++)
	{
		if (edit_idx < edits.len && (sz)edits[edit_idx].range.start.line == i)
		{
			out.append(edits[edit_idx].newText);
			i = max(i, min((sz)edits[edit_idx].range.end.line, num_lines)) - 1;
			edit_idx++;
		}
		else
		{
			out.append(lines[i]);
		}
	}

	while (edit_idx < edits.len)
	{
		out.append(edits[edit_idx].newText);
		edit_idx++;
	}

	return out.str_view().copy(allocator);
}

faultdef SYNTAX_ERROR, CODE_CHANGED;

<*
 `source` parsed, with its tokens and comments and their syntax.
*>
struct ParsedSource
{
	AnalyzerContext* ctx;
	Lexer* lexer;
	TokenSyntax syntax;
}

fn void ParsedSource.free(&self)
{
	lexer::free(self.ctx, self.lexer);
	context::free(self.ctx);
}

fn Token[] ParsedSource.tokens(&self) => self.lexer.tokens.array_view();

<*
 Reports nothing.
 @return? SYNTAX_ERROR : "if `source` does not parse"
*>
fn ParsedSource? parse_source(String source) @local
{
	AnalyzerContext* ctx = context::create(mem);
	DiagnosticsCallback reporter = diagnostics::callback;
	diagnostics::callback = null;
	defer diagnostics::callback = reporter;
	if (!context::parse_and_register(ctx, source, "<format>"))
	{
		context::free(ctx);
		return SYNTAX_ERROR~;
	}
	Lexer* lexer = lexer::create(ctx, source, true);
	lexer::tokenize(lexer);
	return { ctx, lexer, token_syntax(tmem, ctx.files.get("<format>")!!, lexer.tokens.array_view()) };
}

<*
 `source` formatted with `config`.
 @return? SYNTAX_ERROR : "if `source` does not parse"
 @return? CODE_CHANGED : "if formatting would change more than layout"
*>
fn String? format_source(Allocator allocator, String source, FormatConfig config)
{
	if (!source.len) return "";
	ParsedSource parsed = parse_source(source)!;
	defer parsed.free();
	return format_parsed(allocator, source, &parsed, config);
}

<*
 @return? CODE_CHANGED : "if formatting would change more than layout"
 @param [&in] parsed
*>
fn String? format_parsed(Allocator allocator, String source, ParsedSource* parsed, FormatConfig config) @local
{
	Token[] tokens = parsed.tokens();
	String formatted = format_tokens_range(allocator, source, tokens, 0, tokens.len - 1, config, syntax: parsed.syntax);
	if (!same_code(parsed.ctx, tokens, formatted)) return CODE_CHANGED~;
	return formatted;
}

<*
 Contents of the adjacent `"` string literals from `*index` on, joined;
 leaves `*index` on the last one.
*>
fn String joined_strings(Token[] tokens, sz* index) @local
{
	DString joined;
	joined.tinit();
	for (; *index < tokens.len && is_quoted_string(tokens[*index]); (*index)++) joined.append(tokens[*index].value[1..^2]);
	(*index)--;
	return joined.str_view();
}

<*
 Whether `formatted` lexes to the code tokens of `tokens`, doc comment
 prose aside, and adjacent string literals compared by their joined contents.
*>
fn bool same_code(AnalyzerContext* ctx, Token[] tokens, String formatted) @local
{
	Lexer* lexer = lexer::create(ctx, formatted);
	defer lexer::free(ctx, lexer);
	lexer::tokenize(lexer);
	Token[] result = lexer.tokens.array_view();
	sz r = 0;
	for (sz t = 0; t < tokens.len; t++)
	{
		switch (tokens[t].kind)
		{
			case LINE_COMMENT:
			case BLOCK_COMMENT:
			case DOCS_TEXT:
				continue;
			default:
				break;
		}
		while (r < result.len && result[r].kind == DOCS_TEXT) r++;
		if (r >= result.len || result[r].kind != tokens[t].kind) return false;
		if (is_quoted_string(tokens[t]) && is_quoted_string(result[r]))
		{
			if (joined_strings(tokens, &t) != joined_strings(result, &r)) return false;
		}
		else if (result[r].value != tokens[t].value)
		{
			return false;
		}
		r++;
	}
	while (r < result.len && result[r].kind == DOCS_TEXT) r++;
	return r == result.len;
}

<*
 The body `body` of a macro, a `{ }` block or an expression, formatted
 for display.
 @return? SYNTAX_ERROR : "if `body` does not parse as a function body"
*>
fn String? format_block(Allocator allocator, String body)
{
	const String HEADER = "module block;\nfn void block()";
	bool is_block = body.starts_with("{");
	String source = is_block ? string::tformat("%s\n%s", HEADER, body) : string::tformat("%s => %s;", HEADER, body);
	String formatted = format_source(tmem, source, SNIPPET_CONFIG)!;
	String result = formatted[HEADER.len..].trim();
	if (!is_block) result = result.strip_prefix("=>").strip_suffix(";").trim();
	return result.copy(allocator);
}

<*
 The editor's options, overridden by the nearest `.c3fmt` above `file_path`.
*>
fn FormatConfig? config_for_file(String file_path, FormattingOptions options)
{
	return resolve_config(file_path, config_from_options(options));
}

<*
 Formats the entire document buffer.
*>
fn TextEdit[]? format_document(LspProject* project, Uri uri, FormattingOptions options)
{
	SourceFile* sf = project.workspace.get_source_file_by_path(uri.path)!;
	String formatted = format_source(tmem, sf.content, config_for_file(uri.path, options)!)!;
	return compute_line_edits(tmem, sf.content, formatted);
}

<*
 Index of the first token reaching `line`, or `tokens.len`.
*>
fn sz first_token_on_line(Token[] tokens, int line) @local
{
	foreach (i, tok : tokens)
	{
		if (tok.kind != EOF && tok.range.end.line >= line) return i;
	}
	return tokens.len;
}

<*
 Index of the last token starting on or before `line`, or -1.
*>
fn sz last_token_on_line(Token[] tokens, int line) @local
{
	sz last = -1;
	foreach (i, tok : tokens)
	{
		if (tok.kind == EOF || tok.range.start.line > line) break;
		last = i;
	}
	return last;
}

<*
 Byte offsets of the start of line `first` and the end of line `last` of `text`.
*>
fn sz[2] line_span(String text, int first, int last) @local
{
	sz start = utils::compute_byte_offset(text, (uint)first, 0);
	sz end = utils::compute_byte_offset(text, (uint)last, 0);
	end = text.index_of_char_from('\n', end) ?? text.len;
	return { start, end };
}

<*
 Formats the whole document and keeps the change to the lines of `range`,
 widened until the original and formatted lines hold the same tokens.
*>
fn TextEdit[]? format_range(LspProject* project, Uri uri, LspRange range, FormattingOptions options)
{
	SourceFile* sf = project.workspace.get_source_file_by_path(uri.path)!;
	if (sf.content.len == 0) return {};
	FormatConfig config = config_for_file(uri.path, options)!;
	ParsedSource parsed = parse_source(sf.content)!;
	defer parsed.free();
	String formatted = format_parsed(tmem, sf.content, &parsed, config)!;
	Lexer* after_lexer = lexer::create(parsed.ctx, formatted, true);
	defer lexer::free(parsed.ctx, after_lexer);
	lexer::tokenize(after_lexer);
	Token[] before = parsed.tokens();
	Token[] after = after_lexer.tokens.array_view();
	if (before.len != after.len) return CODE_CHANGED~;

	sz first = 0;
	while (first < before.len && before[first].kind != EOF && before[first].range.start.line < (int)range.start.line) first++;
	sz last = last_token_on_line(before, (int)range.end.line);
	if (first >= before.len || before[first].kind == EOF || last < (sz)first) return {};

	while (true)
	{
		sz new_first = min(first_token_on_line(before, before[first].range.start.line), first_token_on_line(after, after[first].range.start.line));
		sz new_last = max(last_token_on_line(before, before[last].range.end.line), last_token_on_line(after, after[last].range.end.line));
		if (new_first == first && new_last == last) break;
		first = new_first;
		last = new_last;
	}

	int old_first_line = before[first].range.start.line;
	int old_last_line = before[last].range.end.line;
	sz[2] old_span = line_span(sf.content, old_first_line, old_last_line);
	sz[2] new_span = line_span(formatted, after[first].range.start.line, after[last].range.end.line);
	String old_text = sf.content[old_span[0]:old_span[1] - old_span[0]];
	String new_text = formatted[new_span[0]:new_span[1] - new_span[0]];
	if (old_text == new_text) return {};

	TextEdit[] edits = alloc::alloc_array(tmem, TextEdit, 1);
	if (old_span[1] < sf.content.len)
	{
		edits[0] = { .range = { .start = { .line = (uint)old_first_line }, .end = { .line = (uint)old_last_line + 1 } }, .newText = new_text.tconcat("\n") };
		return edits;
	}
	sz last_line_start = utils::compute_byte_offset(sf.content, (uint)old_last_line, 0);
	String last_line = sf.content[last_line_start..];
	edits[0] = {
		.range = { .start = { .line = (uint)old_first_line }, .end = { .line = (uint)old_last_line, .character = (uint)core::utf16_units(last_line) } },
		.newText = new_text
	};
	return edits;
}
