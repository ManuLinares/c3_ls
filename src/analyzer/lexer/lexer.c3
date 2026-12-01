module analyzer::lexer;

import analyzer::core;

import std::io;
import std::collections::list;
import std::sort;

fn Lexer* create(AnalyzerContext* ctx, String buffer, bool emit_comments = false)
{
	Lexer* lexer = alloc::new(ctx.allocator, Lexer);

	lexer.ctx = ctx;
	lexer.tokens.init(ctx.allocator);
	lexer.comments.init(ctx.allocator);
	lexer.buffer = buffer;
	lexer.current = buffer.len > 0 ? buffer[0] : 0;
	lexer.emit_comments = emit_comments;

	return lexer;
}

fn void free(AnalyzerContext* ctx, Lexer* lexer)
{
	lexer.tokens.free();
	lexer.comments.free();
	alloc::free(ctx.allocator, lexer);
}

struct Token
{
	TokenKind kind;
	String value;
	Range range;
}

struct Comment
{
	Range range;
	<* LINE_COMMENT, BLOCK_COMMENT, or DOCS_TEXT for the prose of a doc block. *>
	TokenKind kind;
}

struct Lexer
{
	AnalyzerContext* ctx;
	String buffer;
	List{Token} tokens;
	List{Comment} comments;
	Location location;
	char current;
	int index;
	bool emit_comments;
}

<*
 Whether `loc` is in the comment. The end of a line comment is too, as
 typing there continues the comment.
*>
fn bool Comment.contains(&self, Location loc) => self.range.contains(loc) || (self.kind == LINE_COMMENT && loc == self.range.end);

<*
 Index of the first token starting at or after `loc`.
*>
fn sz Lexer.first_token_at(&self, Location loc)
{
	return sort::binarysearch(self.tokens.array_view(), (Token){}, &token_starts_before, &loc);
}

<*
 Index of the token containing `loc`, or -1.
*>
fn sz Lexer.token_at(&self, Location loc)
{
	sz i = self.first_token_at(loc);
	if (i >= self.tokens.len() || loc.before(self.tokens[i].range.start)) i--;
	return i >= 0 && self.tokens[i].range.contains(loc) ? i : -1;
}

<*
 Never equal, so a binary search ends at the first token starting at or after `loc`.
*>
fn int token_starts_before(Token token, Token unused, Location* loc) @local => token.range.start.before(*loc) ? -1 : 1;

<*
 Whether `loc` is inside a comment or the prose of a doc block of the lexed text.
*>
fn bool Lexer.in_comment(&self, Location loc)
{
	sz index = sort::binarysearch(self.comments.array_view(), (Comment){}, &comment_starts_after, &loc) - 1;
	return index >= 0 && self.comments[index].contains(loc);
}

<*
 Never equal, so a binary search ends past every comment starting at or before `loc`.
*>
fn int comment_starts_after(Comment comment, Comment unused, Location* loc) @local
{
	Location start = comment.range.start;
	return start.line < loc.line || (start.line == loc.line && start.column <= loc.column) ? -1 : 1;
}

fn bool Token.is_eof(&self) @inline => self.kind == EOF;

fn bool is_digit(char c) @inline => c.is_digit();
fn bool is_alpha(char c) @inline => c.is_alpha();
fn bool is_ident(char c) @inline => is_alpha(c) || is_digit(c) || c == '_';
<*
 Whether `c` may be part of a name, its `@`, `#` or `$` sigil included.
*>
fn bool is_name(char c) @inline => is_ident(c) || c == '@' || c == '#' || c == '$';
fn bool Lexer.eof(&self) => self.current == 0;

fn bool is_all_upper(String text)
{
	bool has_alpha = false;
	if (text == "_") return false;

	for (usz i = 0; i < text.len; i++)
	{
		char c = text[i];
		if (c >= 'a' && c <= 'z') return false;
		if ((c >= 'A' && c <= 'Z') || c == '_') has_alpha = true;
	}
	return has_alpha;
}

fn char Lexer.peek(&self, sz ahead = 1) @inline
{
	if (self.index + ahead >= self.buffer.len) return 0;
	return self.buffer[self.index + ahead];
}

<*
 Token of `kind` spanning from `start_index`/`start` to the current position.
