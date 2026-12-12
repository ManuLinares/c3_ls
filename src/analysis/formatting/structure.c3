module lsp::analysis::formatting;
import analyzer, std::collections::list, std::collections::map;

enum TokenRole : char
{
	NONE,
	BIT_RANGE_COLON,
	FN_BODY_BRACE,
	CAST_CLOSE,
	INIT_OPEN,
	INIT_CLOSE,
	POINTER_STAR,
	UNARY_OP,
	SLICE_COLON,
	GENERIC_OPEN,
	GENERIC_CLOSE,
	SWITCH_OPEN,
	TYPE_BODY_OPEN,
	ENUM_BODY_OPEN,
	DECL_GENERIC_OPEN,
	DECL_GENERIC_CLOSE,
	<* The `(` of interfaces or associated values in a type declaration header. *>
	DECL_PAREN,
	BACKING_COLON,
	TERNARY_QUESTION,
	TERNARY_COLON,
	<* The `case`, `default`, `$case` or `$default` starting a switch case. *>
	CASE_START,
	CASE_COLON,
	<* The `:` ending the header of `$if`, `$for` or `$foreach`. *>
	CT_HEADER_COLON,
	<* The `:` ending the header of `$switch`. *>
	CT_SWITCH_COLON,
	<* The `:` between the variables and the collection of a `foreach` or `$foreach`. *>
	FOREACH_COLON,
	<* A `;` separating the parts of a `$for` header, which may have no parentheses. *>
	CT_FOR_SEMICOLON,
}

<*
 Which wrap groups break first: the highest.
*>
enum WrapPriority : char
{
	NONE,
	BINARY,
	LIST,
	METHOD_CHAIN,
}

<*
 A place where a line too long may break before a token. A line breaks
 at every point of the group with the highest priority on it, the
 outermost of those groups first: the one starting first, then the
 longest. `indent` is added to the line's indent. A forced group breaks
 even when the line fits, and so do the groups holding it.
*>
struct WrapPoint
{
	ulong group;
	sz group_start;
	sz group_end;
	WrapPriority priority;
	char indent;
	bool forced;
	<* The line breaks under the group's first token when align_string_concat is set. *>
	bool aligns_to_group;
	<* Marks where the group starts, for `aligns_to_group`; never a place to break. *>
	bool is_anchor;
	<* Puts an opening brace on its own line; used only with brace_style ALLMAN. *>
	bool before_brace;
	<* The group's items share lines, as many as fit, with initializer_wrap fill. *>
	bool fills;
}

<*
 Places alignment pads: starts and ends of declarations whose `=` lines
 up with their neighbours', and those `=`.
*>
bitstruct AlignFlags : char
{
	bool start;
	bool op;
	<* The `=` of a value that is a call. *>
	bool op_call;
	bool end;
}

struct TokenInfo
{
	TokenRole role;
	AlignFlags align;
	WrapPoint wrap;
	<* The first literal of a concatenation of string literals, as an anchor. *>
	WrapPoint anchor;
}

<*
 Syntax of the tokens from index `base` on.
*>
struct TokenSyntax
{
	sz base;
	TokenInfo[] tokens;
	<* Takes what is written about tokens out of range, so it is dropped. *>
	TokenInfo outside;
}

fn TokenSyntax new_syntax(Allocator allocator, sz base, sz len) @local => { .base = base, .tokens = alloc::new_array(allocator, TokenInfo, len) };

fn bool TokenSyntax.covers(&self, sz index) => index >= self.base && index - self.base < self.tokens.len;
fn TokenInfo TokenSyntax.info(&self, sz index) => self.covers(index) ? self.tokens[index - self.base] : {};
fn TokenRole TokenSyntax.role(&self, sz index) => self.info(index).role;

<*
 The token at `index`, for writing; `outside` when it is not covered.
*>
fn TokenInfo* TokenSyntax.at(&self, sz index) => self.covers(index) ? &self.tokens[index - self.base] : &self.outside;

