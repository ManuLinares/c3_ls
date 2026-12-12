module lsp::analysis::completion;
import analyzer::core, analyzer::cursor, analyzer::lexer, analyzer::parser, analyzer::sema, std::collections, std::sort, lsp, uri;

enum ScopeKind
{
	NONE,
	IMPORT,
	GLOBAL,
	PARAMETER,
	CONTAINER,
	ENUM,
	EXECUTION,
	EXPRESSION,
	TYPE_ASSIGNMENT,
	ATTRIBUTE
}

enum AttributeTargetKind : char
{
	NONE,
	ANY,
	FUNCTION,
	TYPE,
	VARIABLE,
	FIELD,
	ENUM,
	ENUM_MEMBER,
	MODULE,
	IMPORT,
	PARAMETER,
	CALL,
	ATTRDEF,
	SWITCH,
	VECTOR_TYPE,
	FAULT,
	CONTRACT
}

enum LspAccessKind
{
	NONE,
	INSTANCE,
	STATIC
}

struct Context
{
	Uri uri;
	LspPosition position;
	<* `position` as an analyzer location. *>
	Location loc;
	sz offset;
	LspWorkspace* ws;
	SourceFile* sf;
	Allocator allocator;
	String prefix;
	ScopeKind scope;
	AttributeTargetKind attr_target;
	LspAccessKind access;
	String base_identifier;
	String expected_type;
	String caller_mod;
	bool missing_second_colon;
	bool is_designated_initializer;
	bool designated_has_dot;
	NullableNode switch_node;
	bool is_stmt;
}

struct LocalCollectorContext
{
	Context* ctx;
	Location loc;
	List{CompletionItem}* items;
	HashSet{String} seen;
	bool skip_try_bindings;
}

// ---------------------------------------------------------------------------
// Matching & Common Helpers
// ---------------------------------------------------------------------------

<*
 Replaces the typed prefix with `text`; needed where the client does not count the prefix's sigil as part of the word.
*>
fn TextEdit* replace_typed(Context* ctx, String text) @local
{
	LspPosition start = { .line = ctx.position.line, .character = ctx.position.character - (uint)ctx.prefix.len };
	return alloc::new(tmem, TextEdit, { .range = { .start = start, .end = ctx.position }, .newText = text });
}

fn bool fuzzy_match(String target, String prefix)
{
	if (prefix.len == 0) return true;
	if (prefix.starts_with("@")) prefix = prefix[1..];
	if (target.starts_with("@")) target = target[1..];
	if (prefix.len == 0) return true;
	if (target.len < prefix.len) return false;

	if (target.starts_with(prefix)) return true;

	sz pi = 0;
	sz ti = 0;
	while (ti < target.len && pi < prefix.len)
	{
		char tc = (target[ti] >= 'A' && target[ti] <= 'Z') ? target[ti] + 32 : target[ti];
		char pc = (prefix[pi] >= 'A' && prefix[pi] <= 'Z') ? prefix[pi] + 32 : prefix[pi];
		if (tc == pc)
		{
			pi++;
		}
		ti++;
	}

	return pi == prefix.len;
}

fn bool has_lparen_ahead(Context* ctx) @local
{
	if (!ctx.sf) return false;
	sz scan = ctx.offset;
	while (scan < ctx.sf.content.len && (ctx.sf.content[scan] == ' ' || ctx.sf.content[scan] == '\t')) scan++;
	return scan < ctx.sf.content.len && ctx.sf.content[scan] == '(';
}

<*
 Whether the completed word directly follows `=>`, so it starts an expression body.
 @param [&in] ctx
*>
fn bool follows_arrow(Context* ctx) @local
{
	if (!ctx.sf || ctx.offset > ctx.sf.content.len) return false;
	sz p = ctx.offset - ctx.prefix.len;
	while (p > 0 && (ctx.sf.content[p - 1] == ' ' || ctx.sf.content[p - 1] == '\t')) p--;
	return p >= 2 && ctx.sf.content[p - 2:2] == "=>";
}

fn void append_snippet_text(DString* out, String text) @local
{
	foreach (c : text)
	{
		if (c == '$' || c == '}' || c == '\\') out.append_char('\\');
		out.append_char(c);
	}
}

<*
 A required parameter of a call; `named` when it must be passed by name.
*>
struct CallParam
{
	String name;
	bool named;
}

<*
 Appends `params` to `out` as numbered snippet placeholders separated by
 commas, a named one as `name: ${n:name}`. Returns how many it appended.
*>
fn int append_placeholders(DString* out, CallParam[] params) @local
{
	foreach (i, param : params)
	{
		if (i) out.append(", ");
		if (param.named) out.appendf("%s: ", param.name);
		out.appendf("${%d:", i + 1);
		append_snippet_text(out, param.name);
		out.append_char('}');
	}
	return (int)params.len;
}

<*
 Call text for a function or macro: required parameters become placeholders,
 body parameters keep their declared names, which are valid as written, and a
 trailing body gets a block holding the cursor.
 Parameters with defaults and variadic parameters are left out, so required
 parameters after a left-out one are named.
 @param [&inout] format
*>
fn String call_insert_text(Context* ctx, String name, NodeArray params, bool is_method, NullableNode body_params, bool is_void, InsertTextFormat* format) @local
{
	*format = PLAIN_TEXT;
	if (has_lparen_ahead(ctx)) return name;

	DString out;
	out.tinit();
	out.append(name);
	out.append_char('(');
	List{CallParam} required;
	required.tinit();
	bool skipped = false;
	foreach (i, param : params)
	{
		if (i == 0 && is_method) continue;
		if (!param || param.kind != VAR_DECL) continue;
		VarDecl* vd = param.as(VarDecl);
		Ident*? param_name = vd.name.get();
		if (catch param_name) continue;
		if (vd.var_flags.is_variadic || vd.var_flags.is_macro_optional_ellipsis) continue;
		if (@ok(vd.init_expr.get()))
		{
			skipped = true;
			continue;
		}
		required.push({ param_name.text, skipped });
	}
	int placeholders = append_placeholders(&out, required.array_view());

	if (try body_node = body_params.get())
	{
		BodyParamDecl* body = body_node.as(BodyParamDecl);
		bool has_body_names;
		foreach (param : body.params)
		{
			if (!param || param.kind != VAR_DECL) continue;
			Ident*? param_name = param.as(VarDecl).name.get();
			if (catch param_name) continue;
			out.append(has_body_names ? ", " : "; ");
			has_body_names = true;
			append_snippet_text(&out, param_name.text);
		}
		out.append(")\n{\n\t$0\n}");
		if (ctx.is_stmt && !follows_arrow(ctx)) out.append_char(';');
		*format = SNIPPET;
		return out.str_view();
	}

	out.append_char(')');
	if (is_void && ctx.is_stmt) out.append_char(';');
	if (placeholders) *format = SNIPPET;
	return out.str_view();
}

<*
 The type a use of the symbol has, matched against the expected type.
*>
fn String value_type(Node* node, String symbol_name) @local
{
	switch (node.kind)
	{
		case FN_DECL:
			FnDecl* fd = node.as(FnDecl);
			return cursor::raw_type_identifier(fd.ret_type) ?? cursor::spelling(fd.ret_type, tmem);
		case MACRO_DECL:
			if (try rt = node.as(MacroDecl).ret_type.get()) return cursor::raw_type_identifier(rt) ?? cursor::spelling(rt, tmem);
			return "";
		case INTERFACE_DECL:
		case STRUCT_DECL:
		case ENUM_DECL:
			return symbol_name;
		case FAULT_DECL:
			return "fault";
		case VAR_DECL:
			return cursor::raw_type_identifier(node.as(VarDecl).type.get()) ?? "";
		default:
			return "";
	}
}

<*
 Leading part of a symbol's `sortText`.
 @param [&in] ctx
*>
fn String rank_prefix(Context* ctx, String symbol_name, String node_type) @local
{
	if (ctx.expected_type.len > 0 && node_type.len > 0 && node_type == ctx.expected_type) return "0001";
	if (ctx.prefix.len > 0 && symbol_name.starts_with(ctx.prefix)) return "0002";
	if (ctx.prefix.len > 0) return "0008";
	return "0010";
}

fn void add_symbol_completion(
	Context* ctx,
	List{CompletionItem}* items,
	String symbol_name,
	Node* node,
	String base_identifier,
	String prefix = "",
	String qualifier = ""
)
{
	if (!node) return;

	// An alias of a function or variable completes like what it names.
	Node* named = query::aliased_declaration(ctx.ws.ctx, node);
	CompletionItemKind item_kind = analysis::to_completion_kind(named);
	String insert_text = symbol_name;

	bool replaces_typed_at = qualifier.len > 0 && prefix.starts_with("@");
	if (qualifier.len > 0)
	{
		insert_text = string::tformat("%s%s", qualifier, symbol_name);
	}
	else if (prefix.starts_with("@"))
	{
		insert_text = symbol_name.strip_prefix("@");
	}

	InsertTextFormat format = PLAIN_TEXT;
	String node_type = value_type(named, symbol_name);

	switch (named.kind)
	{
		case FN_DECL:
			FnDecl* fd = named.as(FnDecl);
			insert_text = call_insert_text(ctx, insert_text, fd.params, @ok(fd.associated_type.get()), {}, node_type == "void", &format);
		case MACRO_DECL:
			MacroDecl* md = named.as(MacroDecl);
			insert_text = call_insert_text(ctx, insert_text, md.params, @ok(md.associated_type.get()), md.body_params, !@ok(md.ret_type.get()) || node_type == "void", &format);
		default:
			break;
	}

	if (ctx.missing_second_colon && ctx.access == STATIC)
	{
		insert_text = string::tformat(":%s", insert_text);
	}

	String filter_text = symbol_name.strip_prefix("@");
	TextEdit* text_edit = null;
	if (replaces_typed_at)
	{
		// The client leaves the typed `@` in place, so the module path can only go before it by replacing it.
		text_edit = replace_typed(ctx, insert_text);
		filter_text = symbol_name;
	}

	items.push(
	{
		.label = symbol_name,
		.kind = item_kind,
		.detail = declaration::signature(ctx.ws.ctx, node, symbol_name, true),
		.insertText = insert_text,
		.insertTextFormat = format,
		.filterText = filter_text,
		.sortText = string::tformat("%s%s_%s", rank_prefix(ctx, symbol_name, node_type), query::is_module_visible_at(ctx.ws.ctx, ctx.sf, ctx.loc, base_identifier) ? "" : "z", symbol_name),
		.data = base_identifier.len ? string::tformat("symbol:%s:%s", base_identifier, symbol_name) : string::tformat("symbol:%s", symbol_name),
		.textEdit = text_edit
	}
	);
}

<*
 Whether the cursor follows a `(` that no callee or keyword precedes, which
 opens a cast or a group: types rank first there, values still fit.
 @param [&in] ctx
*>
fn bool may_open_cast(Context* ctx) @local
{
	if (!ctx.sf || ctx.offset == 0 || ctx.offset > ctx.sf.content.len) return false;
	String text = ctx.sf.content[:ctx.offset - ctx.prefix.len].trim_right(" \t");
	if (!text.ends_with("(")) return false;
	text = text[:^1].trim_right(" \t");
	return !text.len || (!lexer::is_ident(text[^1]) && text[^1] != ')' && text[^1] != ']');
}

fn bool is_type_position(Context* ctx)
{
	if (ctx.scope == CONTAINER) return true;
	if (!ctx.sf || ctx.offset == 0 || ctx.offset > ctx.sf.content.len) return false;

	sz p = ctx.offset - ctx.prefix.len;
	while (p > 0 && (ctx.sf.content[p - 1] == ' ' || ctx.sf.content[p - 1] == '\t'))
	{
		p--;
	}
	if (p == 0) return ctx.scope == GLOBAL;

	char prev_char = ctx.sf.content[p - 1];

	if (prev_char == '{')
	{
		sz bp = p - 1;
		while (bp > 0 && (ctx.sf.content[bp - 1] == ' ' || ctx.sf.content[bp - 1] == '\t')) bp--;
		sz word_end = bp;
		while (bp > 0 && lexer::is_ident(ctx.sf.content[bp - 1])) bp--;
		if (word_end > bp && ctx.sf.content[bp] >= 'A' && ctx.sf.content[bp] <= 'Z') return true;
		return false;
	}

	if (prev_char == '<') return true;

	if (prev_char == '=')
	{
		if (ctx.scope == TYPE_ASSIGNMENT) return false;

		foreach (stmt : ctx.sf.ast.statements)
		{
			if (stmt && stmt.range.contains(ctx.loc))
			{
				return stmt.kind == TYPEDEF_DECL || stmt.kind == ALIAS_DECL;
			}
		}
		return false;
	}

	sz word_end = p;
	while (p > 0 && (lexer::is_ident(ctx.sf.content[p - 1]) || ctx.sf.content[p - 1] == '=' || ctx.sf.content[p - 1] == '>'))
	{
		p--;
	}
	String prev_word = ctx.sf.content[p : word_end - p].trim();

	if (prev_word == "fn" || prev_word == "macro") return true;
	if (prev_word == "const" || prev_word == "static" || prev_word == "tlocal" || prev_word == "extern" || prev_word == "inline") return true;

	if (prev_char == ':')
	{
		sz line_start = p - 1;
		while (line_start > 0 && ctx.sf.content[line_start - 1] != '\n') line_start--;
		String line_prefix = ctx.sf.content[line_start : p - 1 - line_start].trim_left();
		sz kw_end = 0;
		while (kw_end < line_prefix.len && !line_prefix[kw_end].is_space()) kw_end++;
		return constants::keyword_has_type_colon(line_prefix[:kw_end]);
	}

	if (prev_char == '(' || prev_char == ',')
	{
		sz scan = p - 1;
		while (scan > 0 && (ctx.sf.content[scan - 1] == ' ' || ctx.sf.content[scan - 1] == '\t')) scan--;
		sz kw_end = scan;
		while (scan > 0 && lexer::is_ident(ctx.sf.content[scan - 1])) scan--;
		String kw = ctx.sf.content[scan : kw_end - scan].trim();
		if (kw == "if" || kw == "while" || kw == "for" || kw == "foreach" || kw == "switch" || kw == "catch")
		{
			return false;
		}
		foreach (stmt : ctx.sf.ast.statements)
		{
			if (stmt && stmt.range.touches(ctx.loc) && (stmt.kind == FN_DECL || stmt.kind == MACRO_DECL))
			{
				if (!stmt.fn_body().contains(ctx.loc)) return true;
			}
		}
		// Elsewhere `(` opens a call, a cast or a group: values fit as well as types.
		return false;
	}

	return false;
}

// ---------------------------------------------------------------------------
// Candidate Providers
// ---------------------------------------------------------------------------