*>
fn Token Lexer.token_since(&self, TokenKind kind, int start_index, Location start)
{
	return { .kind = kind, .value = self.get_string(start_index, self.index - start_index), .range = { start, self.location } };
}

fn String Lexer.get_string(&self, int start, int len)
{
	return self.buffer[start : len];
}

fn void skip_whitespace(Lexer* self)
{
	while (self.current != 0 && self.current.is_space())
	{
		advance(self);
	}
}

fn Token lex_line_comment(Lexer* self)
{
	Location start = self.location;
	int start_index = self.index;
	advance(self, 2);
	while (self.current != 0 && self.current != '\n' && self.current != '\r')
	{
		advance(self);
	}

	return self.token_since(LINE_COMMENT, start_index, start);
}

fn Token lex_block_comment(Lexer* self)
{
	Location start = self.location;
	int start_index = self.index;
	advance(self, 2);
	int depth = 1;
	while (self.current != 0 && depth != 0)
	{
		if (self.current == '/' && self.peek(1) == '*')
		{
			advance(self, 2);
			depth++;
		}
		else if (self.current == '*' && self.peek(1) == '/')
		{
			advance(self, 2);
			depth--;
		}
		else
		{
			advance(self);
		}
	}

	return self.token_since(BLOCK_COMMENT, start_index, start);
}

fn Token lex_char(Lexer* self)
{
	Location start = self.location;
	int start_index = self.index;
	advance(self);

	while (self.current != 0 && self.current != '\n')
	{
		char c = self.buffer[self.index];

		if (c == '\'')
		{
			advance(self);
			return self.token_since(CHAR_LITERAL, start_index, start);
		}

		if (c == '\\' && self.peek() != '\n')
		{
			advance(self, 2);
			continue;
		}

		advance(self);
	}

	if (self.current == '\n')
	{
		diagnostics::error(self.ctx, { start, self.location }, "A line break is not allowed in a character literal.");
	}
	else
	{
		diagnostics::error(self.ctx, { start, self.location }, "The character literal did not terminate.");
	}
	return self.token_since(ERROR, start_index, start);
}

fn Token lex_string(Lexer* self)
{
	Location start = self.location;
	int start_index = self.index;
	advance(self);

	// A string ends on its line, as in c3c; only raw strings span lines.
	while (self.current != 0 && self.current != '\n')
	{
		char c = self.current;

		if (c == '"')
		{
			advance(self);
			return self.token_since(STRING_LITERAL, start_index, start);
		}

		if (c == '\\' && self.peek() != '\n')
		{
			advance(self, 2);
			continue;
		}

		advance(self);
	}

	if (self.current == '\n')
	{
		diagnostics::error(self.ctx, { start, self.location }, "The end of the line was reached while parsing the string. Did you forget (or accidentally add) a '\"' somewhere?");
	}
	else
	{
		diagnostics::error(self.ctx, { start, self.location }, "The end of the file was reached while parsing the string. Did you forget (or accidentally add) a '\"' somewhere?");
	}
	return self.token_since(ERROR, start_index, start);
}

fn Token lex_raw_string(Lexer* self)
{
	Location start = self.location;
	int start_index = self.index;
	advance(self);

	while (self.current != 0)
	{
		if (self.current == '`')
		{
			if (self.peek(1) == '`')
			{
				advance(self, 2);
				continue;
			}
			advance(self);
			return self.token_since(STRING_LITERAL, start_index, start);
		}
		advance(self);
	}

	diagnostics::error(self.ctx, { start, self.location }, "Reached the end of the file looking for the end of the raw string that starts here. Did you forget a '`' somewhere?");
	return self.token_since(ERROR, start_index, start);
}

fn TokenKind lookup_keyword(String text)
{
	if (try kw = Keyword::lookup_field(name, text))
	{
		return kw.token;
	}
	if (try pt = PrimitiveType::lookup_field(name, text))
	{
		return pt.token;
	}
	return IDENT;
}