struct SyntaxTagger @local
{
	Lexer* lexer;
	TokenSyntax syntax;
	<* The ternary starting each chain of ternaries nested in the condition's alternatives or consequences, by node id. *>
	HashMap{ulong, Node*} chain_roots;
}

fn sz SyntaxTagger.index_at(&self, Location start) => self.lexer.first_token_at(start);

fn bool SyntaxTagger.is(&self, sz index, TokenKind kind) => index < self.lexer.tokens.len() && self.lexer.tokens[index].kind == kind;

fn void SyntaxTagger.tag(&self, sz index, TokenKind kind, TokenRole role)
{
	if (self.is(index, kind)) self.syntax.at(index).role = role;
}

fn void SyntaxTagger.wrap_before(&self, sz index, Node* group, WrapPriority priority, char indent, bool forced = false)
{
	self.syntax.at(index).wrap = { .group = group.id, .group_start = self.index_at(group.range.start), .group_end = self.index_at(group.range.end), .priority = priority, .indent = indent, .forced = forced };
}

<*
 Index of the bracket closing the `(`, `[` or `{` at `open`, or `tokens.len`.
 @require open >= 0
*>
fn sz matching_close(Token[] tokens, sz open)
{
	TokenKind opener = tokens[open].kind;
	TokenKind closer = opener == LPAREN ? RPAREN : opener == LBRACKET ? RBRACKET : RBRACE;
	int depth = 0;
	for (sz i = open; i < tokens.len; i++)
	{
		if (tokens[i].kind == opener) depth++;
		if (tokens[i].kind == closer && !--depth) return i;
	}
	return tokens.len;
}

<*
 Tags the brace at `open` and the one closing it as generic arguments.
 @param [&in] tagger
*>
fn void tag_generic_braces(SyntaxTagger* tagger, sz open) @local
{
	if (!tagger.is(open, LBRACE)) return;
	sz close = matching_close(tagger.lexer.tokens.array_view(), open);
	if (close == tagger.lexer.tokens.len()) return;
	tagger.syntax.at(open).role = GENERIC_OPEN;
	tagger.syntax.at(close).role = GENERIC_CLOSE;
}

<*
 Tags the header of the type declaration starting at `first`: the `(`
 of its interfaces or associated values, the `:` before its backing
 type, and the `{` opening its body.
 @param [&in] tagger
*>
fn void tag_type_header(SyntaxTagger* tagger, sz first, TokenRole body) @local
{
	Token[] tokens = tagger.lexer.tokens.array_view();
	int depth = 0;
	for (sz i = first; i < tokens.len; i++)
	{
		switch (tokens[i].kind)
		{
			case LPAREN:
				TokenKind before = i ? tokens[i - 1].kind : ERROR;
				if (!depth && (before == TYPE_IDENT || before.is_base_type())) tagger.syntax.at(i).role = DECL_PAREN;
				depth++;
			case RPAREN:
				depth--;
			case COLON:
				if (!depth) tagger.syntax.at(i).role = BACKING_COLON;
			case LBRACE:
				if (!depth) tagger.syntax.at(i).role = body;
				return;
			case EOS:
				return;
			default:
				break;
		}
	}
}

<*
 Wrap points before each of `items` and before the token closing them,
 which follows the last item and its comma. A trailing comma forces them.
*>
fn void wrap_list(SyntaxTagger* tagger, Node* group, NodeArray items, TokenKind closer, bool fills = false) @local
{
	if (!items.len) return;
	sz after = tagger.index_at(items[^1].range.end);
	bool forced = tagger.is(after, COMMA);
	if (forced) after++;
	foreach (item : items)
	{
		sz index = tagger.index_at(item.range.start);
		tagger.wrap_before(index, group, LIST, 1, forced);
		tagger.syntax.at(index).wrap.fills = fills;
	}
	if (tagger.is(after, closer)) tagger.wrap_before(after, group, LIST, 0, forced);
}