fn bool is_matching_target(AttributeTargetMask mask, AttributeTargetKind target)
{
	switch (target)
	{
		case ANY:
		case ATTRDEF:
			return true;
		case FUNCTION:
			return mask.is_function;
		case TYPE:
			return mask.is_type;
		case VARIABLE:
			return mask.is_variable;
		case FIELD:
			return mask.is_field;
		case ENUM:
			return mask.is_enum;
		case ENUM_MEMBER:
			return mask.is_enum_member;
		case MODULE:
			return mask.is_module;
		case IMPORT:
			return mask.is_import;
		case PARAMETER:
			return mask.is_parameter;
		case CALL:
			return mask.is_call;
		case SWITCH:
			return mask.is_switch;
		case VECTOR_TYPE:
			return mask.is_vector_type;
		case FAULT:
			return mask.is_fault;
		default:
			return false;
	}
}

fn void provide_keywords(Context* ctx, List{CompletionItem}* items)
{
	if (ctx.access != NONE) return;

	foreach (kw : Keyword::values)
	{
		switch (ctx.scope)
		{
			case GLOBAL:
				if (!kw.flags.is_top_level) continue;
			case CONTAINER:
				if (!kw.flags.is_container) continue;
			case EXECUTION:
				if (!kw.flags.is_statement && !kw.flags.is_expression) continue;
			case EXPRESSION:
			case TYPE_ASSIGNMENT:
				if (!kw.flags.is_expression) continue;
			default:
				break;
		}
		bool compile_time = kw.name[0] == '$';
		if (compile_time != ctx.prefix.starts_with("$")) continue;
		if (!fuzzy_match(kw.name, ctx.prefix)) continue;
		items.push(
		{
			.label = kw.name,
			.kind = KEYWORD,
			.detail = "Keyword",
			.insertText = kw.snippet ?: kw.name,
			.insertTextFormat = kw.snippet.len ? SNIPPET : PLAIN_TEXT,
			.filterText = kw.name,
			.sortText = string::tformat("0010_%s", kw.name)
		}
		);
	}
}

<*
 Labels of the statements enclosing `loc` that `jump` can name.
 @param [&in] ctx
*>
fn void provide_labels(Context* ctx, List{CompletionItem}* items, Location loc, TokenKind jump) @local
{
	foreach (i, stmt : query::enclosing_labeled(ctx.sf, loc))
	{
		Ident*? label = query::label_of(stmt);
		if (catch label) continue;
		String name = label.text;
		if (!fuzzy_match(name, ctx.prefix)) continue;
		switch (jump)
		{
			case CONTINUE:
				if (stmt.kind != FOR_STMT && stmt.kind != FOREACH_STMT && stmt.kind != WHILE_STMT && stmt.kind != DO_WHILE_STMT) continue;
			case NEXTCASE:
				if (stmt.kind == SWITCH_STMT) break;
				Node* cond = stmt.kind == IF_STMT ? stmt.as(IfStmt).condition : null;
				if (!cond || cond.kind != COND_EXPR) continue;
				NodeArray exprs = cond.as(CondExpr).exprs;
				if (!exprs.len || exprs[^1].kind != CATCH_EXPR) continue;
			default:
				break;
		}
		items.push(
		{
			.label = name,
			.kind = REFERENCE,
			.detail = declaration::text(ctx.ws.ctx, stmt, true),
			.insertText = jump == NEXTCASE ? string::tformat("%s: ", name) : name,
			.filterText = name,
			.sortText = string::tformat("0000_%04d", i)
		}
		);
	}
}

fn void provide_builtin_types(Context* ctx, List{CompletionItem}* items)
{
	if (ctx.access != NONE) return;

	String sort_prefix = is_type_position(ctx) || may_open_cast(ctx) ? "0001" : "0020";

	foreach (pt : PrimitiveType::values)
	{
		if (fuzzy_match(pt.name, ctx.prefix))
		{
			bool compile_time = pt.kind == COMPILE_TIME;
			items.push(
			{
				.label = pt.name,
				.kind = CLASS,
				.detail = compile_time ? "compile-time type" : "built-in type",
				.documentation = {
					.kind = MARKDOWN,
					.value = pt.doc
				},
				.insertText = pt.name,
				.filterText = pt.name,
				.sortText = string::tformat("%s%s_%s", sort_prefix, compile_time ? "z" : "", pt.name),
				.data = "property"
			}
			);
		}
	}

	if (fuzzy_match("String", ctx.prefix))
	{
		items.push(
		{
			.label = "String",
			.kind = CLASS,
			.detail = "built-in type",
			.insertText = "String",
			.filterText = "String",
			.sortText = string::tformat("%s_String", sort_prefix),
			.data = "property"
		}
		);
	}
}

fn void provide_builtin_attributes_for_target(Context* ctx, List{CompletionItem}* items, AttributeTargetKind target)
{
	String sort_prefix = "0001";

	// c3c deprecates `@if` on top-level declarations that are not generic.
	bool if_allowed = target == FIELD || target == ENUM_MEMBER || target == FAULT;
	if (!if_allowed && target != MODULE)
	{
		if (try top = query::enclosing_top_level(ctx.sf, ctx.loc))
		{
			if (top.fn_body().contains(ctx.loc))
			{
				if_allowed = target == VARIABLE;
			}
			else if (top.kind == INTERFACE_DECL)
			{
				if_allowed = target == FUNCTION;
			}
			else
			{
				if_allowed = query::is_generic_decl(ctx.ws.ctx, top);
				if (try receiver = cursor::raw_type_identifier(query::receiver_type_expr(top)) && try type = query::find_type_node_in_context(ctx.ws.ctx, ctx.sf, receiver, ctx.loc))
				{
					if_allowed = if_allowed || query::is_generic_decl(ctx.ws.ctx, type);
				}
			}
		}
	}

	foreach (attr : AttributeKind::values)
	{
		if (attr == AttributeKind.NONE) continue;
		if (!is_matching_target(attr.targets, target)) continue;
		if (attr == IF && !if_allowed) continue;
		if (!fuzzy_match(attr.str, ctx.prefix)) continue;

		String bare = attr.str[1..];
		String ins = ctx.prefix.starts_with("@") ? bare : attr.str;
		items.push(
		{
			.label = attr.str,
			.kind = KEYWORD,
			.detail = "built-in attribute",
			.documentation = {
				.kind = MARKDOWN,
				.value = attr.doc
			},
			.insertText = ins,
			.filterText = bare,
			.sortText = string::tformat("%s_%s", sort_prefix, attr.str),
			.data = "property"
		}
		);
	}
}

<*
 The contract tags c3c accepts before the declaration that follows the contract.
 @param [&in] ctx
*>
fn void provide_contract_tags(Context* ctx, List{CompletionItem}* items) @local
{
	Token[] tokens = ctx.sf.lexer.tokens.array_view();
	sz end = utils::tokens_before(ctx.sf, ctx.offset);
	sz start = end - 1;
	while (start > 0 && tokens[start].kind != DOCS_START) start--;
	while (end < tokens.len && tokens[end].kind != DOCS_END && tokens[end].kind != EOF) end++;
	sz decl = end + 1;
	if (decl < tokens.len && tokens[decl].kind == EXTERN) decl++;
	TokenKind kind = decl < tokens.len && tokens[end].kind == DOCS_END ? tokens[decl].kind : EOF;
	bool generic = decl + 2 < tokens.len && tokens[decl + 2].kind == LESS;
	if (kind == MODULE)
	{
		for (sz i = decl; i < tokens.len && tokens[i].kind != EOS && !generic; i++) generic = tokens[i].kind == LESS;
	}
	// A member, enum value or fault: the contract is inside its declaration.
	bool element;
	if (try top = query::enclosing_top_level(ctx.sf, ctx.loc) && top.range.start.before(tokens[start].range.start))
	{
		element = top.kind == STRUCT_DECL || top.kind == ENUM_DECL || top.kind == FAULTDEF_DECL;
	}

	// Functions and macros take every tag, and so does a contract not yet closed.
	bool all = kind == FN || kind == MACRO || kind == EOF;
	bool require = generic;
	bool returns = element || (!generic && (kind == MODULE || kind == ALIAS));
	bool deprecated = element || (kind != MODULE && (!generic || kind != ALIAS));
	foreach (tag : DocTag::values)
	{
		switch (tag)
		{
			case REQUIRE: if (!all && !require) continue;
			case RETURN: if (!all && !returns) continue;
			case DEPRECATED: if (!all && !deprecated) continue;
			default: if (!all) continue;
		}
		String label = string::tformat("@%s", tag.name);
		if (!fuzzy_match(label, ctx.prefix)) continue;
		items.push({
			.label = label,
			.kind = KEYWORD,
			.detail = "contract tag",
			.documentation = { .kind = MARKDOWN, .value = string::tformat("```c3\n%s\n```\n\n%s", tag.syntax, tag.doc) },
			.insertText = ctx.prefix.starts_with("@") ? tag.name : label,
			.filterText = tag.name,
		});
	}
}

fn void provide_attrmacros(Context* ctx, List{CompletionItem}* items)
{
	if (!ctx.ws || !ctx.ws.ctx || !ctx.ws.ctx.registry) return;

	String sort_prefix = "0002";

	ctx.ws.ctx.registry.attrmacros.@each(; qname, attr_info)
	{
		if (!attr_info || !attr_info.node) return;
		AttrdefDecl* ad = attr_info.node.as(AttrdefDecl);
		String aname = ad.name.text();
		if (aname.len == 0) return;

		if (query::is_symbol_accessible_at(ctx.ws.ctx, ctx.sf, ctx.loc, attr_info.node, attr_info.mod))
		{
			if (fuzzy_match(aname, ctx.prefix))
			{
				String bare = aname.strip_prefix("@");
				String ins = ctx.prefix.starts_with("@") ? bare : aname;
				items.push(
				{
					.label = aname,
					.kind = KEYWORD,
					.detail = declaration::signature(ctx.ws.ctx, attr_info.node, aname, true),
					.documentation = {
						.kind = MARKDOWN,
						.value = declaration::docs(attr_info.node)
					},
					.insertText = ins,
					.filterText = bare,
					.sortText = string::tformat("%s_%s", sort_prefix, aname),
					.data = string::tformat("symbol:%s:%s", attr_info.mod, aname)
				}
				);
			}
		}
	};
}

fn void provide_module_paths(Context* ctx, List{CompletionItem}* items, SourceFile* sf = null, sz offset = 0)
{
	if (!ctx.ws || !ctx.ws.ctx) return;

	String base_path = "";
	String filter_prefix = "";
	bool missing_second_colon = false;

	if (sf && offset > 0 && offset <= sf.content.len)
	{
		String line_prefix = utils::extract_line_prefix(sf.content, offset);
		bool is_import = line_prefix.starts_with("import");
		bool is_module = line_prefix.starts_with("module");

		if (is_import || is_module)
		{
			String mod_text = is_module ? line_prefix.strip_prefix("module").trim_left() : line_prefix.strip_prefix("import").trim_left();
			if (is_import)
			{
				if (try comma_idx = mod_text.rindex_of_char(','))
				{
					mod_text = mod_text[comma_idx + 1..].trim_left();
				}
			}

			if (mod_text.ends_with("::"))
			{
				base_path = mod_text[:^2].trim();
			}
			else if (mod_text.ends_with(":"))
			{
				base_path = mod_text[:^1].trim();
				missing_second_colon = true;
			}
			else if (try scope_idx = mod_text.rindex_of("::"))
			{
				base_path = mod_text[:scope_idx].trim();
				filter_prefix = mod_text[scope_idx + 2..].trim();
			}
			else
			{
				filter_prefix = mod_text.trim();
			}
		}
	}

	HashSet{String} seen_labels;
	seen_labels.tinit();

	ctx.ws.ctx.modules.@each(; mod_name, mod)
	{
		if (mod_name.len == 0) return;

		String doc_text = "";
		if (mod && mod.module_decls.len() > 0)
		{
			doc_text = cursor::docs((Node*)mod.module_decls.get(0));
		}

		if (base_path.len == 0)
		{
			if (filter_prefix.len == 0 || mod_name.starts_with(filter_prefix))
			{
				if (seen_labels.add(mod_name))
				{
					items.push(
					{
						.label = mod_name,
						.kind = MODULE,
						.detail = "module",
						.documentation = {
							.kind = MARKDOWN,
							.value = doc_text.len > 0 ? doc_text.trim().treplace("\"", "") : ""
						},
						.insertText = mod_name,
						.filterText = mod_name,
						.sortText = string::tformat("0009_%s", mod_name),
						.data = string::tformat("module:%s", mod_name)
					}
					);
				}
			}
		}
		else
		{
			String prefix_match = string::tformat("%s::", base_path);
			if (mod_name.starts_with(prefix_match))
			{
				String remaining = mod_name[prefix_match.len..];
				String segment = remaining;
				if (try next_colon = remaining.index_of("::"))
				{
					segment = remaining[:next_colon];
				}

				if (filter_prefix.len == 0 || segment.starts_with(filter_prefix))
				{
					if (seen_labels.add(segment))
					{
						String full_mod_name = string::tformat("%s::%s", base_path, segment);
						String insert_str = missing_second_colon ? string::tformat(":%s", segment) : segment;
						items.push(
						{
							.label = segment,
							.kind = MODULE,
							.detail = string::tformat("module %s", full_mod_name),
							.documentation = {
								.kind = MARKDOWN,
								.value = doc_text.len > 0 ? doc_text.trim().treplace("\"", "") : ""
							},
							.insertText = insert_str,
							.filterText = segment,
							.sortText = string::tformat("0001_%s", segment),
							.data = string::tformat("module:%s", full_mod_name)
						}
						);
					}
				}
			}
		}
	};
}

<*
 Offers the local `name` of `type`, once, ranked first when `type` is the expected one.
*>
fn void add_local(LocalCollectorContext* lctx, String name, String type) @local
{
	if (name.len == 0 || !fuzzy_match(name, lctx.ctx.prefix) || !lctx.seen.add(name)) return;
	String sort_prefix = "0001";
	if (lctx.ctx.expected_type.len > 0) sort_prefix = type == lctx.ctx.expected_type ? "0000" : "0003";
	lctx.items.push({
		.label = name,
		.kind = VARIABLE,
		.detail = type,
		.insertText = name,
		.filterText = name,
		.sortText = string::tformat("%s_%s", sort_prefix, name),
		.data = string::tformat("local:%s", name)
	});
}

<*
 Whether `loc` is in the initializer of `vd`, where c3c rejects reading `vd`
 ("initialization of the variable was circular").
*>
fn bool in_own_initializer(VarDecl* vd, Location loc) @local
{
	Ident*? name = vd.name.get();
	if (catch name) return false;
	if (!name.range.end.before(loc)) return false;
	// A missing value is an error at the token after `=`; the cursor is before it.
	Node*? init = vd.init_expr.get();
	if (try init && init.kind == ERROR && !init.range.start.before(loc)) return true;
	return vd.range.touches(loc);
}