fn Token lex_identifier(Lexer* self)
{
	Location start = self.location;
	int start_index = self.index;

	advance(self);
	while (self.current != 0 && is_ident(self.current))
	{
		advance(self);
	}

	int length = self.index - start_index;
	if (length <= 0)
	{
		diagnostics::error(self.ctx,
		{ start, self.location },
		"Length of identifier was less or eq to 0");
		return {
			.kind = ERROR,
			.value = "",
			.range = {.start = start,.end = self.location }
		};
	}

	String text = self.get_string(start_index, length);
	TokenKind kind = categorize_identifier(self, text);

	return {
		.kind = kind,
		.value = text,
		.range = {.start = start,.end = self.location }
	};
}

fn Token lex_number(Lexer* self)
{
	Location start = self.location;
	int start_index = self.index;
	TokenKind kind = INT_DECIMAL_LITERAL;

	if (self.current == '0' && (ascii::to_lower(self.peek()) == 'x'))
	{
		kind = INT_HEX_LITERAL;
		advance(self, 2);
		while (self.current != 0 && (ascii::is_xdigit(self.current) || self.current == '_'))
		{
			advance(self);
		}

		if (self.current != 0 && self.current == '.' && self.peek() != '.')
		{
			kind = FLOAT_HEX_LITERAL;
			advance(self);
			while (self.current != 0 && (ascii::is_xdigit(self.current) || self.current == '_'))
			{
				advance(self);
			}
		}

		if (self.current != 0 && (self.current == 'p' || self.current == 'P'))
		{
			char next_ch = self.peek();
			if (ascii::is_xdigit(next_ch) || next_ch == '-' || next_ch == '+')
			{
				kind = FLOAT_HEX_LITERAL;
				advance(self);
				if (self.current == '-' || self.current == '+') advance(self);
				while (self.current != 0 && (ascii::is_xdigit(self.current) || self.current == '_'))
				{
					advance(self);
				}
			}
		}
	}
	else if (self.current == '0' && (ascii::to_lower(self.peek()) == 'b'))
	{
		kind = INT_BIN_LITERAL;
		advance(self, 2);
		while (self.current != 0 && (ascii::is_bdigit(self.current) || self.current == '_'))
		{
			advance(self);
		}
	}
	else if (self.current == '0' && (ascii::to_lower(self.peek()) == 'o'))
	{
		kind = INT_OCTAL_LITERAL;
		advance(self, 2);
		while (self.current != 0 && (ascii::is_odigit(self.current) || self.current == '_'))
		{
			advance(self);
		}
	}
	else
	{
		kind = INT_DECIMAL_LITERAL;

		while (self.current != 0 && (ascii::is_digit(self.current) || self.current == '_'))
		{
			advance(self);
		}

		if (self.current != 0 && self.current == '.' && self.peek() != '.')
		{
			kind = FLOAT_DECIMAL_LITERAL;
			advance(self);
			while (self.current != 0 && (ascii::is_digit(self.current) || self.current == '_'))
			{
				advance(self);
			}
		}

		if (self.current != 0 && (self.current == 'e' || self.current == 'E'))
		{
			char next_ch = self.peek();
			if (ascii::is_digit(next_ch) || next_ch == '-' || next_ch == '+')
			{
				kind = FLOAT_DECIMAL_LITERAL;
				advance(self);
				if (next_ch == '-' || next_ch == '+') advance(self);
				while (self.current != 0 && (ascii::is_digit(self.current) || self.current == '_'))
				{
					advance(self);
				}
			}
		}
	}

	// Suffixes accepted by c3c: integers `u`, `ul`, `ull`, `l`, `ll`;
	// decimals `f`, `d` (which also make an integer literal a float).
	switch ((char)ascii::to_lower(self.current))
	{
		case 'u':
			advance(self);
			if (ascii::to_lower(self.current) == 'l')
			{
				advance(self);
				if (ascii::to_lower(self.current) == 'l') advance(self);
			}
		case 'l':
			advance(self);
			if (ascii::to_lower(self.current) == 'l') advance(self);
		case 'f':
		case 'd':
			if (kind == INT_DECIMAL_LITERAL) kind = FLOAT_DECIMAL_LITERAL;
			advance(self);
		default:
			break;
	}
	if (self.current != 0 && is_ident(self.current))
	{
		while (self.current != 0 && is_ident(self.current)) advance(self);
		diagnostics::error(self.ctx, { start, self.location }, "This doesn't seem to be a valid literal.");
	}

	return self.token_since(kind, start_index, start);
}