<*
 Flags the start and end of the declaration `node` and its `=`, or the
 values of an enum constant, for alignment.
 @param [&in] tagger
 @param [&in] node
*>
fn void tag_alignable(SyntaxTagger* tagger, Node* node, VarDecl* decl) @local
{
	Token[] tokens = tagger.lexer.tokens.array_view();
	sz first = tagger.index_at(node.range.start);
	if (try contract = decl.contract.get()) first = tagger.index_at(contract.range.end);
	sz last = tagger.index_at(node.range.end);
	if (first >= tokens.len || last == 0 || last > tokens.len) return;
	tagger.syntax.at(last - 1).align.end = true;
	while (first > 0 && tokens[first - 1].range.start.line == tokens[first].range.start.line)
	{
		switch (tokens[first - 1].kind)
		{
			case EOS:
			case LBRACE:
			case RBRACE:
			case LPAREN:
			case COMMA:
			case COLON:
				break;
			default:
				first--;
				continue;
		}
		break;
	}
	tagger.syntax.at(first).align.start = true;
	if (try init = decl.init_expr.get())
	{
		sz op = tagger.index_at(init.range.start);
		Node* call = init;
		while (call.kind == POST_UNARY_EXPR) call = call.as(PostUnaryExpr).expr;
		if (op > 0 && tokens[op - 1].kind == EQ)
		{
			AlignFlags* flags = &tagger.syntax.at(op - 1).align;
			flags.op = true;
			flags.op_call = call.kind == CALL_EXPR;
		}
	}
	else if (try values = decl.assoc_values.get())
	{
		sz op = tagger.index_at(values.range.start);
		tagger.syntax.at(op).align.op = true;
	}
}

<*
 Wrap points before each string literal that continues the one before
 it, for the tokens from `first` to `last`.
 @param [&in] tagger
*>
fn void tag_concatenations(SyntaxTagger* tagger, sz first, sz last) @local
{
	Token[] tokens = tagger.lexer.tokens.array_view();
	sz i = first;
	while (i <= last && i < tokens.len)
	{
		sz end = i + 1;
		while (end <= last && end < tokens.len && tokens[i].kind == STRING_LITERAL && tokens[end].kind == STRING_LITERAL) end++;
		if (end - i > 1)
		{
			ulong group = (1ul << 63) | (ulong)i;
			tagger.syntax.at(i).anchor = { .group = group, .group_start = i, .group_end = end - 1, .priority = LIST, .aligns_to_group = true, .is_anchor = true };
			for (sz k = i + 1; k < end; k++) tagger.syntax.at(k).wrap = { .group = group, .group_start = i, .group_end = end - 1, .priority = LIST, .indent = 1, .aligns_to_group = true };
		}
		i = end;
	}
}

<*
 Tags the `&` before by-reference names in `node`, as in `&self` or
 `[&in]`, up to its attributes or `=`.
 @param [&in] tagger
 @param [&in] node
*>
fn void tag_reference_amps(SyntaxTagger* tagger, Node* node) @local
{
	Token[] tokens = tagger.lexer.tokens.array_view();
	for (sz i = tagger.index_at(node.range.start); i + 1 < tokens.len && tokens[i].range.start.before(node.range.end); i++)
	{
		if (tokens[i].kind == EQ || tokens[i].kind == AT_IDENT) return;
		if (tokens[i].kind == AMP && tokens[i + 1].kind == IDENT) tagger.syntax.at(i).role = UNARY_OP;
	}
}

<*
 Tags the `:` ending a `$for` or `$foreach` header, the first one from
 `index` on past `;` and the `)` closing a parenthesized header.
 @param [&in] tagger
*>
fn sz tag_ct_header_colon(SyntaxTagger* tagger, sz index) @local
{
	while (tagger.is(index, EOS) || tagger.is(index, RPAREN)) index++;
	tagger.tag(index, COLON, CT_HEADER_COLON);
	return index;
}