fn ChildVisitResult collect_locals_callback(Node* c, Node* p, void* user_data)
{
	if (!c || c.kind == ERROR) return CONTINUE;
	LocalCollectorContext* lctx = (LocalCollectorContext*)user_data;

	// Parameters are in scope in the whole declaration, its contract included.
	bool is_param = c.kind == VAR_DECL && c.as(VarDecl).var_kind >= VAR_PARAM;
	if (!is_param && lctx.loc.before(c.range.start)) return CONTINUE;
	if (query::opens_scope(c.kind) && !c.range.contains(lctx.loc)) return CONTINUE;
	if (c.kind == IF_STMT && c.as(IfStmt).else_body.contains(lctx.loc))
	{
		// The `else` branch sees `catch` bindings of the condition, not `try` ones.
		IfStmt* if_stmt = c.as(IfStmt);
		lctx.skip_try_bindings = true;
		cursor::visit(if_stmt.condition, c, {.on_enter = &collect_locals_callback }, lctx);
		lctx.skip_try_bindings = false;
		cursor::visit(if_stmt.else_body.get()!!, c, {.on_enter = &collect_locals_callback }, lctx);
		return CONTINUE;
	}

	switch (c.kind)
	{
		case VAR_DECL:
			VarDecl* vd = c.as(VarDecl);
			if (in_own_initializer(vd, lctx.loc)) break;
			add_local(lctx, vd.name.text(), declaration::type_text(lctx.ctx.ws.ctx, vd.type) ?: "var");
		case TRY_EXPR:
			TryExpr* te = c.as(TryExpr);
			if (lctx.skip_try_bindings || te.variable.kind != IDENT_EXPR) break;
			String vtype = declaration::type_text(lctx.ctx.ws.ctx, te.type) ?: "var";
			if (try init = te.init.get() && vtype == "var" && lctx.ctx.ws && lctx.ctx.ws.ctx)
			{
				String itype = query::type_of(lctx.ctx.ws.ctx, lctx.ctx.sf, init, lctx.loc).trim_right("?*& \t");
				if (itype.len > 0) vtype = itype;
			}
			add_local(lctx, te.variable.as(IdentExpr).ident.text, vtype);
		case CATCH_EXPR:
			CatchExpr* ce = c.as(CatchExpr);
			if (try variable = ce.variable.get() && variable.kind == IDENT_EXPR)
			{
				add_local(lctx, variable.as(IdentExpr).ident.text, declaration::type_text(lctx.ctx.ws.ctx, ce.type) ?: "fault");
			}
		case FOREACH_STMT:
			ForeachStmt* fst = c.as(ForeachStmt);
			if (try index = fst.index.get() && index.kind == VAR_DECL) add_local(lctx, index.as(VarDecl).name.text(), "sz");
			if (fst.variable.kind == VAR_DECL)
			{
				VarDecl* value = fst.variable.as(VarDecl);
				add_local(lctx, value.name.text(), declaration::type_text(lctx.ctx.ws.ctx, value.type) ?: "var");
			}
		default:
			break;
	}

	return RECURSE;
}

<*
 Generic parameters in scope at the cursor.
 @param [&in] ctx
*>
fn void provide_generic_params(Context* ctx, List{CompletionItem}* items) @local
{
	if (ctx.access != NONE || !ctx.ws || !ctx.ws.ctx) return;
	foreach (param : query::generic_params_at(ctx.ws.ctx, ctx.sf, ctx.loc))
	{
		String name = query::generic_param_name(param);
		if (!name.len || !fuzzy_match(name, ctx.prefix)) continue;
		items.push({
			.label = name,
			.kind = TYPEPARAMETER,
			.detail = "generic parameter",
			.insertText = name,
			.filterText = name,
			.sortText = string::tformat("0001_%s", name)
		});
	}
}

fn void provide_locals(Context* ctx, List{CompletionItem}* items)
{
	if (ctx.access != NONE || !ctx.sf) return;

	Location loc = {
		.line = (int)ctx.position.line,
		.column = (int)ctx.position.character
	};

	Node* enclosing_fn = null;
	foreach (stmt : ctx.sf.ast.statements)
	{
		if (stmt && stmt.range.contains(loc))
		{
			enclosing_fn = stmt;
			break;
		}
	}

	if (!enclosing_fn) return;

	LocalCollectorContext lctx = {
		.ctx = ctx,
		.loc = loc,
		.items = items
	};
	lctx.seen.tinit();

	cursor::visit(enclosing_fn, null, {.on_enter = &collect_locals_callback }, &lctx);
}

fn void provide_named_args(Context* ctx, List{CompletionItem}* items)
{
	if (!ctx.sf || ctx.offset == 0 || !ctx.ws || !ctx.ws.ctx) return;

	CallTargetInfo target_info = utils::parse_call_context(ctx.sf, ctx.offset);
	if (!target_info.is_valid || target_info.callee_name.len == 0) return;

	CallTarget target = analysis::call_target_of(ctx.ws.ctx, ctx.sf, target_info);
	NodeArray params = target.params;
	if (params.len == 0) return;

	sz start_idx = target.first_param;

	sz positional_count = 0;
	List{String} used_names;
	used_names.tinit();

	// Arguments before the cursor, split at top-level commas: `name: value` is named.
	Token[] tokens = ctx.sf.lexer.tokens.array_view();
	sz end = utils::tokens_before(ctx.sf, ctx.offset);
	sz arg_first = utils::tokens_before(ctx.sf, target_info.open_paren_idx) + 1;
	int depth = 0;
	for (sz i = arg_first; i < end; i++)
	{
		switch (tokens[i].kind)
		{
			case LPAREN:
			case LBRACKET:
			case LBRACE:
				depth++;
			case RPAREN:
			case RBRACKET:
			case RBRACE:
				if (depth > 0) depth--;
			case COMMA:
				if (depth != 0) break;
				if (i > arg_first)
				{
					if (i > arg_first + 1 && tokens[arg_first].kind.is_identifier() && tokens[arg_first + 1].kind == COLON)
					{
						used_names.push(tokens[arg_first].value.strip_prefix("#").strip_prefix("$"));
					}
					else
					{
						positional_count++;
					}
				}
				arg_first = i + 1;
			default:
				break;
		}
	}

	for (sz i = start_idx; i < params.len; i++)
	{
		sz param_pos_idx = i - start_idx;
		if (param_pos_idx < positional_count) continue;

		Node* p = params[i];
		if (!p || p.kind != VAR_DECL) continue;
		VarDecl* vd = p.as(VarDecl);
		String raw_name = vd.name.text();
		if (raw_name.len == 0 || vd.var_flags.is_variadic) continue;

		String pname = raw_name.strip_prefix("#").strip_prefix("$");

		bool already_used = false;
		foreach (u : used_names)
		{
			if (u == pname) { already_used = true; break; }
		}
		if (already_used) continue;

		if (fuzzy_match(pname, ctx.prefix))
		{
			String ptype = declaration::type_text(ctx.ws.ctx, vd.type) ?: "any";
			String sort_prefix = (param_pos_idx == (sz)target_info.active_param) ? "0002" : "0004";
			items.push(
			{
				.label = string::tformat("%s:", pname),
				.kind = FIELD,
				.detail = string::tformat("%s %s:", ptype, pname),
				.insertText = string::tformat("%s: ", pname),
				.filterText = pname,
				.sortText = string::tformat("%s_%s", sort_prefix, pname),
				.data = "property"
			}
			);
		}
	}
}

<*
 Path prefix a function, macro, global or fault declared in `decl_mod` needs at the
 completion site: none in its own module or when `@builtin`, else its last module
 segment, as c3c suggests.
*>
fn String module_qualifier(Context* ctx, Node* node, String decl_mod) @local
{
	if (decl_mod.len == 0 || decl_mod == ctx.caller_mod) return "";
	if (cursor::has_attribute(node, BUILTIN, null)) return "";
	sz start = (decl_mod.rindex_of("::") ?? -2) + 2;
	return string::tformat("%s::", decl_mod[start..]);
}

<*
 Visible modules by their last path segment, the shortest qualifier.
 @param [&in] ctx
*>
fn void provide_modules(Context* ctx, List{CompletionItem}* items) @local
{
	if (ctx.access != NONE || !ctx.ws || !ctx.ws.ctx) return;
	HashSet{String} seen;
	seen.tinit();
	foreach (name : query::visible_modules(ctx.ws.ctx, ctx.sf, ctx.loc))
	{
		String segment = name[(name.rindex_of("::") ?? -2) + 2..];
		if (!fuzzy_match(segment, ctx.prefix) || !seen.add(segment)) continue;
		items.push({
			.label = segment,
			.kind = MODULE,
			.detail = name,
			.insertText = segment,
			.filterText = segment,
			.sortText = string::tformat("0009_%s", segment),
			.data = string::tformat("module:%s", name)
		});
	}
}

<*
 After `base::`, the next path segment of each visible module whose path
 holds `base` as whole segments: `lib::|` offers `mathx` of `lib::mathx`.
 Returns whether `base` names part of a visible module path.
 @param [&in] ctx
*>
fn bool provide_submodules(Context* ctx, List{CompletionItem}* items, String base) @local
{
	if (!ctx.ws || !ctx.ws.ctx || base.len == 0) return false;
	bool matched;
	HashSet{String} seen;
	seen.tinit();
	String key = string::tformat("::%s::", base);
	foreach (name : query::visible_modules(ctx.ws.ctx, ctx.sf, ctx.loc))
	{
		// Delimited on both sides so that `key` matches whole segments only.
		String path = string::tformat("::%s::", name);
		sz at = path.index_of(key) ?? -1;
		if (at < 0) continue;
		matched = true;
		String rest = path[at + key.len..];
		if (rest.len == 0) continue;
		String segment = rest[:rest.index_of("::") ?? rest.len];
		if (!fuzzy_match(segment, ctx.prefix) || !seen.add(segment)) continue;
		items.push({
			.label = segment,
			.kind = MODULE,
			.detail = path[2 : at + key.len + segment.len - 2],
			.insertText = segment,
			.filterText = segment,
			.sortText = string::tformat("0009_%s", segment),
			.data = string::tformat("module:%s", name)
		});
	}
	return matched;
}

struct GlobalMatch @local
{
	String name;
	Node* node;
	String mod;
	String qualifier_mod;
	String rank;
	bool hidden;
	bool is_type;
}

<*
 @param qualifier_mod : "Module the inserted name is qualified with; empty for none"
 @param is_type : "Whether `node` declares a type, whose qualifier `add_best_matches` decides"
 @require mod.len > 0 : "The tie-break in `ranked_match_before` assumes `data` has a module"
*>
fn void add_global_match(Context* ctx, List{GlobalMatch}* matches, String name, Node* node, String mod, String qualifier_mod = "", bool is_type = false) @local
{
	matches.push({
		.name = name,
		.node = node,
		.mod = mod,
		.qualifier_mod = qualifier_mod,
		.is_type = is_type,
		.rank = rank_prefix(ctx, name, ctx.expected_type.len ? value_type(query::aliased_declaration(ctx.ws.ctx, node), name) : ""),
		.hidden = !query::is_module_visible_at(ctx.ws.ctx, ctx.sf, ctx.loc, mod),
	});
}

<*
 Same order as `ranked_before` on the items the matches become.
 @param [&in] a
 @param [&in] b
*>
fn int ranked_match_before(GlobalMatch* a, GlobalMatch* b) @local
{
	int order = a.rank.compare_to(b.rank);
	if (order) return order;
	if (a.hidden != b.hidden) return a.hidden ? 1 : -1;
	order = a.name.compare_to(b.name);
	if (order) return order;
	// Same order as comparing their `data` strings, e.g. "symbol:std::io:printn": module, `:`, name.
	sz a_len = a.mod.len + 1 + a.name.len;
	sz b_len = b.mod.len + 1 + b.name.len;
	for (sz i = 0; i < a_len && i < b_len; i++)
	{
		char ca = i < a.mod.len ? a.mod[i] : i == a.mod.len ? ':' : a.name[i - a.mod.len - 1];
		char cb = i < b.mod.len ? b.mod[i] : i == b.mod.len ? ':' : b.name[i - b.mod.len - 1];
		if (ca != cb) return ca < cb ? -1 : 1;
	}
	return a_len < b_len ? -1 : (int)(a_len > b_len);
}

<*
 Global matches of one completion request. `offered` holds the names already
 offered, e.g. locals, which hide globals of that name; `seen` the keys
 matched, by module and name, since `a::init` and `b::init` are different items.
*>
struct GlobalMatches @local
{
	List{GlobalMatch} list;
	HashSet{String} offered;
	HashSet{String} seen;
}

fn void GlobalMatches.init(&self, List{CompletionItem}* items)
{
	self.list.tinit();
	self.offered.tinit();
	foreach (item : *items) self.offered.add(item.label);
	self.seen.tinit();
}

<*
 Adds `node`, declared in `mod` and checked for access as declared in
 `access_mod`, when its `name` matches what is typed, isn't offered yet, can be
 used at the cursor and its `#key` isn't seen yet; `#key` is evaluated only then.