fn Token lex_hex_array(Lexer* self)
{
	Location start = self.location;
	int start_index = self.index;
	char start_quote = self.peek();
	advance(self, 2);

	// Digits are validated when the parser decodes the literal.
	while (self.current != 0)
	{
		bool closing = self.current == start_quote;
		advance(self);
		if (closing) break;
	}

	return self.token_since(BYTES_LITERAL, start_index, start);
}

fn void lex_contract(Lexer* self)
{
	while (self.current == ' ' || self.current == '\t' || self.current == '\n' || self.current == '\r')
	{
		advance(self);
	}

	Location start_loc = self.location;
	int start_index = self.index;
	bool at_line_start = true;

	while (self.current != 0 && !(self.current == '*' && self.peek() == '>'))
	{
		if (self.current == '\n' || self.current == '\r')
		{
			advance(self);
			while (self.current == ' ' || self.current == '\t')
			{
				advance(self);
			}
			at_line_start = true;
			if (self.current == '@')
			{
				break;
			}
			continue;
		}

		if (at_line_start && self.current == '@')
		{
			break;
		}

		at_line_start = false;
		advance(self);
	}

	if (self.index > start_index)
	{
		Token t = self.token_since(DOCS_TEXT, start_index, start_loc);
		self.tokens.push(t);
		// Only the prose is a comment; contract clauses are code.
		self.comments.push({ t.range, DOCS_TEXT });
	}

	while (self.current != 0)
	{
		Token t = next(self);

		if (t.kind == LINE_COMMENT || t.kind == BLOCK_COMMENT)
		{
			continue;
		}

		if (t.kind == DOCS_END)
		{
			self.tokens.push(t);
			return;
		}

		if (t.kind == EOF)
		{
			self.tokens.push(t);
			return;
		}

		if (t.kind == RETURN)
		{
			t.kind = IDENT;
		}

		self.tokens.push(t);
	}
}

fn void advance(Lexer* self, int len = 1)
{
	for (int i = 0; i < len; i++)
	{
		if (self.index < self.buffer.len)
		{
			char c = self.buffer[self.index];
			if (c == '\n')
			{
				self.location.line++;
				self.location.column = 0;
			}
			else
			{
				self.location.column += core::utf16_units_of_byte(c);
			}
			self.index++;
		}
	}
	self.current = (self.index < self.buffer.len) ? self.buffer[self.index] : 0;
}

fn Token Lexer.emit(&self, TokenKind kind, String value)
{
	Location start = self.location;
	value = self.get_string(self.index, value.len);
	advance(self, value.len);

	return {
		.kind = kind,
		.range = {
			.start = start,
			.end = self.location
		},
		.value = value
	};
}

fn void tokenize(Lexer* lexer)
{
	while (true)
	{
		Token t = next(lexer);
		if (t.kind == LINE_COMMENT || t.kind == BLOCK_COMMENT)
		{
			lexer.comments.push({ t.range, t.kind });
			if (!lexer.emit_comments) continue;
		}
		lexer.tokens.push(t);
		if (t.kind == EOF) break;
		if (t.kind == DOCS_START) lex_contract(lexer);
	}
}