<*
 Index of the first token of `node` after its contract.
*>
fn sz header_start(SyntaxTagger* tagger, Node* node, NullableNode contract) @local
{
	if (try doc = contract.get()) return tagger.index_at(doc.range.end);
	return tagger.index_at(node.range.start);
}

fn ChildVisitResult tag_syntax(Node* node, Node* parent, void* data) @local
{
	SyntaxTagger* tagger = data;
	switch (node.kind)
	{
		case FN_DECL:
		case MACRO_DECL:
			bool is_fn = node.kind == FN_DECL;
			if (try open = node.fn_body().get()) tagger.tag(tagger.index_at(open.range.start), LBRACE, FN_BODY_BRACE);
			wrap_list(tagger, node, is_fn ? node.as(FnDecl).params : node.as(MacroDecl).params, RPAREN);
		case CAST_EXPR:
			sz operand = tagger.index_at(node.as(CastExpr).operand.range.start);
			if (operand) tagger.tag(operand - 1, RPAREN, CAST_CLOSE);
		case CONTRACT_PARAM:
			tag_reference_amps(tagger, node);
		case VAR_DECL:
			VarDecl* decl = node.as(VarDecl);
			tag_reference_amps(tagger, node);
			bool is_variant = parent && parent.kind == ENUM_DECL;
			if (is_variant || decl.var_kind == VAR_LOCAL || decl.var_kind == VAR_GLOBAL) tag_alignable(tagger, node, decl);
			if (!parent || parent.kind != STRUCT_DECL || !parent.as(StructDecl).is_bitstruct) break;
			Token[] tokens = tagger.lexer.tokens.array_view();
			for (sz i = tagger.index_at(node.range.start); i < tokens.len && tokens[i].range.start.before(node.range.end); i++)
			{
				if (tokens[i].kind != COLON) continue;
				tagger.syntax.at(i).role = BIT_RANGE_COLON;
				break;
			}
		case CALL_EXPR:
			wrap_list(tagger, node, node.as(CallExpr).args, RPAREN);
		case TYPE_EXPR:
			TypeExpr* type = node.as(TypeExpr);
			if (type.type_kind == TYPE_GENERIC) tag_generic_braces(tagger, tagger.index_at(type.generic.base.range.end));
			Token[] tokens = tagger.lexer.tokens.array_view();
			int depth = 0;
			for (sz i = tagger.index_at(node.range.start); i < tokens.len && tokens[i].range.start.before(node.range.end); i++)
			{
				switch (tokens[i].kind)
				{
					case LPAREN: depth++;
					case RPAREN: depth--;
					case ASTERISK: if (!depth) tagger.syntax.at(i).role = POINTER_STAR;
					default: break;
				}
			}
		case UNARY_EXPR:
			sz op = tagger.index_at(node.range.start);
			if (!tagger.syntax.role(op)) tagger.syntax.at(op).role = UNARY_OP;
		case RANGE_EXPR:
			RangeExpr* range = node.as(RangeExpr);
			sz separator = tagger.index_at(range.start.get().range.end ?? node.range.start);
			tagger.tag(separator, COLON, SLICE_COLON);
			if (range.start_from_end) tagger.tag(tagger.index_at(range.start.get().range.start ?? node.range.start) - 1, BIT_XOR, UNARY_OP);
			if (range.end_from_end) tagger.tag(tagger.index_at(range.end.get().range.start ?? node.range.start) - 1, BIT_XOR, UNARY_OP);
		case VAARG_EXPR:
			VaargExpr* vaarg = node.as(VaargExpr);
			if (vaarg.start_from_end) tagger.tag(tagger.index_at(vaarg.expr.get().range.start ?? node.range.start) - 1, BIT_XOR, UNARY_OP);
		case FAULTDEF_DECL:
			NodeArray faults = node.as(FaultdefDecl).faults;
			if (!faults.len) break;
			sz open = tagger.index_at(faults[0].range.start) - 1;
			if (!tagger.is(open, LBRACE))
			{
				foreach (item : faults) tagger.wrap_before(tagger.index_at(item.range.start), node, LIST, 1);
				break;
			}
			tagger.syntax.at(open).role = INIT_OPEN;
			wrap_list(tagger, node, faults, RBRACE);
			bool forced = tagger.syntax.info(tagger.index_at(faults[0].range.start)).wrap.forced;
			tagger.syntax.at(open).wrap = { .group = node.id, .group_start = tagger.index_at(node.range.start), .group_end = tagger.index_at(node.range.end), .priority = LIST, .forced = forced, .before_brace = true };
		case INITIALIZER_LIST_EXPR:
			tagger.tag(tagger.index_at(node.range.start), LBRACE, INIT_OPEN);
			tagger.tag(tagger.index_at(node.range.end) - 1, RBRACE, INIT_CLOSE);
			wrap_list(tagger, node, node.as(InitializerListExpr).exprs, RBRACE, fills: true);
		case BINARY_EXPR:
			sz op = tagger.index_at(node.as(BinaryExpr).left.range.end);
			if (op >= tagger.lexer.tokens.len()) break;
			switch (tagger.lexer.tokens[op].kind)
			{
				case LESS:
				case LESS_EQ:
				case GREATER:
				case GREATER_EQ:
					break;
				default:
					tagger.wrap_before(op, node, BINARY, 1);
			}
		case TERNARY_EXPR:
			TernaryExpr* ternary = node.as(TernaryExpr);
			Node* root = tagger.chain_roots.get(node.id) ?? null;
			bool in_chain = root || ternary.then_expr.kind == TERNARY_EXPR || ternary.else_expr.kind == TERNARY_EXPR;
			if (!root) root = node;
			if (ternary.then_expr.kind == TERNARY_EXPR) tagger.chain_roots.set(ternary.then_expr.id, root);
			if (ternary.else_expr.kind == TERNARY_EXPR) tagger.chain_roots.set(ternary.else_expr.id, root);
			sz question = tagger.index_at(ternary.cond.range.end);
			sz colon = tagger.index_at(ternary.then_expr.range.end);
			tagger.tag(question, QUESTION, TERNARY_QUESTION);
			tagger.tag(colon, COLON, TERNARY_COLON);
			if (!in_chain) tagger.wrap_before(question, node, LIST, 1);
			tagger.wrap_before(colon, root, LIST, 1);
		case ACCESS_EXPR:
			Node* left = node.as(AccessExpr).left;
			if (!parent || parent.kind != CALL_EXPR || left.kind != CALL_EXPR) break;
			sz dot = tagger.index_at(left.range.end);
			if (tagger.is(dot, DOT)) tagger.wrap_before(dot, node, METHOD_CHAIN, 1);
		case GENERIC_IDENT_EXPR:
			tag_generic_braces(tagger, tagger.index_at(node.as(GenericIdentExpr).left.range.end));
		case GENERIC_DECL:
			tagger.tag(tagger.index_at(node.range.start), LESS, DECL_GENERIC_OPEN);
			tagger.tag(tagger.index_at(node.range.end) - 1, GREATER, DECL_GENERIC_CLOSE);
		case SWITCH_STMT:
			Token[] tokens = tagger.lexer.tokens.array_view();
			int depth = 0;
			for (sz i = tagger.index_at(node.range.start); i < tokens.len; i++)
			{
				if (tokens[i].kind == LPAREN) depth++;
				if (tokens[i].kind == RPAREN) depth--;
				if (tokens[i].kind != LBRACE || depth) continue;
				tagger.syntax.at(i).role = SWITCH_OPEN;
				break;
			}
		case CASE_STMT:
			CaseStmt* label = node.as(CaseStmt);
			tagger.syntax.at(tagger.index_at(node.range.start)).role = CASE_START;
			tagger.tag(tagger.index_at((label.to_expr.get() ?? label.expr).range.end), COLON, CASE_COLON);
		case DEFAULT_STMT:
			sz keyword = tagger.index_at(node.range.start);
			tagger.syntax.at(keyword).role = CASE_START;
			tagger.tag(keyword + 1, COLON, CASE_COLON);
		case CT_IF_STMT:
			tagger.tag(tagger.index_at(node.as(CtIfStmt).expr.range.end), COLON, CT_HEADER_COLON);
		case CT_SWITCH_STMT:
			sz colon = tagger.index_at(node.range.start) + 1;
			if (try cond = node.as(CtSwitchStmt).cond.get()) colon = tagger.index_at(cond.range.end);
			tagger.tag(colon, COLON, CT_SWITCH_COLON);
		case CT_FOR_STMT:
			CtForStmt* loop = node.as(CtForStmt);
			sz keyword = tagger.index_at(node.range.start);
			Node*? last = loop.incr.get() ?? loop.cond.get() ?? loop.init.get();
			sz colon = tag_ct_header_colon(tagger, tagger.index_at(last.range.end) ?? (keyword + 1));
			for (sz i = keyword; i < colon; i++) tagger.tag(i, EOS, CT_FOR_SEMICOLON);
		case CT_FOREACH_STMT:
			CtForeachStmt* loop = node.as(CtForeachStmt);
			tagger.tag(tagger.index_at(loop.value.range.end), COLON, FOREACH_COLON);
			tag_ct_header_colon(tagger, tagger.index_at(loop.expr.range.end));
		case FOREACH_STMT:
			tagger.tag(tagger.index_at(node.as(ForeachStmt).variable.range.end), COLON, FOREACH_COLON);
		case STRUCT_DECL:
			tag_type_header(tagger, header_start(tagger, node, node.as(StructDecl).contract), TYPE_BODY_OPEN);
		case INTERFACE_DECL:
			tag_type_header(tagger, header_start(tagger, node, node.as(InterfaceDecl).contract), TYPE_BODY_OPEN);
		case ENUM_DECL:
			tag_type_header(tagger, header_start(tagger, node, node.as(EnumDecl).contract), ENUM_BODY_OPEN);
		default:
			break;
	}
	return RECURSE;
}