*>
macro void GlobalMatches.@add(&self, Context* ctx, String name, Node* node, String access_mod, #key, String mod, String qualifier_mod = "", bool is_type = false)
{
	if (!name.len || !fuzzy_match(name, ctx.prefix) || self.offered.contains(name)) return;
	if (!query::is_symbol_accessible_at(ctx.ws.ctx, ctx.sf, ctx.loc, node, access_mod) || !self.seen.add(#key)) return;
	add_global_match(ctx, &self.list, name, node, mod, qualifier_mod, is_type);
}

<*
 Matches the functions or macros, `$Decl`s, of the registry table `map`, other
 than methods. Entries sharing a qualified name are chained, e.g. a function
 and a method of the same name.
*>
macro void GlobalMatches.@add_callables(&self, Context* ctx, map, NodeKind kind, $Decl)
{
	map.@each(; qname, head)
	{
		for (var info = head; info; info = info.next)
		{
			if (!info.node || info.node.kind != kind) continue;
			$Decl* decl = info.node.as($Decl);
			if (@ok(decl.associated_type.get())) continue;
			self.@add(ctx, decl.name.text(), info.node, info.mod, qname, info.mod, info.mod);
		}
	};
}

<*
 Matches the registry's types, and, unless `types_only`, its other aliases.
 Other modules must write an aliased function or variable as `module::name`.
 @param [&in] ctx
*>
fn void GlobalMatches.add_types(&self, Context* ctx, bool types_only)
{
	ctx.ws.ctx.registry.types.@each(; qname, head)
	{
		for (TypeInfo* ty_info = head; ty_info; ty_info = ty_info.next)
		{
			Node* node = ty_info.node;
			if (!node) continue;
			// The registry keeps every alias with the types.
			AliasDeclKind alias_kind = node.kind == ALIAS_DECL ? node.as(AliasDecl).alias_kind : TYPE_ALIAS;
			if (types_only && alias_kind != TYPE_ALIAS) continue;
			self.@add(ctx, cursor::spelling(node, tmem), node, ty_info.mod, qname, ty_info.mod, alias_kind == IDENT_ALIAS ? ty_info.mod : "", alias_kind == TYPE_ALIAS);
		}
	};
}

fn void provide_global(Context* ctx, List{CompletionItem}* items)
{
	if (ctx.access != NONE || !ctx.ws || !ctx.ws.ctx) return;

	GlobalMatches matches;
	matches.init(items);

	if (ctx.ws.ctx.registry)
	{
		Registry* reg = ctx.ws.ctx.registry;
		matches.@add_callables(ctx, reg.functions, FN_DECL, FnDecl);
		matches.add_types(ctx, false);
		matches.@add_callables(ctx, reg.macros, MACRO_DECL, MacroDecl);
	}

	ctx.ws.ctx.files.@each(; file_path, sf)
	{
		if (sf)
		{
			foreach (stmt : sf.ast.statements)
			{
				if (stmt)
				{
					switch (stmt.kind)
					{
						// Functions, macros and types were already matched in the registry loops above; attribute definitions are not offered here.
						case FN_DECL:
						case MACRO_DECL:
						case STRUCT_DECL:
						case ENUM_DECL:
						case TYPEDEF_DECL:
						case ALIAS_DECL:
						case INTERFACE_DECL:
						case ATTRDEF_DECL:
							continue;
						default:
							break;
					}
					String stmt_mod = query::get_module_name_at_location(sf, stmt.range.start);
					String mod_ident = stmt_mod.len > 0 ? stmt_mod : "global";

					if (stmt.kind == FAULTDEF_DECL)
					{
						FaultdefDecl* fd = stmt.as(FaultdefDecl);
						foreach (fault_node : fd.faults)
						{
							if (!fault_node || fault_node.kind != FAULT_DECL) continue;
							String fname = fault_node.as(FaultDecl).name.text();
							matches.@add(ctx, fname, fault_node, stmt_mod, string::tformat("%s::%s", mod_ident, fname), mod_ident, stmt_mod);
						}
						continue;
					}
					if (stmt.kind == FAULT_DECL)
					{
						String fname = stmt.as(FaultDecl).name.text();
						matches.@add(ctx, fname, stmt, stmt_mod, string::tformat("%s::%s", mod_ident, fname), mod_ident, stmt_mod);
						continue;
					}

					String sname = cursor::spelling(stmt, tmem);
					bool needs_path = stmt.kind == VAR_DECL;
					if (needs_path && sf == ctx.sf && in_own_initializer(stmt.as(VarDecl), ctx.loc)) continue;
					matches.@add(ctx, sname, stmt, stmt_mod, needs_path ? string::tformat("%s::%s", mod_ident, sname) : sname, mod_ident, needs_path ? stmt_mod : "");
				}
			}
		}
	};

	add_best_matches(ctx, items, matches.list.array_view());
}

<*
 Whether c3c resolves an unqualified name to `a` rather than to `b`, both
 visible there (sema_first_is_preferred): the caller's own module first, then
 `@builtin`, then outside generic modules, then outside `std::core`. Its
 last rule, `@weak` aliases of the same type, is not modelled.
 @param [&in] a
 @param [&in] ctx
 @param [&in] b
*>
fn bool preferred_over(Context* ctx, GlobalMatch* a, GlobalMatch* b) @local
{
	bool a_own = a.mod == ctx.caller_mod;
	bool b_own = b.mod == ctx.caller_mod;
	if (a_own != b_own) return a_own;
	bool a_builtin = cursor::has_attribute(a.node, BUILTIN, null);
	bool b_builtin = cursor::has_attribute(b.node, BUILTIN, null);
	if (a_builtin && !b_builtin) return true;
	if (query::is_generic_decl(ctx.ws.ctx, b.node) && !query::is_generic_decl(ctx.ws.ctx, a.node)) return true;
	if (b.mod.starts_with("std::core")) return !b_builtin || a_builtin;
	return false;
}

<*
 Builds the items of the best `matches`. A type is written without its module
 path only when c3c would resolve its bare name to it.
*>
fn void add_best_matches(Context* ctx, List{CompletionItem}* items, GlobalMatch[] matches) @local
{
	// The declaration each type name resolves to, kept like c3c's sema_resolve_ambiguity.
	HashMap{String, GlobalMatch*} picked;
	picked.tinit();
	HashSet{String} ambiguous;
	ambiguous.tinit();
	foreach (&m : matches)
	{
		if (!m.is_type || (m.hidden && !cursor::has_attribute(m.node, BUILTIN, null))) continue;
		// A declaration the target does not compile, through `@feat`, is no candidate for c3c either.
		if (!query::feat_enabled(ctx.ws.ctx, ctx.sf, m.node)) continue;
		GlobalMatch*? current = picked.get(m.name);
		if (catch current)
		{
			picked.set(m.name, m);
		}
		else if (preferred_over(ctx, m, current))
		{
			picked.set(m.name, m);
			ambiguous.remove(m.name);
		}
		else if (!preferred_over(ctx, current, m))
		{
			ambiguous.add(m.name);
		}
	}
	foreach (&m : matches)
	{
		if (!m.is_type) continue;
		if ((picked.get(m.name) ?? null) != m || ambiguous.contains(m.name)) m.qualifier_mod = m.mod;
	}
	// Only the best `MAX_ITEMS` can survive the cap in `resolve`; built in rank order, they match what sorting all would give.
	if (matches.len > MAX_ITEMS)
	{
		quicksort(matches, &ranked_match_before);
		matches = matches[:MAX_ITEMS];
	}
	foreach (&m : matches) add_symbol_completion(ctx, items, m.name, m.node, m.mod, ctx.prefix, module_qualifier(ctx, m.node, m.qualifier_mod));
}

fn void provide_global_types_only(Context* ctx, List{CompletionItem}* items)
{
	if (ctx.access != NONE || !ctx.ws || !ctx.ws.ctx) return;

	GlobalMatches matches;
	matches.init(items);
	if (ctx.ws.ctx.registry) matches.add_types(ctx, true);
	add_best_matches(ctx, items, matches.list.array_view());
}

// ---------------------------------------------------------------------------
// Member Access & Initializers
// ---------------------------------------------------------------------------

<*
 Type of the expression `text` of `sf`, a view into its content, as the
 analyzer types the expression written there.
 @param [&in] ctx
*>
fn String type_of_text(Context* ctx, SourceFile* sf, String text) @local
{
	if (!ctx.ws || !ctx.ws.ctx || !text.len) return "";
	Range range = analysis::range_of(sf.content, text);
	Node* expr = parser::parse_expression(ctx.ws.ctx, sf, range);
	return expr ? query::type_of(ctx.ws.ctx, sf, expr, range.start) : "";
}

<*
 Declared type of the parameter taking the argument at the cursor of the
 call `info` describes, or empty.
 @param [&in] ctx
*>
fn String active_param_type(Context* ctx, SourceFile* sf, CallTargetInfo info) @local
{
	if (!ctx.ws || !ctx.ws.ctx) return "";
	CallTarget target = analysis::call_target_of(ctx.ws.ctx, sf, info);
	sz index = info.active_param + target.first_param;
	if (index >= target.params.len) return "";
	Node* param = target.params[index];
	if (!param || param.kind != VAR_DECL) return "";
	Node*? type = param.as(VarDecl).type.get();
	if (catch type) return "";
	return (cursor::raw_type_identifier(type) ?? cursor::spelling(type, tmem)).trim_right("*& \t");
}

<*
 Whether the type access `base` of `ctx.sf` stands where a member reference
 like `Color.hex` is accepted: the initializer of `var $x`, the argument of
 `$reflect` or of an untyped `$` macro parameter.
 @param [&in] ctx
*>
fn bool takes_member_ref(Context* ctx, String base) @local
{
	SourceFile* sf = ctx.sf;
	Token[] tokens = sf.lexer.tokens.array_view();
	sz start = base.ptr - sf.content.ptr;
	sz before = utils::tokens_before(sf, start);
	if (before >= 3 && tokens[before - 1].kind == EQ && tokens[before - 2].kind == CT_IDENT && tokens[before - 3].kind == VAR) return true;
	if (before == 0 || (tokens[before - 1].kind != LPAREN && tokens[before - 1].kind != COMMA)) return false;

	CallTargetInfo call = utils::parse_call_context(sf, start);
	if (!call.in_parens) return false;
	sz paren = utils::tokens_before(sf, call.open_paren_idx);
	if (paren > 0 && tokens[paren - 1].kind == CT_REFLECT) return call.active_param == 0;

	if (!ctx.ws || !ctx.ws.ctx) return false;
	CallTarget target = analysis::call_target_of(ctx.ws.ctx, sf, call);
	sz index = call.active_param + target.first_param;
	if (index >= target.params.len) return false;
	Node* param = target.params[index];
	if (!param || param.kind != VAR_DECL) return false;
	VarDecl* decl = param.as(VarDecl);
	return decl.name.text().starts_with("$") && !@ok(decl.type.get());
}

<*
 Type expected at the cursor inside an initializer list, or "". Queried at
 the token before the cursor: a list or `.a =` missing its value ends there.
 @param [&in] ctx
*>
fn String initializer_slot_type(Context* ctx, SourceFile* sf) @local
{
	if (!ctx.ws || !ctx.ws.ctx || !sf) return "";
	String before = sf.content[:ctx.offset].trim_right();
	return query::initializer_slot_type(ctx.ws.ctx, sf, core::location_at(sf.content, before.len));
}

<*
 Struct, union or bitstruct whose fields the designators at the cursor
 name, or "".
 @param [&in] ctx
*>
fn String designated_struct_at(Context* ctx, SourceFile* sf) @local
{
	String type = initializer_slot_type(ctx, sf);
	if (type.len == 0) return "";
	if (try type_node = query::find_type_node_in_context(ctx.ws.ctx, sf, type, ctx.loc) && type_node.kind == STRUCT_DECL) return type;
	return "";
}

<*
 Type `name` in scope at the cursor, or else the first workspace symbol of that name.
*>
fn Node*? type_or_symbol(Context* ctx, String name) @local
{
	if (try node = query::find_type_node_in_context(ctx.ws.ctx, ctx.sf, name, ctx.loc)) return node;
	List{SymbolEntry} syms = ctx.ws.find_symbol_by_name(name, ctx.sf);
	return syms.len() > 0 && syms.get(0).node ? syms.get(0).node : NOT_FOUND~;
}

fn void detect_access_context(Context* ctx, SourceFile* sf)
{
	ctx.access = NONE;
	ctx.base_identifier = "";
	ctx.missing_second_colon = false;
	ctx.is_designated_initializer = false;
	ctx.designated_has_dot = false;

	if (!sf || ctx.offset == 0 || ctx.offset > sf.content.len) return;

	String text = sf.content[:ctx.offset];
	sz cursor_idx = text.len;

	while (cursor_idx > 0)
	{
		char c = text[cursor_idx - 1];
		if (!c.is_alnum() && c != '_' && c != '@' && c != '#' && c != '$') break;
		cursor_idx--;
	}

	while (cursor_idx > 0 && (text[cursor_idx - 1] == ' ' || text[cursor_idx - 1] == '\t'))
	{
		cursor_idx--;
	}

	String text_before = text[:cursor_idx];

	if (text_before.ends_with("::"))
	{
		ctx.access = STATIC;
		ctx.missing_second_colon = false;
		cursor_idx -= 2;
	}
	else if (text_before.ends_with("."))
	{
		ctx.access = INSTANCE;
		cursor_idx -= 1;
	}
	else if (text_before.ends_with(":"))
	{
		if (cursor_idx < text.len && (text[cursor_idx] == ' ' || text[cursor_idx] == '\t'))
		{
			ctx.access = NONE;
			return;
		}

		if (cursor_idx >= 2 && (text[cursor_idx - 2] == ' ' || text[cursor_idx - 2] == '\t'))
		{
			ctx.access = NONE;
			return;
		}

		sz line_start = cursor_idx;
		while (line_start > 0 && text[line_start - 1] != '\n') line_start--;
		String line_prefix = text[line_start : cursor_idx - line_start];
		String line_trim = line_prefix.trim_left();

		if (line_trim.starts_with("case") || line_trim.starts_with("$case") ||
		    line_trim.starts_with("default") || line_trim.starts_with("$default") ||
		    line_prefix.contains("?") ||
		    (cursor_idx >= 2 && text[cursor_idx - 2] == ')'))
		{
			ctx.access = NONE;
			return;
		}

		// A single `:` is a half-typed `::` only right after it and after a
		// module or type: `buffer[read:len]` slices, `name: value` names.
		sz word_start = cursor_idx - 1;
		while (word_start > 0 && lexer::is_ident(text[word_start - 1])) word_start--;
		String word = text[word_start : cursor_idx - 1 - word_start];
		bool names_module = false;
		if (ctx.ws && ctx.ws.ctx && word.len)
		{
			foreach (name : query::visible_modules(ctx.ws.ctx, sf, ctx.loc))
			{
				if (name == word || name.ends_with(string::tformat("::%s", word))) names_module = true;
			}
		}
		bool names_type = ctx.ws && ctx.ws.ctx && word.len && (constants::is_primitive(word) || @ok(query::find_type_node_in_context(ctx.ws.ctx, sf, word, ctx.loc)));
		if (ctx.prefix.len > 0 || (!names_module && !names_type))
		{
			ctx.access = NONE;
			return;
		}

		ctx.access = STATIC;
		ctx.missing_second_colon = true;
		cursor_idx -= 1;
	}
	else
	{
		sz p = cursor_idx;
		while (p > 0 && text[p - 1].is_space()) p--;
		if (p > 0 && (text[p - 1] == '{' || text[p - 1] == ','))
		{
			String struct_type = designated_struct_at(ctx, sf);
			if (struct_type.len > 0)
			{
				ctx.access = INSTANCE;
				ctx.base_identifier = struct_type;
				ctx.is_designated_initializer = true;
				ctx.designated_has_dot = false;
				return;
			}
		}
		return;
	}

	while (cursor_idx > 0 && text[cursor_idx - 1].is_space()) cursor_idx--;

	sz base_end = cursor_idx;
	sz base_start = utils::scan_base_expression_start(sf, base_end);

	if (base_end > base_start)
	{
		ctx.base_identifier = text[base_start : base_end - base_start];
	}
	else
	{
		String struct_type = designated_struct_at(ctx, sf);
		if (struct_type.len > 0)
		{
			ctx.access = INSTANCE;
			ctx.base_identifier = struct_type;
			ctx.is_designated_initializer = true;
			ctx.designated_has_dot = true;
			return;
		}
		ctx.access = NONE;
		ctx.missing_second_colon = false;
		// A `.` after `{` or `,` starts a designator: only fields fit there.
		if (base_end > 0 && (text[base_end - 1] == '{' || text[base_end - 1] == ',')) ctx.scope = NONE;
	}
}

const String[] SWIZZLES @local = { "x", "y", "z", "w", "r", "g", "b", "a", "xy", "yx", "xx", "yy", "xz", "yz", "zx", "zy", "zz", "xyz", "xzy", "yxz", "yzx", "zxy", "zyx", "xyzw", "rgba" };

<*
 Components of the vector `type`, as many as its length when that is known.
*>
fn void inject_vector_swizzles(List{CompletionItem}* items, String prefix, String type)
{
	sz length = 4;
	if (try open = type.rindex_of("[<"))
	{
		String digits = type[open + 2..].strip_suffix(">]");
		if (try n = digits.to_int()) length = n;
	}
	foreach (c : SWIZZLES)
	{
		bool fits = true;
		foreach (ch : c)
		{
			sz index = query::SWIZZLE_SETS[0].index_of_char(ch) ?? query::SWIZZLE_SETS[1].index_of_char(ch) ?? 0;
			if (index >= length) fits = false;
		}
		if (!fits) continue;
		if (prefix.len == 0 || c.starts_with(prefix))
		{
			items.push(
			{
				.label = c,
				.kind = FIELD,
				.detail = "swizzle",
				.insertText = c,
				.filterText = c,
				.sortText = string::tformat("0001_%s", c),
				.data = "property"
			}
			);
		}
	}
}

<*
 Methods an interface declares, with those of the interfaces it extends.
*>
fn void provide_interface_methods(Context* ctx, List{CompletionItem}* items, Node* iface, HashSet{String}* seen_methods, int depth = 0) @local
{
	if (depth >= query::MAX_ALIAS_DEPTH) return;
	InterfaceDecl* id = iface.as(InterfaceDecl);
	String owner = id.name.text();
	foreach (m : id.methods)
	{
		if (!m || m.kind != FN_DECL) continue;
		Ident*? method_name = m.as(FnDecl).name.get();
		if (catch method_name) continue;
		String name = method_name.text;
		if (fuzzy_match(name, ctx.prefix) && seen_methods.add(name)) add_symbol_completion(ctx, items, name, m, owner, ctx.prefix);
	}
	foreach (parent : id.interfaces)
	{
		if (try parent_node = query::find_type_node_in_context(ctx.ws.ctx, ctx.sf, cursor::raw_type_identifier(parent) ?? "", ctx.loc) && parent_node.kind == INTERFACE_DECL)
		{
			provide_interface_methods(ctx, items, parent_node, seen_methods, depth + 1);
		}
	}
}

fn void provide_methods_for_type(Context* ctx, List{CompletionItem}* items, String type_name, HashSet{String}* seen_methods)
{
	if (!ctx.ws || !ctx.ws.ctx || !ctx.ws.ctx.registry || type_name.len == 0) return;
	AnalyzerContext* actx = ctx.ws.ctx;
	String[][] platforms;
	foreach (source : query::method_sources(actx, ctx.sf, ctx.loc, type_name))
	{
		String clean_type = query::generic_base(source).trim_right("*&? \t");
		bool any_element = query::has_unknown_element(actx, ctx.sf, clean_type, ctx.loc);
		FixedList{String, 2} keys;
		keys.push(query::method_key(clean_type));
		if (query::is_vector_type(clean_type)) keys.push(query::ANY_VECTOR);
		foreach (key : keys)
		{
			query::@each_declaration(actx.registry.methods_by_type, key; MethodInfo* m)
			{
				Node* method = m.node;
				String name = cursor::decl_name(method).text ?? "";
				if (name.len > 0 && fuzzy_match(name, ctx.prefix)
					&& (query::is_matching_associated_type(query::receiver_type_expr(method), clean_type, source, any_element) ?? false)
					&& query::is_symbol_accessible_at(actx, ctx.sf, ctx.loc, method, m.mod)
					&& query::compiled_for(actx, ctx.sf, ctx.loc, method, &platforms)
					&& query::if_conditions_hold(actx, method, source)
					&& seen_methods.add(name))
				{
					add_symbol_completion(ctx, items, name, method, clean_type, ctx.prefix);
				}
			};
		}
	}
}

fn void provide_enum_variants(List{CompletionItem}* items, Node* enum_node, String type_name, String prefix, bool missing_second_colon = false)
{
	if (!enum_node || enum_node.kind != ENUM_DECL) return;
	EnumDecl* enum_decl = enum_node.as(EnumDecl);

	foreach (variant : enum_decl.variants)
	{
		if (!variant || variant.kind != VAR_DECL) continue;
		VarDecl* var_decl = variant.as(VarDecl);
		String vname = var_decl.name.text();
		if (vname.len > 0 && fuzzy_match(vname, prefix))
		{
			String insert_str = missing_second_colon ? string::tformat(":%s", vname) : vname;
			items.push(
			{
				.label = vname,
				.kind = ENUMMEMBER,
				.detail = string::tformat("enum %s", type_name),
				.insertText = insert_str,
				.filterText = vname,
				.sortText = string::tformat("0000_%s", vname),
				.data = string::tformat("enum_variant:%s:%s", type_name, vname)
			}
			);
		}
	}
}

<*
 Built-in properties of values of type `type_name`, such as `len` of a slice.
*>
fn void provide_value_properties(Context* ctx, List{CompletionItem}* items, String type_name) @local
{
	foreach (property : ValueProperty::values)
	{
		if (ctx.prefix.len && !property.name.starts_with(ctx.prefix)) continue;
		String type = query::value_property_type(ctx.ws.ctx, ctx.sf, type_name, property);
		if (!type.len) continue;
		items.push({
			.label = property.name,
			.kind = PROPERTY,
			.detail = type,
			.documentation = { .kind = MARKDOWN, .value = property.doc },
			.insertText = property.name,
			.insertTextFormat = PLAIN_TEXT,
			.filterText = property.name,
			.sortText = string::tformat("0001_%s", property.name),
			.data = "property"
		});
	}
}

fn void provide_enum_associated_params(List{CompletionItem}* items, Node* enum_node, String type_name, String prefix)
{
	if (!enum_node || enum_node.kind != ENUM_DECL) return;
	EnumDecl* enum_decl = enum_node.as(EnumDecl);

	foreach (param : enum_decl.assoc_params)
	{
		if (!param || param.kind != VAR_DECL) continue;
		VarDecl* vd = param.as(VarDecl);
		String pname = vd.name.text();
		if (pname.len > 0 && fuzzy_match(pname, prefix))
		{
			String ptype = cursor::raw_type_identifier(vd.type.get()) ?? "";
			items.push(
			{
				.label = pname,
				.kind = PROPERTY,
				.detail = ptype.len > 0 ? string::tformat("%s", ptype) : string::tformat("associated property of %s", type_name),
				.insertText = pname,
				.filterText = pname,
				.sortText = string::tformat("0001_%s", pname),
				.data = string::tformat("enum_assoc:%s:%s", type_name, pname)
			}
			);
		}
	}
}

<*
 Fields already given a designator, `.name = ...`, in the initializer around `offset`.
 @param [&in] sf
*>
fn void collect_already_set_fields(SourceFile* sf, sz offset, HashSet{String}* out_set) @local
{
	Token[] tokens = sf.lexer.tokens.array_view();
	sz end = utils::tokens_before(sf, offset);

	sz open = -1;
	int depth = 0;
	for (sz i = end - 1; i >= 0 && open < 0; i--)
	{
		switch (tokens[i].kind)
		{
			case RBRACE:
				depth++;
			case LBRACE:
				if (depth == 0)
				{
					open = i;
				}
				else
				{
					depth--;
				}
			default:
				break;
		}
	}
	if (open < 0) return;

	int nested = 0;
	for (sz i = open + 1; i < end; i++)
	{
		switch (tokens[i].kind)
		{
			case LPAREN:
			case LBRACKET:
			case LBRACE:
				nested++;
			case RPAREN:
			case RBRACKET:
			case RBRACE:
				if (nested > 0) nested--;
			case DOT:
				if (nested != 0 || i + 1 >= end || !tokens[i + 1].kind.is_identifier()) break;
				// `.a.b` sets a member of `a`, not a field of this type.
				if (i + 2 < tokens.len && tokens[i + 2].kind == DOT) break;
				out_set.add(tokens[i + 1].value);
			default:
				break;
		}
	}
}

<*
 Offers the field `name` of `type_name`; in a designated initializer it inserts `.name = `.
 @param [&in] ctx
*>
fn void add_field(Context* ctx, List{CompletionItem}* items, String type_name, String name, String detail) @local
{
	String insert_str = name;
	InsertTextFormat format = PLAIN_TEXT;
	if (ctx.is_designated_initializer)
	{
		if (ctx.designated_has_dot)
		{
			insert_str = string::tformat("%s = $1", name);
		}
		else
		{
			insert_str = string::tformat(".%s = $1", name);
		}
		format = SNIPPET;
	}
	items.push({
		.label = name,
		.kind = FIELD,
		.detail = detail,
		.insertText = insert_str,
		.insertTextFormat = format,
		.filterText = name,
		.sortText = string::tformat("0001_%s", name),
		.data = string::tformat("field:%s:%s", type_name, name)
	});
}

fn void collect_struct_fields_recursive(Context* ctx, List{CompletionItem}* items, Node* struct_node, String type_name, HashSet{String}* seen_fields)
{
	if (!struct_node || struct_node.kind != STRUCT_DECL) return;

	StructDecl* sd = struct_node.as(StructDecl);
	foreach (field : sd.fields)
	{
		if (!field) continue;
		if (field.kind == VAR_DECL)
		{
			VarDecl* fdecl = field.as(VarDecl);
			while (fdecl != null)
			{
				String fname = fdecl.name.text();
				if (fname.len > 0 && fuzzy_match(fname, ctx.prefix))
				{
					if (seen_fields.add(fname)) add_field(ctx, items, type_name, fname, declaration::type_text(ctx.ws.ctx, fdecl.type));
				}
				if (try sub_type = cursor::inline_type(fdecl))
				{
					if (try sub_node = type_or_symbol(ctx, sub_type) && sub_node.kind == STRUCT_DECL)
					{
						collect_struct_fields_recursive(ctx, items, sub_node, sub_type, seen_fields);
					}
				}
				fdecl = fdecl.next ? fdecl.next.as(VarDecl) : null;
			}
		}
		else if (field.kind == STRUCT_DECL)
		{
			StructDecl* sub = field.as(StructDecl);
			if (try sub_name = sub.name.get())
			{
				String sname = sub_name.text;
				if (sname.len > 0 && fuzzy_match(sname, ctx.prefix) && seen_fields.add(sname))
				{
					String kind_str = sub.is_union ? "union" : (sub.is_bitstruct ? "bitstruct" : "struct");
					add_field(ctx, items, type_name, sname, string::tformat("%s %s", kind_str, sname));
				}
			}
			else
			{
				collect_struct_fields_recursive(ctx, items, field, type_name, seen_fields);
			}
		}
	}
}

macro void @add_prop(items, String label, CompletionItemKind kind, String detail, String doc_text, bool missing_colon)
{
	String ins = missing_colon ? string::tformat(":%s", label) : label;
	items.push(
	{
		.label = label,
		.kind = kind,
		.detail = detail,
		.documentation = {
			.value = doc_text,
			.kind = MARKDOWN
		},
		.insertText = ins,
		.filterText = label,
		.sortText = string::tformat("0001_%s", label),
		.data = "property"
	}
	);
}

<*
 Offers each of the type properties `props`; the ones taking arguments as methods.
*>
macro void @add_type_props(items, props, bool missing_colon)
{
	foreach (p : props)
	{
		bool is_method = p == IS_GENERIC || p == GET_TAG || p == HAS_TAG || p == FROM_ORDINAL || p == LOOKUP_FIELD;
		@add_prop(items, p.name, is_method ? METHOD : PROPERTY, p.type_desc, p.doc, missing_colon);
	}
}

fn void inject_type_properties(List{CompletionItem}* items, NodeKind type_kind, String type_name = "", bool missing_second_colon = false)
{
	const TypeProperty[*] COMMON_PROPS = {
		ALIGNMENT, KIND, NAME, QNAME, CNAME, SIZE, TYPEID, METHODS,
		HAS_EQUALS, IS_ORDERED, INNER, GENERIC_ARGS, GENERIC_QNAME, IS_GENERIC
	};
	const TypeProperty[*] STRUCT_PROPS = { MEMBERS, GET_TAG, HAS_TAG, IS_SUBSTRUCT, PARENT };
	const TypeProperty[*] ENUM_PROPS = { VALUES, LEN, NAMES, MEMBERS, FROM_ORDINAL, LOOKUP_FIELD };
	const TypeProperty[*] FN_PROPS = { PARAMS, RETURNS, PARAM_STRUCT };
	@add_type_props(items, COMMON_PROPS, missing_second_colon);

	bool is_float = false;
	bool is_int = false;
	if (try pt = PrimitiveType::lookup_field(name, type_name))
	{
		is_float = pt.is_float();
		is_int = pt.is_int();
	}

	if (is_float || is_int || type_kind == VAR_DECL)
	{
		String t_label = type_name.len > 0 ? type_name : "any";
		@add_prop(items, TypeProperty.MAX.name, PROPERTY, t_label, TypeProperty.MAX.doc, missing_second_colon);
		@add_prop(items, TypeProperty.MIN.name, PROPERTY, t_label, TypeProperty.MIN.doc, missing_second_colon);
	}

	if (is_float)
	{
		@add_prop(items, TypeProperty.NAN.name, PROPERTY, type_name, TypeProperty.NAN.doc, missing_second_colon);
		@add_prop(items, TypeProperty.INF.name, PROPERTY, type_name, TypeProperty.INF.doc, missing_second_colon);
	}

	switch (type_kind)
	{
		case STRUCT_DECL: @add_type_props(items, STRUCT_PROPS, missing_second_colon);
		case ENUM_DECL: @add_type_props(items, ENUM_PROPS, missing_second_colon);
		case FN_DECL: @add_type_props(items, FN_PROPS, missing_second_colon);
		default:
			break;
	}
}

fn void inject_reflect_properties(List{CompletionItem}* items, String prefix = "")
{
	foreach (p : ReflectProperty::values)
	{
		if (prefix.len == 0 || p.name.starts_with(prefix))
		{
			CompletionItemKind k = (p == GET_TAG || p == HAS_TAG) ? METHOD : PROPERTY;
			items.push(
			{
				.label = p.name,
				.kind = k,
				.detail = p.type_desc,
				.documentation = {
					.value = p.doc,
					.kind = MARKDOWN
				},
				.insertText = p.name,
				.filterText = p.name,
				.sortText = string::tformat("0001_%s", p.name),
				.data = "property"
			}
			);
		}
	}
}

fn bool provide_member_access(Context* ctx, List{CompletionItem}* items)
{
	if (ctx.access == NONE || ctx.base_identifier.len == 0) return false;

	if (ctx.base_identifier == "$reflect" || ctx.base_identifier.starts_with("$reflect"))
	{
		if (ctx.access == INSTANCE)
		{
			inject_reflect_properties(items, ctx.prefix);
			return true;
		}
	}

	String base_id = ctx.base_identifier;

	switch (ctx.access)
	{
		case STATIC:
			{
				Location loc = { .line = (int)ctx.position.line, .column = (int)ctx.position.character };

				bool is_type_name = (base_id.len > 0 && base_id[0] >= 'A' && base_id[0] <= 'Z') ||
					constants::is_primitive(base_id) ||
					base_id.contains("{") ||
					base_id.starts_with("$");

				if (!is_type_name && ctx.ws && ctx.ws.ctx)
				{
					bool is_module_path = provide_submodules(ctx, items, base_id);
					// Nothing tells yet which module the prefix means, so every one it can name is offered.
					List{Module*} mods;
					mods.tinit();
					(void)query::resolve_module_for_prefix(ctx.ws.ctx, ctx.sf, loc, base_id, all: &mods);
					if (!mods.len())
					{
						if (try found = analysis::find_module_by_identifier(ctx.ws, "", base_id)) mods.push(found);
					}
					foreach (mod : mods)
					{
						foreach (node : mod.nodes)
						{
							if (!node || node.kind == ERROR) continue;
							if (node.kind == FN_DECL && @ok(node.as(FnDecl).associated_type.get())) continue;
							if (node.kind == MACRO_DECL && @ok(node.as(MacroDecl).associated_type.get())) continue;

							if (node.kind == FAULTDEF_DECL)
							{
								FaultdefDecl* fd = node.as(FaultdefDecl);
								foreach (fault_node : fd.faults)
								{
									if (!fault_node || fault_node.kind != FAULT_DECL) continue;
									if (!query::is_symbol_accessible_at(ctx.ws.ctx, ctx.sf, loc, fault_node, mod.name)) continue;

									FaultDecl* fdecl = fault_node.as(FaultDecl);
									String fname = fdecl.name.text();
									if (fname.len > 0 && fuzzy_match(fname, ctx.prefix))
									{
										add_symbol_completion(ctx, items, fname, fault_node, base_id, ctx.prefix);
									}
								}
								continue;
							}

							if (!query::is_symbol_accessible_at(ctx.ws.ctx, ctx.sf, loc, node, mod.name)) continue;

							String sym_name = cursor::spelling(node, tmem);
							if (sym_name.len == 0) continue;
							if (fuzzy_match(sym_name, ctx.prefix))
							{
								add_symbol_completion(ctx, items, sym_name, node, base_id, ctx.prefix);
							}
						}
					}
					if (mods.len() || is_module_path) return true;
				}

				// `$Type::` and a generic parameter's `Type::` stand for any type: any property fits.
				bool any_type = base_id.starts_with("$");
				foreach (param : query::generic_params_at(ctx.ws.ctx, ctx.sf, loc))
				{
					if (query::generic_param_name(param) == base_id) any_type = true;
				}
				if (any_type)
				{
					foreach (p : TypeProperty::values)
					{
						@add_prop(items, p.name, p.type_desc.starts_with("fn") ? METHOD : PROPERTY, p.type_desc, p.doc, ctx.missing_second_colon);
					}
					return true;
				}

				// The base of `::` names a type, which need not be an expression.
				String type_name = type_of_text(ctx, ctx.sf, base_id) ?: base_id;
				String clean_type = type_name;
				if (try brace_idx = type_name.index_of_char('{'))
				{
					clean_type = type_name[:brace_idx].trim();
				}

				List{SymbolEntry} syms = ctx.ws.find_symbol_by_name(clean_type, ctx.sf);
				if (syms.len() > 0 && syms.get(0).node)
				{
					Node* sym_node = syms.get(0).node;
					inject_type_properties(items, sym_node.kind, type_name, ctx.missing_second_colon);
					return true;
				}

				if (constants::is_primitive(base_id))
				{
					inject_type_properties(items, NodeKind.VAR_DECL, type_name, ctx.missing_second_colon);
					return true;
				}

				return true;
			}

		case INSTANCE:
			{
				Location loc = { .line = (int)ctx.position.line, .column = (int)ctx.position.character };
				String type_name = ctx.is_designated_initializer ? base_id : type_of_text(ctx, ctx.sf, base_id);
				// An alias is the type it names.
				for (int depth = 0; depth < query::MAX_ALIAS_DEPTH; depth++)
				{
					Node*? decl = query::find_type_node_in_context(ctx.ws.ctx, ctx.sf, query::generic_base(type_name), ctx.loc);
					if (catch decl) break;
					if (decl.kind != ALIAS_DECL) break;
					String target = query::aliased_type(ctx.ws.ctx, ctx.sf, type_name);
					if (!target.len) break;
					type_name = target;
				}
				String clean_type = type_name;
				if (try brace_idx = type_name.index_of_char('{'))
				{
					clean_type = type_name[:brace_idx].trim();
				}

				if (clean_type.len == 0) return false;

				HashSet{String} seen_methods;
				seen_methods.tinit();

				Node*? type_node = type_or_symbol(ctx, clean_type);
				if (try type_node && type_node.kind == ENUM_DECL)
				{
					bool is_type_access = false;
					if (base_id == clean_type || base_id.ends_with(string::tformat("::%s", clean_type)))
					{
						String dummy = "";
						if (!@ok(query::find_local_decl_in_file(ctx.sf, base_id, &dummy, ctx.ws ? ctx.ws.ctx : null, loc)))
						{
							is_type_access = true;
						}
					}

					if (is_type_access)
					{
						provide_enum_variants(items, type_node, clean_type, ctx.prefix, false);
						if (takes_member_ref(ctx, base_id)) provide_enum_associated_params(items, type_node, clean_type, ctx.prefix);
					}
					else
					{
						provide_value_properties(ctx, items, type_name);
						provide_enum_associated_params(items, type_node, clean_type, ctx.prefix);
					}
					provide_methods_for_type(ctx, items, clean_type, &seen_methods);
					return true;
				}

				provide_value_properties(ctx, items, type_name);

				if (query::is_vector_type(clean_type))
				{
					inject_vector_swizzles(items, ctx.prefix, clean_type);
				}

				if (try type_node && type_node.kind == INTERFACE_DECL) provide_interface_methods(ctx, items, type_node, &seen_methods);

				// Typedefs and aliases keep the fields of the struct they stand for; only an inline typedef keeps the methods.
				Node*? fields_node = type_node;
				String fields_type = type_name;
				for (int depth = 0; depth < query::MAX_ALIAS_DEPTH; depth++)
				{
					if (try node = fields_node && (node.kind == TYPEDEF_DECL || node.kind == ALIAS_DECL))
					{
						fields_type = query::aliased_type(ctx.ws.ctx, ctx.sf, fields_type);
						fields_node = fields_type.len ? query::find_type_node_in_context(ctx.ws.ctx, ctx.sf, query::generic_base(fields_type), ctx.loc) : NOT_FOUND~;
						continue;
					}
					break;
				}

				if (try fields_node && fields_node.kind == STRUCT_DECL)
				{
					HashSet{String} seen_fields;
					seen_fields.tinit();
					if (ctx.is_designated_initializer && ctx.sf)
					{
						collect_already_set_fields(ctx.sf, ctx.offset - ctx.prefix.len, &seen_fields);
					}
					// Platform code built for several targets gets the fields of each of their variants.
					List{Node*} variants;
					variants.tinit();
					query::usable_variants(ctx.ws.ctx, ctx.sf, ctx.loc, fields_node, &variants);
					foreach (variant : variants)
					{
						if (variant.kind == STRUCT_DECL) collect_struct_fields_recursive(ctx, items, variant, fields_type, &seen_fields);
					}
				}

				if (!ctx.is_designated_initializer)
				{
					provide_methods_for_type(ctx, items, type_name, &seen_methods);
				}
				return true;
			}

		default:
			return false;
	}
}

// ---------------------------------------------------------------------------
// Context Classification
// ---------------------------------------------------------------------------

fn bool detect_attribute_context(Context* ctx, Location loc, AttributeTargetKind* out_target)
{
	if (!ctx || !ctx.sf || ctx.offset == 0 || ctx.offset > ctx.sf.content.len) return false;

	bool has_at_prefix = ctx.prefix.starts_with("@");
	bool has_at_char = !has_at_prefix && ctx.prefix.len == 0 && ctx.sf.content[ctx.offset - 1] == '@';
	if (!has_at_prefix && !has_at_char) return false;

	sz at_pos = has_at_prefix ? (ctx.offset - ctx.prefix.len) : (ctx.offset - 1);
	Token[] tokens = ctx.sf.lexer.tokens.array_view();
	sz at = utils::tokens_before(ctx.sf, at_pos);
	if (at >= tokens.len || utils::token_offset(ctx.sf.content, tokens[at]) != at_pos) return false;

	// Inside a contract, an `@` that starts a line begins a tag.
	sz docs = at - 1;
	while (docs >= 0 && tokens[docs].kind != DOCS_START && tokens[docs].kind != DOCS_END) docs--;
	if (docs >= 0 && tokens[docs].kind == DOCS_START)
	{
		Token prev = tokens[at - 1];
		if (prev.kind == DOCS_START || prev.kind == DOCS_TEXT || prev.range.end.line < tokens[at].range.start.line)
		{
			*out_target = CONTRACT;
			return true;
		}
	}

	AttributeTargetKind target = attribute_target(ctx, loc, tokens, at);
	if (target == NONE) return false;
	*out_target = target;
	return true;
}

<*
 Whether the `{` at `open` starts generic arguments, as in `List{int}`, rather than a body, as
 in `struct Foo {` or `enum Ex : Base {`.
*>
fn bool is_generic_args(Token[] tokens, sz open) @local
{
	if (open == 0) return false;
	TokenKind before = tokens[open - 1].kind;
	if (before != TYPE_IDENT && before != IDENT) return false;
	if (open == 1) return true;
	Token head = tokens[open - 2];
	return head.kind != COLON && !constants::is_type_decl_keyword(head.value);
}

<*
 Whether the `(` at `open` starts the parameters of a function, a macro or a function type.
*>
fn bool is_parameter_list(Token[] tokens, sz open) @local
{
	for (sz i = open - 1; i >= 0; i--)
	{
		TokenKind kind = tokens[i].kind;
		switch
		{
			case kind == FN || kind == MACRO:
				return true;
			case kind == RBRACE:
				sz brace = utils::matching_open(tokens, i);
				if (brace < 0 || !is_generic_args(tokens, brace)) return false;
				i = brace;
			case kind.is_identifier() || kind.is_base_type() || kind.is_int_literal():
				break;
			case kind == DOT || kind == SCOPE || kind == ASTERISK || kind == QUESTION:
			case kind == LBRACKET || kind == RBRACKET || kind == LVEC || kind == RVEC:
				break;
			default:
				return false;
		}
	}
	return false;
}

<*
 Target of the attributes written at the `@` token `at`, or NONE where an expression goes:
 `bool r = !@ok(v)`, `switch (@f(x))`, `const X @private = @f()`.
*>
fn AttributeTargetKind attribute_target(Context* ctx, Location loc, Token[] tokens, sz at) @local
{
	// The start of the statement, or of the `(` or `[` the `@` is in.
	sz head = 0;
	sz open = -1;
	bool after_eq;
	for LOOP: (sz i = at - 1; i >= 0; i--)
	{
		Token t = tokens[i];
		switch (t.kind)
		{
			case RPAREN:
			case RBRACKET:
				i = utils::matching_open(tokens, i);
			case RBRACE:
				sz brace = utils::matching_open(tokens, i);
				if (brace < 0 || !is_generic_args(tokens, brace))
				{
					head = i + 1;
					break LOOP;
				}
				i = brace;
			case LPAREN:
			case LBRACKET:
				open = i;
				head = i + 1;
				break LOOP;
			case COLON:
				// The base type of `enum Ex : int` continues the declaration.
				if (i >= 2 && tokens[i - 1].kind == TYPE_IDENT && constants::is_type_decl_keyword(tokens[i - 2].value)) break;
				head = i + 1;
				break LOOP;
			case EQ:
				after_eq = true;
			case LBRACE:
			case EOS:
			case DOCS_START:
			case DOCS_TEXT:
			case DOCS_END:
				head = i + 1;
				break LOOP;
			default:
				// These start a statement even when the one before lacks its `;`; `fn` also starts lambdas.
				if (t.kind == FN || !(Keyword::lookup_field(name, t.value).flags.is_top_level ?? false)) break;
				head = i;
				break LOOP;
		}
	}
	if (head < at && tokens[head].kind == EXTERN) head++;
	String head_word = head < at ? tokens[head].value : "";
	if (open < 0 && head_word == "attrdef") return ATTRDEF;
	if (at == 0) return NONE;

	AttributeTargetKind decl_target = NONE;
	if (open < 0)
	{
		switch (head_word)
		{
			case "import": decl_target = IMPORT;
			case "module": decl_target = MODULE;
			case "fn":
			case "macro": decl_target = FUNCTION;
			case "enum":
			case "constdef":
			case "constset": decl_target = ENUM;
			case "faultdef":
			case "excuse": decl_target = FAULT;
			default: if (constants::is_type_decl_keyword(head_word)) decl_target = TYPE;
		}
	}

	Token prev = tokens[at - 1];
	switch (prev.kind)
	{
		case RVEC:
			// Only `@simd` follows a vector type; its length must be fixed and a power of two.
			sz lvec = at - 2;
			while (lvec >= 0 && tokens[lvec].kind != LVEC) lvec--;
			if (lvec < 0) return NONE;
			if (lvec + 2 == at - 1)
			{
				Token len = tokens[lvec + 1];
				if (len.kind == ASTERISK) return NONE;
				if (try n = len.value.to_long() && (n <= 0 || (n & (n - 1)) != 0)) return NONE;
			}
			return VECTOR_TYPE;
		case RPAREN:
			sz paren = utils::matching_open(tokens, at - 1);
			if (paren <= 0) return NONE;
			if (is_parameter_list(tokens, paren)) return FUNCTION;
			TokenKind callee = tokens[paren - 1].kind;
			switch
			{
				case callee == AT_IDENT || callee == AT_TYPE_IDENT:
					// An attribute's arguments, or a macro call.
					AttributeTargetKind target = attribute_target(ctx, loc, tokens, paren - 1);
					return target != NONE ? target : CALL;
				case callee == SWITCH:
					return SWITCH;
				case decl_target != NONE:
					return decl_target;
				case callee.is_identifier() || callee == RPAREN || callee == RBRACKET || callee == RBRACE:
					return CALL;
				default:
					// A cast, a group or a statement head such as `if (x)`.
					return NONE;
			}
		case AT_IDENT:
		case AT_TYPE_IDENT:
			AttributeTargetKind target = attribute_target(ctx, loc, tokens, at - 1);
			if (target != NONE) return target;
		default:
			break;
	}

	// Declarations: attributes follow the name, before any `=`.
	bool is_name = prev.kind.is_identifier();
	if (after_eq || !(is_name || prev.kind.is_base_type() || prev.kind == GREATER)) return NONE;
	if (open >= 0)
	{
		return is_name && tokens[open].kind == LPAREN && is_parameter_list(tokens, open) ? PARAMETER : NONE;
	}
	if (decl_target != NONE) return decl_target;
	// A guess from `Type name`, which incomplete lines without `;` would fake across lines.
	if (!is_name || prev.range.end.line != tokens[at].range.start.line) return NONE;

	if (loc.line >= 0)
	{
		foreach (stmt : ctx.sf.ast.statements)
		{
			if (!stmt || !stmt.range.contains(loc)) continue;
			if (stmt.kind == STRUCT_DECL) return FIELD;
			if (stmt.kind == ENUM_DECL) return ENUM_MEMBER;
			if (stmt.kind == FAULTDEF_DECL) return FAULT;
		}
	}

	if (at - 1 <= head) return NONE;
	TokenKind type_end = tokens[at - 2].kind;
	switch
	{
		case type_end == TYPE_IDENT || type_end == CT_TYPE_IDENT || type_end.is_base_type():
		case type_end == ASTERISK || type_end == QUESTION || type_end == RBRACKET || type_end == RVEC || type_end == RBRACE:
		case type_end == CONST || type_end == STATIC || type_end == TLOCAL || type_end == VAR:
			return VARIABLE;
		default:
			return NONE;
	}
}

<*
 Names of the values handled by the cases of `switch_node` other than the
 one at `loc`: `RED` for `case RED:` and `case Color.RED:`.
*>
fn void collect_already_handled_cases(Node* switch_node, Location loc, HashSet{String}* out_set) @local
{
	NodeArray cases = switch_node.kind == SWITCH_STMT ? switch_node.as(SwitchStmt).cases : switch_node.as(CtSwitchStmt).cases;
	foreach (c : cases)
	{
		if (!c || c.kind != CASE_STMT || c.range.contains(loc)) continue;
		Node*? value = c.as(CaseStmt).expr;
		if (try v = value && v.kind == ACCESS_EXPR) value = v.as(AccessExpr).member.get();
		if (try v = value && v.kind == IDENT_EXPR) out_set.add(v.as(IdentExpr).ident.text);
	}
}

<*
 Words left of the last `=` before `offset`, on its line and in its clause: each a run of adjacent
 tokens, as a view into the source, so comments between them are skipped. `Color c = ` gives
 `Color`, `c`.
 @param [&in] sf
*>
fn String[] assignment_words(SourceFile* sf, sz offset) @local
{
	Token[] tokens = sf.lexer.tokens.array_view();
	sz eq = utils::tokens_before(sf, offset);
	while (eq > 0 && tokens[eq - 1].kind != EQ) eq--;
	if (eq == 0) return {};
	eq--;

	int line = tokens[eq].range.start.line;
	sz first = eq;
	int depth = 0;
	while LOOP: (first > 0 && tokens[first - 1].range.start.line == line)
	{
		switch (tokens[first - 1].kind)
		{
			case RPAREN:
			case RBRACKET:
			case RBRACE:
				depth++;
			case LPAREN:
			case LBRACKET:
			case LBRACE:
				if (depth == 0) break LOOP;
				depth--;
			case COMMA:
			case EOS:
				if (depth == 0) break LOOP;
			default:
				break;
		}
		first--;
	}

	List{String} words;
	words.tinit();
	for (sz i = first; i < eq;)
	{
		sz start = utils::token_offset(sf.content, tokens[i]);
		sz j = i + 1;
		while (j < eq && utils::token_offset(sf.content, tokens[j]) == utils::token_offset(sf.content, tokens[j - 1]) + tokens[j - 1].value.len) j++;
		Token last = tokens[j - 1];
		words.push(sf.content[start : utils::token_offset(sf.content, last) + last.value.len - start]);
		i = j;
	}
	return words.array_view();
}

fn ScopeKind detect_completion_scope(Context* ctx, String* out_expected_type, Location loc = { -1, -1 })
{
	if (!ctx || !ctx.sf || ctx.offset == 0 || ctx.offset > ctx.sf.content.len) return EXECUTION;

	AttributeTargetKind attr_target = NONE;
	if (detect_attribute_context(ctx, loc, &attr_target))
	{
		ctx.attr_target = attr_target;
		return ATTRIBUTE;
	}

	String line_prefix = utils::extract_line_prefix(ctx.sf.content, ctx.offset);

	if (line_prefix == "import" || line_prefix.starts_with("import ") || line_prefix.starts_with("import\t") ||
	    line_prefix == "module" || line_prefix.starts_with("module ") || line_prefix.starts_with("module\t"))
	{
		return IMPORT;
	}

	String text_before = line_prefix[:line_prefix.len - ctx.prefix.len].trim();
	if (constants::is_type_decl_keyword(text_before))
	{
		return NONE;
	}

	if (text_before == "return" || text_before.starts_with("return "))
	{
		if (loc.line >= 0)
		{
			foreach (stmt : ctx.sf.ast.statements)
			{
				if (stmt && stmt.range.contains(loc) && stmt.kind == FN_DECL)
				{
					FnDecl* fd = stmt.as(FnDecl);
					String rtype = cursor::raw_type_identifier(fd.ret_type) ?? cursor::spelling(fd.ret_type, tmem);
					rtype = rtype.trim_right("*&? \t");
					if (rtype.len > 0)
					{
						if (out_expected_type) *out_expected_type = rtype;
						return TYPE_ASSIGNMENT;
					}
					break;
				}
			}
		}
	}

	String text_before_case = text_before;
	if (text_before_case.starts_with("case") || text_before_case.starts_with("$case"))
	{
		String rem = text_before_case.strip_prefix("$case").strip_prefix("case").trim();
		if (rem.len == 0 || rem == ":" || rem.starts_with(".."))
		{
			Node*? switch_node = query::enclosing_switch(ctx.sf, loc);
			Node*? cond = NOT_FOUND~;
			if (try sw = switch_node) cond = sw.kind == SWITCH_STMT ? sw.as(SwitchStmt).cond.get() : sw.as(CtSwitchStmt).cond.get();
			// `switch (a, b)` switches on its last expression.
			if (try c = cond && c.kind == COND_EXPR) cond = c.as(CondExpr).exprs.len ? c.as(CondExpr).exprs[^1] : NOT_FOUND~;
			String switch_type = ctx.ws && ctx.ws.ctx ? (query::type_of(ctx.ws.ctx, ctx.sf, cond, loc) ?? "") : "";
			if (switch_type.len > 0)
			{
				if (out_expected_type) *out_expected_type = switch_type;
				ctx.switch_node = ast::@nullable(switch_node);
				return TYPE_ASSIGNMENT;
			}
		}
		// Right after the label's `:`; a statement may follow on the same line.
		if (rem.ends_with(":") && !rem.ends_with("::") && !ctx.prefix.len) return NONE;
	}

	if ((text_before_case == "default:" || text_before_case == "$default:") && !ctx.prefix.len) return NONE;

	String text_before_cmp = line_prefix[:line_prefix.len - ctx.prefix.len].trim_right();
	if (text_before_cmp.ends_with("==") || text_before_cmp.ends_with("!="))
	{
		String lhs_part = text_before_cmp[:text_before_cmp.len - 2].trim_right();
		sz lhs_end = lhs_part.ptr - ctx.sf.content.ptr + lhs_part.len;
		sz expr_start = utils::scan_base_expression_start(ctx.sf, lhs_end);
		if (lhs_end > expr_start)
		{
			String lhs_expr = ctx.sf.content[expr_start : lhs_end - expr_start];
			if (lhs_expr.len > 0)
			{
				String resolved_type = type_of_text(ctx, ctx.sf, lhs_expr);
				if (resolved_type.len > 0)
				{
					if (out_expected_type) *out_expected_type = resolved_type;
					return TYPE_ASSIGNMENT;
				}
			}
		}
	}

	if (try eq_idx = line_prefix.rindex_of_char('='))
	{
		bool is_arrow = eq_idx + 1 < line_prefix.len && line_prefix[eq_idx + 1] == '>';
		if (!is_arrow && (eq_idx == 0 || (line_prefix[eq_idx - 1] != '=' && line_prefix[eq_idx - 1] != '!' && line_prefix[eq_idx - 1] != '<' && line_prefix[eq_idx - 1] != '>')))
		{
			String des_type = initializer_slot_type(ctx, ctx.sf);
			if (des_type.len > 0)
			{
				if (out_expected_type) *out_expected_type = des_type;
				return TYPE_ASSIGNMENT;
			}

			String[] words = assignment_words(ctx.sf, ctx.offset);
			if (words.len >= 2)
			{
				String candidate_type = words[^2].trim().trim_right("*& \t");
				if (candidate_type.len > 0 && (candidate_type[0].is_upper() || candidate_type.contains("::") || candidate_type == "fault"))
				{
					if (out_expected_type) *out_expected_type = candidate_type;
					return TYPE_ASSIGNMENT;
				}
			}
			if (words.len >= 1)
			{
				String resolved_type = type_of_text(ctx, ctx.sf, words[^1]);
				if (resolved_type.len > 0)
				{
					if (out_expected_type) *out_expected_type = resolved_type;
					return TYPE_ASSIGNMENT;
				}
			}
		}
	}

	bool in_parens = false;
	if (ctx.sf && ctx.offset > 0)
	{
		CallTargetInfo target_info = utils::parse_call_context(ctx.sf, ctx.offset);
		in_parens = target_info.in_parens;
		if (target_info.is_valid && target_info.callee_name.len > 0)
		{
			String param_type = active_param_type(ctx, ctx.sf, target_info);
			if (param_type.len > 0 && out_expected_type) *out_expected_type = param_type;
		}
	}

	if (loc.line >= 0)
	{
		foreach (stmt : ctx.sf.ast.statements)
		{
			if (stmt && stmt.range.contains(loc))
			{
				switch (stmt.kind)
				{
					case FN_DECL:
						{
							FnDecl* fd = stmt.as(FnDecl);
							if (fd.body.contains(loc)) return in_parens ? EXPRESSION : EXECUTION;
							return GLOBAL;
						}
					case MACRO_DECL:
						{
							MacroDecl* md = stmt.as(MacroDecl);
							if (md.body.contains(loc)) return in_parens ? EXPRESSION : EXECUTION;
							return GLOBAL;
						}
					case STRUCT_DECL:
						return CONTAINER;
					case ENUM_DECL:
						return ENUM;
					default:
						return GLOBAL;
				}
			}
		}
		return GLOBAL;
	}

	return EXECUTION;
}

fn void provide_expected_type_completions(Context* ctx, List{CompletionItem}* items, String type_name, HashSet{String}* excluded_names = null)
{
	if (!ctx.ws || type_name.len == 0) return;

	if (try node = type_or_symbol(ctx, type_name) && node.kind == ENUM_DECL)
	{
		EnumDecl* ed = node.as(EnumDecl);
		foreach (variant : ed.variants)
		{
			if (!variant || variant.kind != VAR_DECL) continue;
			VarDecl* vd = variant.as(VarDecl);
			String vname = vd.name.text();
			if (excluded_names && excluded_names.contains(vname)) continue;
			if (vname.len > 0 && fuzzy_match(vname, ctx.prefix))
			{
				items.push(
				{
					.label = vname,
					.kind = ENUMMEMBER,
					.detail = string::tformat("enum %s", type_name),
					.insertText = vname,
					.filterText = vname,
					.sortText = string::tformat("0000_%s", vname),
					.data = string::tformat("enum_variant:%s:%s", type_name, vname)
				}
				);
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Item Resolution
// ---------------------------------------------------------------------------

fn void resolve_item(LspProject* project, CompletionItem* item)
{
	if (!project || !item || item.label.len == 0) return;
	if (!item.detail.len) item.detail = item.labelDetails.description;

	if (item.documentation.kind.len == 0)
	{
		item.documentation.kind = MARKDOWN;
	}

	if (item.kind == KEYWORD) return;

	Node*? target_node = NOT_FOUND~;

	if (item.data.len > 0)
	{

		//if (item.data == "property") return; /// why vscode, why you do this to me

		if (item.data.starts_with("local:"))
		{
			String vname = item.data.strip_prefix("local:");
			String vtype = item.detail.len > 0 ? item.detail : "var";
			DString md_buf;
			md_buf.tinit();
			md_buf.appendf("```c3\n%s %s\n```", vtype, vname);
			item.documentation = {
				.kind = MARKDOWN,
				.value = md_buf.str_view()
			};
			return;
		}

		if (item.data.starts_with("module:"))
		{
			String mod_name = item.data.strip_prefix("module:");
			String doc_comment = "";
			if (project.workspace.ctx)
			{
				if (try mod = analysis::find_module_by_identifier(&project.workspace, "", mod_name) && mod.module_decls.len() > 0)
				{
					doc_comment = declaration::docs((Node*)mod.module_decls.get(0));
				}
			}

			DString md_buf;
			md_buf.tinit();
			md_buf.appendf("```c3\nmodule %s\n```", mod_name);
			if (doc_comment.len > 0) md_buf.appendf("\n\n%s", doc_comment);

			item.documentation = {
				.kind = MARKDOWN,
				.value = md_buf.str_view()
			};
			return;
		}

		if (item.data.starts_with("enum_variant:"))
		{
			String payload = item.data.strip_prefix("enum_variant:");
			if (try colon_idx = payload.index_of_char(':'))
			{
				String enum_name = payload[:colon_idx];
				String variant_name = payload[colon_idx + 1..];

				List{SymbolEntry} syms = project.workspace.find_symbol_by_name(enum_name);
				if (syms.len() > 0 && syms.get(0).node && syms.get(0).node.kind == ENUM_DECL)
				{
					foreach (v : syms.get(0).node.as(EnumDecl).variants)
					{
						if (v && v.kind == VAR_DECL && v.as(VarDecl).name.is(variant_name))
						{
							target_node = v;
							break;
						}
					}
				}
			}
		}
		else if (item.data.starts_with("method:"))
		{
			String payload = item.data.strip_prefix("method:");
			if (try colon_idx = payload.index_of_char(':'))
			{
				String type_name = payload[:colon_idx];
				String method_name = payload[colon_idx + 1..];
				target_node = query::find_method_in_type(project.workspace.ctx, type_name, method_name);
			}
		}
		else if (item.data.starts_with("field:"))
		{
			String payload = item.data.strip_prefix("field:");
			if (try colon_idx = payload.index_of_char(':'))
			{
				String type_name = payload[:colon_idx];
				String field_name = payload[colon_idx + 1..];
				target_node = query::find_member_in_type(project.workspace.ctx, type_name, field_name);
			}
		}
		else if (item.data.starts_with("symbol:"))
		{
			String payload = item.data.strip_prefix("symbol:");
			String base = "";
			String sym = payload;
			if (try colon_idx = payload.index_of_char(':'))
			{
				base = payload[:colon_idx];
				sym = payload[colon_idx + 1..];
			}

			if (base.len > 0 && project.workspace.ctx)
			{
				AnalyzerContext* actx = project.workspace.ctx;
				if (try mod = analysis::find_module_by_identifier(&project.workspace, "", base))
				{
					String qname = string::tformat("%s::%s", mod.name, sym);
					if (actx.registry)
					{
						if (try fn_info = actx.registry.functions.get(qname))
						{
							target_node = fn_info.node;
						}
						else if (try mac_info = actx.registry.macros.get(qname))
						{
							target_node = mac_info.node;
						}
						else if (try ty_info = actx.registry.types.get(qname))
						{
							target_node = ty_info.node;
						}
					}
					if (catch target_node)
					{
						foreach (n : mod.nodes)
						{
							if (!n || n.kind == ERROR) continue;
							if (n.kind == FAULTDEF_DECL)
							{
								FaultdefDecl* fd = n.as(FaultdefDecl);
								foreach (fault_node : fd.faults)
								{
									if (!fault_node || fault_node.kind != FAULT_DECL) continue;
									FaultDecl* fdecl = fault_node.as(FaultDecl);
									if (fdecl.name.is(sym))
									{
										target_node = fault_node;
										break;
									}
								}
								if (@ok(target_node)) break;
							}
							String sname = cursor::spelling(n, tmem);
							if (sname == sym || sname.strip_prefix("@") == sym.strip_prefix("@"))
							{
								target_node = n;
								break;
							}
						}
					}
				}

				if (catch target_node)
				{
					target_node = query::find_method_in_type(actx, base, sym) ?? query::find_member_in_type(actx, base, sym);
				}
			}
		}
	}

	if (item.kind == MODULE)
	{
		DString md_buf;
		md_buf.tinit();
		md_buf.appendf("```c3\nmodule %s\n```", item.label);
		item.documentation = {
			.kind = MARKDOWN,
			.value = md_buf.str_view()
		};
		return;
	}

	if (item.documentation.value.len > 0) return;

	String sym_name = item.label;

	if (catch target_node)
	{
		List{SymbolEntry} syms = project.workspace.find_symbol_by_name(sym_name);
		if (syms.len() == 0 && sym_name.starts_with("@"))
		{
			syms = project.workspace.find_symbol_by_name(sym_name.strip_prefix("@"));
		}
		if (syms.len() > 0 && syms.get(0).node)
		{
			target_node = syms.get(0).node;
		}
	}

	if (catch target_node) return;

	DString md_buf;
	md_buf.tinit();
	md_buf.append(declaration::header(project.workspace.ctx, target_node, sym_name));
	String doc_comment = declaration::docs(target_node);
	if (doc_comment.len > 0) md_buf.appendf("\n\n%s", doc_comment);

	item.documentation = {
		.kind = MARKDOWN,
		.value = md_buf.str_view()
	};
}

// ---------------------------------------------------------------------------
// Entry Point
// ---------------------------------------------------------------------------

<*
 Whether `offset` is inside the text of a string, character or bytes literal, an unterminated
 one included, where nothing is completed.
 @param [&in] sf
*>
fn bool in_literal(SourceFile* sf, sz offset) @local
{
	sz count = utils::tokens_before(sf, offset);
	if (count == 0) return false;
	Token token = sf.lexer.tokens[count - 1];
	sz end = utils::token_offset(sf.content, token) + token.value.len;
	switch (token.kind)
	{
		case STRING_LITERAL:
		case CHAR_LITERAL:
		case BYTES_LITERAL:
			return offset < end;
		case ERROR:
			// An unterminated literal is still being typed at its end.
			return token.value.len > 0 && (token.value[0] == '"' || token.value[0] == '\'' || token.value[0] == '`') && offset <= end;
		default:
			return false;
	}
}

<*
 Most items one completion request returns; the list is incomplete, so
 clients ask again as the typed prefix narrows it.
*>
const MAX_ITEMS = 200;

<*
 Completion items at `pos`, each showing its `detail` on its row.
*>
fn CompletionItem[]? resolve(LspProject* project, Uri uri, LspPosition pos, CompletionContext context = {})
{
	CompletionItem[] items = collect(project, uri, pos, context)!;
	if (items.len > MAX_ITEMS)
	{
		quicksort(items, &ranked_before);
		items = items[:MAX_ITEMS];
	}
	foreach (&item : items) item.labelDetails.description = item.detail;
	return items;
}

<*
 Client order: by `sortText`, the label when it has none, then by label;
 same-named symbols of different modules by `data`, which holds the module.
*>
fn int ranked_before(CompletionItem* a, CompletionItem* b) @local
{
	int order = (a.sortText ?: a.label).compare_to(b.sortText ?: b.label);
	if (order) return order;
	order = a.label.compare_to(b.label);
	return order ? order : a.data.compare_to(b.data);
}

<*
 Whether the cursor is in a feature list: in the parentheses of `@feat(` or
 `$feat(`, or after `$featdef NAME =`. Read from the tokens, which a list
 being typed leaves incomplete.
 @param [&in] ctx
*>
fn bool in_feature_list(Context* ctx) @local
{
	if (!ctx.sf.lexer) return false;
	Token[] tokens = ctx.sf.lexer.tokens.array_view();
	int depth;
	for (sz i = utils::tokens_before(ctx.sf, ctx.offset); i > 0; i--)
	{
		switch (tokens[i - 1].kind)
		{
			case CONST_IDENT:
			case IDENT:
			case TYPE_IDENT:
			case BANG:
			case AMP:
			case BIT_OR:
			case COMMA:
				continue;
			case RPAREN:
				depth++;
			case LPAREN:
				if (depth-- > 0) continue;
				if (i < 2) return false;
				Token before = tokens[i - 2];
				return before.kind == CT_FEATURE || (before.kind == AT_IDENT && (AttributeKind::lookup_field(str, before.value) ?? AttributeKind.NONE) == FEAT);
			case EQ:
				return depth == 0 && i >= 3 && tokens[i - 2].kind == CONST_IDENT && tokens[i - 3].kind == CT_FEATDEF;
			default:
				return false;
		}
	}
	return false;
}

<*
 Feature names: those declared with `$featdef`, those set for the build, then c3c's built-in ones.
 @param [&in] ctx
*>
fn void provide_features(Context* ctx, List{CompletionItem}* items) @local
{
	AnalyzerContext* actx = ctx.ws.ctx;
	List{String} offered;
	offered.tinit();
	actx.registry.features.@each(; name, info)
	{
		if (fuzzy_match(name, ctx.prefix))
		{
			Node* node = query::featdef_of(actx, name) ?? info.node;
			offered.push(name);
			items.push({ .label = name, .kind = CONSTANT, .detail = declaration::signature(actx, node, name, true),
				.documentation = { .kind = MARKDOWN, .value = declaration::docs(node) },
				.insertText = name, .filterText = name, .sortText = string::tformat("0001_%s", name), .textEdit = replace_typed(ctx, name) });
		}
	};
	foreach (name : context::features_of(ctx.ws.ctx, ctx.sf))
	{
		if (array::contains(offered.array_view(), name) || @ok(BuiltinFeature::lookup_field(name, name)) || !fuzzy_match(name, ctx.prefix)) continue;
		offered.push(name);
		items.push({ .label = name, .kind = CONSTANT, .detail = "set for the build",
			.insertText = name, .filterText = name, .sortText = string::tformat("0001_%s", name), .textEdit = replace_typed(ctx, name) });
	}
	foreach (feature : BuiltinFeature::values)
	{
		String name = feature.name;
		if (!fuzzy_match(name, ctx.prefix)) continue;
		items.push({ .label = name, .kind = CONSTANT, .detail = "built-in feature", .documentation = { .kind = MARKDOWN, .value = feature.doc },
			.insertText = name, .filterText = name, .sortText = string::tformat("0002_%s", name), .textEdit = replace_typed(ctx, name) });
	}
}

fn CompletionItem[]? collect(LspProject* project, Uri uri, LspPosition pos, CompletionContext context) @local
{
	List{CompletionItem} items;
	items.init(tmem);

	SourceFile*? sf = project.workspace.get_source_file_by_path(uri.path);
	if (catch sf) return items.array_view();

	sz offset = utils::compute_byte_offset(sf.content, pos.line, pos.character);

	Location loc = {
		.line = (int)pos.line,
		.column = (int)pos.character
	};
	if (sf.lexer && (sf.lexer.in_comment(loc) || in_literal(sf, offset))) return items.array_view();

	String caller_mod = query::get_module_name_at_location(sf, loc);

	bool is_stmt = false;
	if (offset <= sf.content.len)
	{
		sz p = offset;
		is_stmt = true;
		while (p < sf.content.len && sf.content[p] != '\n')
		{
			if (sf.content[p] == ';') { is_stmt = false; break; }
			p++;
		}
	}

	Context ctx = {
		.uri = uri,
		.position = pos,
		.loc = loc,
		.offset = offset,
		.ws = &project.workspace,
		.sf = sf,
		.allocator = tmem,
		.scope = EXECUTION,
		.attr_target = NONE,
		.access = NONE,
		.base_identifier = "",
		.expected_type = "",
		.caller_mod = caller_mod,
		.missing_second_colon = false,
		.is_designated_initializer = false,
		.designated_has_dot = false,
		.is_stmt = is_stmt
	};

	ctx.prefix = utils::extract_prefix(sf.content, ctx.offset);
	// No name completes a number literal, such as `10` or `1.`, that the cursor is in.
	if (sz before = utils::tokens_before(sf, ctx.offset))
	{
		Token last = sf.lexer.tokens[before - 1];
		bool is_number = last.kind.is_int_literal() || last.kind.is_float_literal();
		if (is_number && utils::token_offset(sf.content, last) + last.value.len >= ctx.offset) return items.array_view();
	}

	// After `$$` only the compiler's builtins fit.
	if (ctx.prefix.starts_with("$$"))
	{
		foreach (b : Builtin::values)
		{
			String label = string::tformat("$$%s", b.name);
			if (!fuzzy_match(label, ctx.prefix)) continue;
			InsertTextFormat format = PLAIN_TEXT;
			String insert_text = label;
			if (!has_lparen_ahead(&ctx))
			{
				List{CallParam} required;
				required.tinit();
				foreach (param : b.params.tsplit(", "))
				{
					if (param.len && !param.contains("...") && !param.contains("=")) required.push({ param, false });
				}
				insert_text = string::tformat("%s()", label);
				if (required.len())
				{
					DString out;
					out.tinit();
					append_snippet_text(&out, label);
					out.append_char('(');
					append_placeholders(&out, required.array_view());
					out.append_char(')');
					format = SNIPPET;
					insert_text = out.str_view();
				}
			}
			items.push({ .label = label, .kind = FUNCTION, .detail = b.signature(), .documentation = { .kind = MARKDOWN, .value = b.doc },
				.insertText = insert_text, .insertTextFormat = format, .filterText = label, .sortText = string::tformat("0001_%s", b.name),
				.textEdit = replace_typed(&ctx, insert_text) });
		}
		foreach (c : BuiltinConstant::values)
		{
			String label = string::tformat("$$%s", c.name);
			if (!fuzzy_match(label, ctx.prefix)) continue;
			items.push({ .label = label, .kind = CONSTANT, .detail = "compiler builtin constant", .documentation = { .kind = MARKDOWN, .value = c.doc },
				.insertText = label, .filterText = label, .sortText = string::tformat("0001_%s", c.name), .textEdit = replace_typed(&ctx, label) });
		}
		return items.array_view();
	}

	if (in_feature_list(&ctx))
	{
		provide_features(&ctx, &items);
		return items.array_view();
	}

	String expected_type = "";
	ScopeKind scope = detect_completion_scope(&ctx, &expected_type, loc);
	ctx.scope = scope;
	ctx.expected_type = expected_type;

	detect_access_context(&ctx, sf);

	sz word_start = sf.lexer ? sf.lexer.first_token_at({ loc.line, loc.column - (int)ctx.prefix.len }) : 0;
	TokenKind jump = word_start ? sf.lexer.tokens[word_start - 1].kind : EOF;
	bool space_triggered = context.triggerKind == TRIGGER_CHARACTER && context.triggerCharacter == " ";
	if (space_triggered && ctx.scope != IMPORT && !expected_type.len && jump != BREAK && jump != CONTINUE && jump != NEXTCASE)
	{
		return items.array_view();
	}

	if (jump == NEXTCASE) provide_labels(&ctx, &items, loc, jump);

	if (ctx.scope == NONE)
	{
		return items.array_view();
	}
	else if (jump == BREAK || jump == CONTINUE)
	{
		provide_labels(&ctx, &items, loc, jump);
	}
	else if (ctx.scope == ATTRIBUTE && ctx.attr_target == CONTRACT)
	{
		provide_contract_tags(&ctx, &items);
	}
	else if (ctx.scope == ATTRIBUTE)
	{
		provide_builtin_attributes_for_target(&ctx, &items, ctx.attr_target);
		if (ctx.attr_target != IMPORT && ctx.attr_target != MODULE && ctx.attr_target != CALL && ctx.attr_target != SWITCH && ctx.attr_target != ATTRDEF && ctx.attr_target != VECTOR_TYPE)
		{
			provide_attrmacros(&ctx, &items);
		}
	}
	else if (ctx.scope == IMPORT)
	{
		provide_module_paths(&ctx, &items, sf, offset);
	}
	else if ((jump == IDENT || jump == CONST_IDENT || jump == CT_IDENT) && sf.lexer.tokens[word_start - 1].range.end.line == loc.line)
	{
		// No identifier follows an identifier on its line; a declared name takes only attributes.
		return items.array_view();
	}
	else if (ctx.access != NONE)
	{
		provide_member_access(&ctx, &items);
	}
	else
	{
		bool is_enum_expected = false;
		if (expected_type.len > 0 && project.workspace.ctx)
		{
			if (try node = type_or_symbol(&ctx, expected_type) && node.kind == ENUM_DECL) is_enum_expected = true;
		}

		if (is_enum_expected)
		{
			Node*? switch_node = ctx.switch_node.get();
			bool in_switch = @ok(switch_node);
			HashSet{String} seen_cases;
			seen_cases.tinit();
			if (try switch_node && ctx.sf)
			{
				collect_already_handled_cases(switch_node, ctx.loc, &seen_cases);
			}
			provide_named_args(&ctx, &items);
			provide_expected_type_completions(&ctx, &items, expected_type, in_switch ? &seen_cases : null);
			provide_locals(&ctx, &items);
			provide_global(&ctx, &items);
			provide_modules(&ctx, &items);
		}
		else
		{
			bool in_type_pos = is_type_position(&ctx);
			if (in_type_pos)
			{
				provide_builtin_types(&ctx, &items);
				provide_global_types_only(&ctx, &items);
				provide_modules(&ctx, &items);
				provide_generic_params(&ctx, &items);

				sz p = ctx.offset - ctx.prefix.len;
				while (p > 0 && (ctx.sf.content[p - 1] == ' ' || ctx.sf.content[p - 1] == '\t')) p--;
				if (p > 0 && ctx.sf.content[p - 1] == ':')
				{
					if (fuzzy_match("inline", ctx.prefix))
					{
						items.push(
						{
							.label = "inline",
							.kind = KEYWORD,
							.detail = "Keyword",
							.insertText = "inline",
							.filterText = "inline",
							.sortText = "0000_inline"
						}
						);
					}
				}
			}
			else
			{
				provide_named_args(&ctx, &items);
				if (expected_type.len > 0)
				{
					provide_expected_type_completions(&ctx, &items, expected_type);
				}
				provide_locals(&ctx, &items);
				provide_generic_params(&ctx, &items);
				provide_global(&ctx, &items);
				provide_modules(&ctx, &items);
				provide_builtin_types(&ctx, &items);
				provide_keywords(&ctx, &items);
			}
		}
	}

	// Clients do not count `$` or `#` as part of the word, so they would keep the typed sigil.
	bool sigil_typed = ctx.prefix.starts_with("$") || ctx.prefix.starts_with("#");
	foreach (&item : items)
	{
		if (item.documentation.value.len && !item.documentation.kind.len)
		{
			item.documentation.kind = MARKDOWN;
		}
		if (sigil_typed && !item.textEdit) item.textEdit = replace_typed(&ctx, item.insertText ?: item.label);
	}

	return items.array_view();
}