fn Token next(Lexer* lexer)
{
	skip_whitespace(lexer);

	switch (lexer.current)
	{
		case 0: break;
		case '=':
			switch (lexer.peek(1))
			{
			case '=': return lexer.emit(EQEQ, "==");
			case '>': return lexer.emit(IMPLIES, "=>");
			default:
		}
		return lexer.emit(EQ, "=");
		case '|':
			switch (lexer.peek(1))
			{
			case '|':
				if (lexer.peek(2) == '|')
				{
					return lexer.emit(CT_OR_OP, "|||");
				}
				return lexer.emit(OR, "||");
			case '=': return lexer.emit(BIT_OR_ASSIGN, "|=");
		}
		return lexer.emit(BIT_OR, "|");
		case '!':
			switch (lexer.peek())
			{
			case '!': return lexer.emit(BANGBANG, "!!");
			case '=': return lexer.emit(NOT_EQUAL, "!=");
		}
		return lexer.emit(BANG, "!");
		case ':':
			if (lexer.peek() == ':')
			{
				return lexer.emit(SCOPE, "::");
			}
			return lexer.emit(COLON, ":");
		case '[':
			if (lexer.peek() == '<')
			{
				return lexer.emit(LVEC, "[<");
			}
			return lexer.emit(LBRACKET, "[");
		case ']':
			return lexer.emit(RBRACKET, "]");
		case '>':
			switch (lexer.peek(1))
			{
			case '>':
				if (lexer.peek(2) == '=')
				{
					return lexer.emit(RSHIFT_ASSIGN, ">>=");
				}
				return lexer.emit(RSHIFT, ">>");
			case '=': return lexer.emit(GREATER_EQ, ">=");
			case ']': return lexer.emit(RVEC, ">]");
		}
		return lexer.emit(GREATER, ">");
		case '<':
			switch (lexer.peek(1))
			{
			case '<':
				if (lexer.peek(2) == '=')
				{
					return lexer.emit(LSHIFT_ASSIGN, "<<=");
				}
				return lexer.emit(LSHIFT, "<<");
			case '=': return lexer.emit(LESS_EQ, "<=");
			case '*':
				return lexer.emit(DOCS_START, "<*");
		}
		return lexer.emit(LESS, "<");
		case '&':
			switch (lexer.peek())
			{
			case '&':
				{
					if (lexer.peek(2) == '&')
					{
						return lexer.emit(CT_AND_OP, "&&&");
					}

					return lexer.emit(AND, "&&");
				}
			case '=': return lexer.emit(BIT_AND_ASSIGN, "&=");
		}
		return lexer.emit(AMP, "&");
		case '*':
			switch (lexer.peek())
			{
			case '=': return lexer.emit(MULT_ASSIGN, "*=");
			case '>':
				if (lexer.peek(2) == ']') break;
				return lexer.emit(DOCS_END, "*>");
		}
		return lexer.emit(ASTERISK, "*");
		case '?':
			switch (lexer.peek())
			{
			case '?':
				if (lexer.peek(2) == '?')
				{
					return lexer.emit(CT_TERNARY, "???");
				}
				return lexer.emit(QUESTQUEST, "??");
			case ':': return lexer.emit(ELVIS, "?:");
		}
		return lexer.emit(QUESTION, "?");
		case '.':
			if (lexer.peek() == '.')
			{
				if (lexer.peek(2) == '.')
				{
					return lexer.emit(ELLIPSIS, "...");
				}

				return lexer.emit(DOTDOT, "..");
			}
			return lexer.emit(DOT, ".");
		case '%':
			if (lexer.peek() == '=')
			{
				return lexer.emit(MOD_ASSIGN, "%=");
			}
			return lexer.emit(MOD, "%");
		case '^':
			if (lexer.peek() == '=')
			{
				return lexer.emit(BIT_XOR_ASSIGN, "^=");
			}
			return lexer.emit(BIT_XOR, "^");
		case '+':
			switch (lexer.peek())
			{
			case '+':
				{
					if (lexer.peek(2) == '+')
					{
						if (lexer.peek(3) == '=')
						{
							return lexer.emit(CT_CONCAT_ASSIGN, "+++=");
						}
						return lexer.emit(CT_CONCAT_OP, "+++");
					}
					return lexer.emit(PLUSPLUS, "++");
				}
			case '=':
				return lexer.emit(PLUS_ASSIGN, "+=");
		}
		return lexer.emit(PLUS, "+");
		case '-':
			switch (lexer.peek())
			{
			case '-': return lexer.emit(MINUSMINUS, "--");
			case '=': return lexer.emit(MINUS_ASSIGN, "-=");
			case '>': return lexer.emit(ARROW, "->");
		}
		return lexer.emit(MINUS, "-");
		case '~': return lexer.emit(BIT_NOT, "~");
		case '(': return lexer.emit(LPAREN, "(");
		case ')': return lexer.emit(RPAREN, ")");
		case '{': return lexer.emit(LBRACE, "{");
		case '}': return lexer.emit(RBRACE, "}");
		case ';': return lexer.emit(EOS, ";");
		case ',': return lexer.emit(COMMA, ",");
		case '/':
			switch (lexer.peek(1))
			{
			case '/': return lex_line_comment(lexer);
			case '*': return lex_block_comment(lexer);
			case '=': return lexer.emit(DIV_ASSIGN, "/=");
			default: break;
		}
		return lexer.emit(DIV, "/");
		case '\'':
			return lex_char(lexer);
		case '"':
			return lex_string(lexer);
		case '`':
			return lex_raw_string(lexer);
		case '$':
			if (lexer.peek(1) == '$')
			{
				return lexer.emit(BUILTIN, "$$");
			}
			nextcase;
		case 'b':
			if (lexer.peek(1) == '6' && lexer.peek(2) == '4' && (lexer.peek(3) == '`' || lexer.peek(3) == '"' || lexer.peek(3) == '\''))
			{
				Location start = lexer.location;
				int start_index = lexer.index;
				char quote_char = lexer.peek(3);
				advance(lexer, 4);
				while (lexer.current != 0)
				{
					if (lexer.current == quote_char)
					{
						advance(lexer);
						return {
							.kind = BYTES_LITERAL,
							.range = {
								.start = start,
								.end = lexer.location
							},
							.value = lexer.get_string(start_index, lexer.index - start_index)
						};
					}
					advance(lexer);
				}
				diagnostics::error(lexer.ctx, { start, lexer.location }, "The base64 string seems to be missing a terminating '%c'", quote_char);
				return lexer.token_since(ERROR, start_index, start);
			}
			nextcase;
		case 'x':
			if (lexer.peek(1) == '"' || lexer.peek(1) == '\'' || lexer.peek(1) == '`')
			{
				return lex_hex_array(lexer);
			}
			nextcase;
		case '@':
			return lex_identifier(lexer);
		case '#':
			if (lexer.index == 0 && lexer.peek(1) == '!')
			{
				return lex_line_comment(lexer);
			}
			return lex_identifier(lexer);
		default:
			if (is_digit(lexer.current)) return lex_number(lexer);
			if (is_ident(lexer.current)) return lex_identifier(lexer);

			if (lexer.current != 0)
			{
				int len = 1;
				while ((lexer.peek(len) & 0xC0) == 0x80) len++;
				Token err = lexer.emit(ERROR, lexer.get_string(lexer.index, len));
				diagnostics::error(lexer.ctx, err.range, "Unexpected character: %s", err.value);
				return err;
			}
			break;
	}

	return {
		.kind = EOF,
		.range = {
			.start = lexer.location,
			.end = lexer.location
		},
		.value = lexer.get_string(lexer.index, 0)
	};
}