<*
 What each of `tokens` is in the syntax of `sf`, which has the same
 tokens plus comments.
 @param [&in] sf
*>
fn TokenSyntax token_syntax(Allocator allocator, SourceFile* sf, Token[] tokens)
{
	sz code_len = sf.lexer.tokens.len();
	SyntaxTagger tagger = { sf.lexer, new_syntax(tmem, 0, code_len), {} };
	tagger.chain_roots.tinit();
	foreach (stmt : sf.ast.statements)
	{
		cursor::visit(stmt, null, { .on_enter = &tag_syntax }, &tagger);
	}
	tag_concatenations(&tagger, 0, code_len - 1);
	TokenSyntax syntax = new_syntax(allocator, 0, tokens.len);
	sz code_index = 0;
	foreach (i, tok : tokens)
	{
		if (tok.kind == LINE_COMMENT || tok.kind == BLOCK_COMMENT) continue;
		syntax.tokens[i] = tagger.syntax.info(code_index++);
	}
	return syntax;
}

<*
 What the tokens of `sf` from `first` to `last`, which `node` spans,
 are in its syntax.
*>
fn TokenSyntax node_syntax(Allocator allocator, SourceFile* sf, Node* node, sz first, sz last)
{
	SyntaxTagger tagger = { sf.lexer, new_syntax(allocator, first, last - first + 1), {} };
	tagger.chain_roots.tinit();
	cursor::visit(node, null, { .on_enter = &tag_syntax }, &tagger);
	tag_concatenations(&tagger, first, last);
	return tagger.syntax;
}