fn TokenKind categorize_identifier(Lexer* self, String text)
{
	if (text.len == 0) return ERROR;

	char prefix     = text[0];
	String base;

	if (prefix == '@' && text.len == 1)
	{
		return AT;
	}

	if (prefix == '@' || prefix == '$' || prefix == '#')
	{
		base = text[1 : text.len - 1];

		if (prefix == '$')
		{
			TokenKind kind = lookup_keyword(text);
			if (kind != IDENT) return kind;
		}
	}
	else
	{
		base = text;
		TokenKind kind = lookup_keyword(base);
		if (kind != IDENT) return kind;
	}

	while (base.len > 0 && base[0] == '_')
	{
		base = base[1..];
	}

	bool is_type  = false;
	bool is_const = false;

	if (base.len > 0)
	{
		char first_char = base[0];
		if (first_char >= 'A' && first_char <= 'Z')
		{
			if (is_all_upper(base))
			{
				is_const = true;
			}
			else
			{
				is_type = true;
			}
		}
	}

	if (prefix == '@')
	{
		if (is_const) return AT_CONST_IDENT;
		if (is_type) return AT_TYPE_IDENT;
		return AT_IDENT;
	}
	if (prefix == '$')
	{
		if (is_const) return CT_CONST_IDENT;
		if (is_type) return CT_TYPE_IDENT;
		return CT_IDENT;
	}
	if (prefix == '#')
	{
		if (is_const) return HASH_CONST_IDENT;
		if (is_type) return HASH_TYPE_IDENT;
		return HASH_IDENT;
	}

	if (is_const) return CONST_IDENT;
	if (is_type) return TYPE_IDENT;
	return IDENT;
}
