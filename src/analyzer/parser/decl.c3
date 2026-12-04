module analyzer::parser;
import analyzer::core;
import analyzer::lexer;
import std::collections::list;
import std::io;
<*
 module_decl ::= module path_expr ';' attributes?
 @require scope.ctx.current.kind == MODULE
*>
fn Node* parse_module_decl(ContextScope scope)
{
	diagnostics::log_debug("parse_mod");

	ParseContext* ctx = scope.ctx;
	Range start = ctx.current.range;

	advance(ctx);

	ModuleDecl* node = ctx.ast.alloc_node(ModuleDecl, start);
	defer node.range.end = ctx.peek(-1).range.end;
	Node* path = parse_path_expr(scope);
	if (!path || path.kind != PATH_EXPR)
	{
		diagnostics::error(ctx.context, ctx.current.range, "Expected a valid path");
		node.flags.has_error = true;
		synchronize(ctx, DECLARATION);
		return (Node*)node;
	}
	node.path.set(path);

	parse_decl_tail(scope, node);

	(void)expect(ctx, node, EOS);

	return (Node*)node;
}

<*
 @require scope.ctx.current.kind == DOCS_START
*>
fn Node* parse_contract_decl(ContextScope scope) => @pool()
{
	ParseContext* ctx = scope.ctx;
	ContractDecl* node = ctx.ast.alloc_node(ContractDecl, ctx.current.range);
	defer node.range.end = ctx.peek(-1).range.end;

	List{Node*} ensures;  ensures.tinit();
	List{Node*} requires; requires.tinit();
	List{Node*} params;   params.tinit();
	List{Node*} returns;  returns.tinit();

	advance(ctx);

	if (ctx.is(DOCS_TEXT))
	{
		node.comment.set(ctx.ident(ctx.current));
		advance(ctx);
	}

	while (!ctx.eof() && !ctx.is(DOCS_END))
	{
		String attr = ctx.current.value;
		diagnostics::log_debug("parse_contract - attribute = %s", attr);

		if (consume(ctx, AT_IDENT))
		{
			DocTag? tag = DocTag::lookup_field(name, attr[1..]);
			if (catch tag)
			{
				advance(ctx);
				continue;
			}
			switch (tag)
			{
				case REQUIRE:
					diagnostics::log_debug("parse_contract_decl - @require");
					requires.push(parse_contract_expr(scope));
				case ENSURE:
					diagnostics::log_debug("parse_contract_decl - @ensure");
					ensures.push(parse_contract_expr(scope));
				case PARAM:
					params.push(parse_contract_param(scope));
				case DEPRECATED:
					diagnostics::log_debug("parse_contract_decl - @deprecated");
					AttributeDecl* n = ctx.ast.alloc_node(AttributeDecl, ctx.current.range);
					node.deprecated.set(n);
					n.name.set(ctx.ident_string(attr));
					n.attribute_kind = DEPRECATED;
					if (ctx.current.kind == EOS && ctx.peek(1).kind == STRING_LITERAL)
					{
						advance(ctx);
					}
					if (ctx.is(STRING_LITERAL))
					{
						n.exprs = alloc::alloc_array(ctx.allocator, Node*, 1);
						n.exprs[0] = parse_expr(scope);
						diagnostics::log_debug("parser @deprecated string");
					}
				case PURE:
					node.is_pure = true;
				case RETURN:
					if (ctx.is(QUESTION))
					{
						advance(ctx);
						while (!ctx.eof())
						{
							returns.push(parse_expr(scope));
							if (!consume(ctx, COMMA))
							{
								break;
							}
						}
					}
					else
					{
						node.return_desc.set(parse_expr(scope));
					}
				default:
					advance(ctx);
			}
		}
		else
		{
			advance(ctx);
		}
	}

	advance(ctx);

	node.ensures = alloc::clone_slice(ctx.allocator, ensures.array_view());
	node.requires = alloc::clone_slice(ctx.allocator, requires.array_view());
	node.params = alloc::clone_slice(ctx.allocator, params.array_view());
	node.returns = alloc::clone_slice(ctx.allocator, returns.array_view());

	return (Node*)node;
}

<*
 import_decl ::= import import_item (',' import_item)* ';'
 import_item ::= path_expr attributes?
 @require scope.ctx.current.kind == IMPORT
*>
fn Node* parse_import_decl(ContextScope scope) => @pool()
{
	ParseContext* ctx = scope.ctx;
	Range start = ctx.current.range;
	advance(ctx);
	ImportDecl* node = ctx.ast.alloc_node(ImportDecl, start);
	defer node.range.end = ctx.peek(-1).range.end;
	List{Node*} temp_paths;
	temp_paths.init(tmem, 4);
	List{Node*} temp_attrs;
	temp_attrs.init(tmem, 4);

	while (!ctx.eof() && !ctx.is(EOS) && !is_token_start_of_decl(ctx.current.kind))
	{
		if (!ctx.is(IDENT))
		{
			node.flags.has_error = true;
			break;
		}

		Node* path_node = parse_path_expr(scope);
		temp_paths.push(path_node);

		if (path_node.kind == ERROR)
		{
			node.flags.has_error = true;
		}

		List{Node*} item_attrs;
		item_attrs.init(tmem, 2);
		parse_attributes_into(scope, path_node, &item_attrs);
		if (path_node && path_node.kind == PATH_EXPR)
		{
			path_node.as(PathExpr).attributes = alloc::clone_slice(ctx.allocator, item_attrs.array_view());
		}

		if (!consume(ctx, COMMA)) break;
		if (ctx.is(EOS))
		{
			diagnostics::error(ctx.context, ctx.current.range, "Expected another path after ','");
			node.flags.has_error = true;
			break;
		}
	}

	parse_attributes_into(scope, (Node*)node, &temp_attrs);

	node.paths = alloc::clone_slice(ctx.allocator, temp_paths.array_view());
	node.attributes = alloc::clone_slice(ctx.allocator, temp_attrs.array_view());

	(void)consume(ctx, EOS);

	return (Node*)node;
}

<*
 alias_type_decl ::= 'alias' TYPE_IDENT generic_decl? attributes? '=' type_expr ';'
 module_alias_decl ::= 'alias' IDENT attributes? '=' 'module' module_path ';'
 alias_decl ::= 'alias' alias_name generic_decl? attributes? '=' alias_source ';'
 alias_source   ::= (path? IDENTIFIER | path? CONST_IDENT | path? AT_IDENT) generic_parameters?
 @require scope.ctx.current.kind == ALIAS
*>
fn Node* parse_alias_decl(ContextScope scope)
{
	ParseContext* ctx = scope.ctx;
	Range start = ctx.current.range;
	advance(ctx);
	AliasDecl* node = ctx.ast.alloc_node(AliasDecl, start);
	defer node.range.end = ctx.peek(-1).range.end;

	Token t = ctx.current;
	switch (t.kind)
	{
		case IDENT:
		case TYPE_IDENT:
		case CONST_IDENT:
		case AT_IDENT:
			node.name.set(ctx.ident(t));
			node.name_kind = t.kind;
			advance(ctx);
			break;
		default:
			diagnostics::error(ctx.context, ctx.current.range, "Expected alias name");
			node.flags.has_error = true;
			synchronize(ctx, STATEMENT);
			break;
	}

	parse_decl_tail(scope, node);

	if (!consume(ctx, EQ))
	{
		diagnostics::error(ctx.context, ctx.missing_token_range(), "Expected '=' in alias declaration");
		node.flags.has_error = true;
		synchronize(ctx, STATEMENT);
	}

	if (ctx.is(MODULE))
	{
		node.alias_kind = MODULE_ALIAS;
		// c3c keeps a module alias to its module section, whatever the section's visibility.
		node.visibility = LOCAL;
		advance(ctx);
		node.target.set(parse_path_expr(scope));
	}
	else if (node.name_kind == TYPE_IDENT)
	{
		node.alias_kind = TYPE_ALIAS;
		node.target.set(parse_alias_type_target(scope));
	}
	else
	{
		node.alias_kind = IDENT_ALIAS;
		node.target.set(parse_expr(scope));
	}

	node.attributes = array::concat(ctx.allocator, node.attributes, parse_attributes(scope, node));

	(void)expect(ctx, node, EOS);

	return node;
}

<*
 typedef_decl ::= 'typedef' TYPE_IDENT interface_list? generic_decl? attributes? '=' 'inline'? type_expr attributes? ';'
 @require scope.ctx.current.kind == TYPEDEF
*>
fn Node* parse_typedef_decl(ContextScope scope)
{
	ParseContext* ctx = scope.ctx;
	ParseFlags flags = scope.flags;
	Range start = ctx.current.range;
	advance(ctx);
	TypedefDecl* node = ctx.ast.alloc_node(TypedefDecl, start);
	defer node.range.end = ctx.peek(-1).range.end;

	Token name = ctx.current;
	if (name.kind != TYPE_IDENT)
	{
		if (name.kind == IDENT)
		{
			diagnostics::error(ctx.context, ctx.current.range, "Names of types must start with an uppercase letter.");
		}
		else
		{
			diagnostics::error(ctx.context, ctx.current.range, "'typedef' should be followed by the name of the type.");
		}
		node.flags.has_error = true;
		if (!ctx.is(LESS) && !ctx.is(LPAREN) && !ctx.is(EQ))
		{
			advance(ctx);
		}
	}
	else
	{
		node.name.set(ctx.ident(name));
		advance(ctx);
	}

	if (ctx.is(LPAREN))
	{
		node.interfaces = parse_interface_type_list(scope);
	}
	parse_decl_tail(scope, node);

	if (!consume(ctx, EQ))
	{
		diagnostics::error(ctx.context, ctx.missing_token_range(), "Expected '='");
		node.flags.has_error = true;
		synchronize(ctx, STATEMENT);
	}
	else
	{
		if (consume(ctx, INLINE))
		{
			node.is_inline = true;
		}

		if (ctx.is(FN))
		{
			diagnostics::error(ctx.context, ctx.current.range, "Cannot define a new function type in typedef");
			node.flags.has_error = true;
			advance(ctx);
		}
		else
		{
			Node* base_type = parse_type_expr(scope);
			node.base_type.set(base_type);
			if (!base_type) node.flags.has_error = true;
		}

		node.attributes = array::concat(ctx.allocator, node.attributes, parse_attributes(scope, node));
	}

	expect(ctx, node, EOS);
	return node;
}

<*
 macro_decl ::= macro type_expr? (type_expr '.')? ident '(' parameter_list? ')' attributes?
 fn_body ::= ('=>' short_body) | compound_stmt
 @require scope.ctx.current.kind == MACRO
*>
fn Node* parse_macro_decl(ContextScope scope)
{
	ParseContext* ctx = scope.ctx;
	ParseFlags flags = scope.flags;
	Range start = ctx.current.range;

	advance(ctx);

	diagnostics::log_debug("parse_macro");

	MacroDecl* node = ctx.ast.alloc_node(MacroDecl, start);
	defer node.range.end = ctx.peek(-1).range.end;

	if (is_type(ctx))
	{
		Node* first_type = parse_type_expr(scope);

		if (consume(ctx, DOT))
		{
			node.associated_type.set(first_type);
		}
		else
		{
			node.ret_type.set(first_type);

			if (is_type(ctx))
			{
				node.associated_type.set(parse_type_expr(scope));
				if (!consume(ctx, DOT))
				{
					diagnostics::error(ctx.context, ctx.missing_token_range(), "Expected '.' after associated type");
					node.flags.has_error = true;
				}
			}
		}
	}

	if (ctx.is(AT_IDENT) || ctx.is(IDENT))
	{
		node.name.set(ctx.ident(ctx.current));
		advance(ctx);
	}
	else
	{
		diagnostics::error(ctx.context, ctx.current.range, "Expected macro name identifier");
		node.flags.has_error = true;
	}

	parse_macro_params(scope, node);
	// C3 spec: First parameter of a macro method implicitly has the associated type if omitted
	if (try assoc = node.associated_type.get())
	{
		if (node.params.len > 0)
		{
			apply_implicit_self_type(ctx, node.params[0], assoc);
		}
	}

	parse_decl_tail(scope, node);

	if (ctx.is(LBRACE))
	{
		if (flags.is_extern)
		{
			diagnostics::error(ctx.context, ctx.current.range, "Extern macros cannot have a structural block body");
			node.flags.has_error = true;
			return (Node*)node;
		}
		node.body.set(parse_compound_stmt(scope));
	}
	else if (consume(ctx, IMPLIES))
	{
		if (flags.is_extern)
		{
			diagnostics::error(ctx.context, ctx.current.range, "Extern macros cannot have an expression body");
			node.flags.has_error = true;
			return (Node*)node;
		}

		node.body.set(parse_short_body(scope, true));
	}
	else
	{
		(void)expect(ctx, node, EOS);
	}

	return node;
}

<*
 parameter_decl ::= parameter (("=" "...") | ("=" expression))?
 parameter      ::= type_expr ("..."? IDENTIFIER attributes?
					| "..."? CT_IDENT
					| (HASH_IDENT | "&" IDENTIFIER) attributes?
					| attributes?)
					| "..."
					| HASH_IDENT attributes?
					| "&" IDENTIFIER attributes?
					| IDENTIFIER "..."? attributes?
					| CT_IDENT
					| CT_IDENT "..."
*>
fn Node* parse_param_decl(ContextScope scope, ParamParseFlags flags = {})
{
	ParseContext* ctx = scope.ctx;
	Range start = ctx.current.range;

	VarDecl* node = ctx.ast.alloc_node(VarDecl, start);
	defer node.range.end = ctx.peek(-1).range.end;

	if (consume(ctx, ELLIPSIS))
	{
		node.var_kind = VAR_PARAM;
		node.var_flags.is_variadic = true;
		return node;
	}

	List{Node*} attributes;
	attributes.init(tmem, 4);
	parse_attributes_into(scope, (Node*)node, &attributes);

	bool is_inline               = consume(ctx, INLINE);
	bool is_ref                  = consume(ctx, AMP);
	Node* parsed_type            = null;
	bool has_ellipsis_after_type = false;

	if (!is_ref && check_if_typed_parameter(ctx))
	{
		parsed_type = parse_type_expr(scope);
		if (parsed_type && parsed_type.kind == ERROR)
		{
			node.flags.has_error = true;
		}
		if (consume(ctx, ELLIPSIS))
		{
			has_ellipsis_after_type = true;
			node.var_flags.is_variadic = true;
		}
		if (consume(ctx, AMP))
		{
			is_ref = true;
		}
		parse_attributes_into(scope, (Node*)node, &attributes);
	}

	node.type.set(parsed_type);

	Token t = ctx.current;
	switch (t.kind)
	{
		case CT_CONST_IDENT:
		case CT_IDENT:
			node.name.set(ctx.ident(t));
			node.var_kind = VAR_PARAM_CT;
			advance(ctx);
			if (consume(ctx, ELLIPSIS))
			{
				diagnostics::error(ctx.context, ctx.current.range, "Untyped constant vaargs are not supported.");
				node.flags.has_error = true;
			}
			break;
		case IDENT:
			node.name.set(ctx.ident(t));
			node.var_kind = VAR_PARAM;
			node.var_flags.is_ref = is_ref;
			node.var_flags.is_self_by_ref = is_ref;
			advance(ctx);

			if (consume(ctx, ELLIPSIS))
			{
				if (has_ellipsis_after_type || parsed_type)
				{
					diagnostics::error(ctx.context, ctx.current.range, "Invalid variadic usage.");
					node.flags.has_error = true;
				}
				node.var_flags.is_variadic = true;
				node.type.set(alloc_any_type_expr(ctx));
			}
			break;
		case HASH_IDENT:
		case HASH_TYPE_IDENT:
		case HASH_CONST_IDENT:
			node.name.set(ctx.ident(t));
			node.var_kind = VAR_PARAM_EXPR;
			advance(ctx);
			break;
		case CT_TYPE_IDENT:
			node.name.set(ctx.ident(t));
			node.var_kind = (parsed_type && parsed_type.kind != ERROR) ? VAR_PARAM : VAR_PARAM_CT_TYPE;
			advance(ctx);
			break;
		default:
			if (!parsed_type)
			{
				diagnostics::error(ctx.context, ctx.current.range, "Expected parameter name or type.");
				node.flags.has_error = true;
				skip_until(ctx, { COMMA, RPAREN });
			}
	}

	parse_attributes_into(scope, (Node*)node, &attributes);

	if (consume(ctx, EQ))
	{
		if (consume(ctx, ELLIPSIS))
		{
			node.var_flags.is_macro_optional_ellipsis = true;
		}
		else
		{
			node.init_expr.set(parse_expr(scope));
		}
		parse_attributes_into(scope, (Node*)node, &attributes);
	}

	node.attributes = alloc::clone_slice(ctx.allocator, attributes.array_view());

	return node;
}<*
 var_decl ::= ('var' | type_expr) decl_element (',' decl_element)* ';'
*>
fn Node* parse_var_decl(ContextScope scope, Node* type = null)
{
	ParseContext* ctx = scope.ctx;
	ParseFlags flags = scope.flags;
	Range start = (type != null) ? type.range : ctx.current.range;

	Node* contract;
	if (ctx.is(DOCS_START))
	{
		contract = parse_contract_decl(scope);

		if (consume(ctx, INLINE))
		{
			flags.is_inline = true;
		}
	}

	if (flags.is_local)
	{
		if (flags.is_extern)
		{
			diagnostics::error(ctx.context, ctx.current.range, "Local variable cannot be 'extern'");
		}
		if (flags.is_inline)
		{
			diagnostics::error(ctx.context, ctx.current.range, "Local variable cannot be 'inline'");
		}
	}

	Node* type_node = type;

	if (!type_node)
	{
		if (flags.is_var)
		{
			advance(ctx);
			flags.is_comptime = true;
		}
		else if (is_type_primitive(ctx.current.kind) || ctx.is(IDENT) || ctx.is(TYPE_IDENT))
		{
			type_node = parse_type_expr(scope.with_only_flags(flags), null);
			if (type_node && type_node.kind == ERROR)
			{
				type_node = null;
			}
		}
		else if (!flags.is_const)
		{
			diagnostics::error(ctx.context, ctx.current.range, "Expected type or 'var'");
		}
	}

	VarDecl* head_node;
	VarDecl* tail_node;

	while (true)
	{
		Token t = ctx.current;

		if (t.kind != IDENT && t.kind != CONST_IDENT && t.kind != CT_IDENT && t.kind != CT_TYPE_IDENT)
		{
			diagnostics::error(ctx.context, ctx.current.range, "Expected variable name");
			skip_until(ctx, { COMMA, EOS });
			if (!consume(ctx, COMMA)) break;
			continue;
		}

		Ident* name = ctx.ident(t);
		diagnostics::log_debug("var name: %s", t.value);
		advance(ctx);

		Range var_start = (head_node == null) ? start : t.range;
		VarDecl* var_node    = ctx.ast.alloc_node(VarDecl, var_start);
		var_node.name.set(name);
		if (flags.is_local)
		{
			var_node.attributes = parse_attributes(scope, var_node);
		}
		else
		{
			parse_decl_tail(scope, var_node);
		}

		if (consume(ctx, EQ))
		{
			if (head_node != null)
			{
				diagnostics::error(ctx.context, ctx.current.range, "Initializers not allowed in multi-decl");
			}
			if (flags.is_extern)
			{
				diagnostics::error(ctx.context, ctx.current.range, "Extern cannot have initializer");
			}

			var_node.init_expr.set(parse_value_expr(scope));
		}
		else if (flags.is_const && !flags.is_extern)
		{
			diagnostics::error(ctx.context, ctx.current.range, "Constants must be initialized");
			var_node.flags.has_error = true;
		}

		var_node.type.set(type_node);
		var_node.next = null;

		var_node.var_flags.is_extern = flags.is_extern;
		var_node.var_flags.is_const = flags.is_const;
		var_node.var_flags.is_inline = flags.is_inline;
		var_node.var_flags.is_local = flags.is_local;
		var_node.var_flags.is_thread_local = flags.is_thread_local;
		var_node.var_flags.is_static = flags.is_static;

		if (flags.is_local)
		{
			var_node.var_kind = VAR_LOCAL;
		}
		else if (flags.is_struct)
		{
			var_node.var_kind = VAR_FIELD;
		}
		else
		{
			var_node.var_kind = VAR_GLOBAL;
		}

		if (head_node == null)
		{
			head_node = var_node;
			if (contract)
			{
				head_node.contract.set(contract);
			}
		}
		else
		{
			tail_node.next = var_node;
		}
		tail_node = var_node;

		tail_node.range.end = ctx.peek(-1).range.end;

		if (flags.is_expr) break;
		if (!consume(ctx, COMMA)) break;
	}

	if (!flags.skip_eos)
	{
		if (head_node)
		{
			expect(ctx, head_node, EOS);
		}
		else
		{
			consume(ctx, EOS);
		}
	}

	if (!head_node) return ctx.ast.error({ start.start, ctx.peek(-1).range.end });
	return (Node*)head_node;
}

fn sz callable_param_count(Node* node) @local
{
	switch (node.kind)
	{
		case FN_DECL: return node.as(FnDecl).params.len;
		case MACRO_DECL: return node.as(MacroDecl).params.len;
		default: return -1;
	}
}

fn Node* make_overload(ParseContext* ctx, Token t)
{
	OverloadExpr* expr = ctx.ast.alloc_node(OverloadExpr, t.range);
	expr.overload_kind = core::get_overload_kind(t.kind);
	advance(ctx);
	return expr;
}

<*
 attributes ::= attribute attribute*
  attribute  ::= (AT_IDENT | path? AT_TYPE_IDENT) ("(" expression_list? ")")?
*>
fn NodeArray parse_attributes(ContextScope scope, Node* parent_node, AttributeParseFlags flags = {}) => @pool()
{
	ParseContext* ctx = scope.ctx;
	List{Node*} nodes;
	nodes.init(tmem, 4);

	while (ctx.is(AT_IDENT) || ctx.is(AT_TYPE_IDENT))
	{
		Token t = ctx.current;
		advance(ctx);

		AttributeDecl* attr_node = ctx.ast.alloc_node(AttributeDecl, t.range);
		defer attr_node.range.end = ctx.peek(-1).range.end;
		attr_node.name.set(ctx.ident(t));
		attr_node.attribute_kind = AttributeKind::lookup_field(str, t.value) ?? AttributeKind.NONE;

		if (parent_node)
		{
			if (attr_node.attribute_kind == AttributeKind.PRIVATE)
			{
				parent_node.visibility = Visibility.PRIVATE;
			}
			else if (attr_node.attribute_kind == AttributeKind.LOCAL)
			{
				parent_node.visibility = Visibility.LOCAL;
			}
			else if (attr_node.attribute_kind == AttributeKind.PUBLIC)
			{
				parent_node.visibility = Visibility.PUBLIC;
			}
		}

		if (consume(ctx, LPAREN))
		{
			List{Node*} exprs; exprs.init(tmem, 4);
			while (!ctx.is(RPAREN) && !ctx.eof())
			{
				Node* expr;
				bool next_is_rparen = ctx.peek(1).kind == RPAREN;

				switch (ctx.current.kind)
				{
					case PLUS:
					case MINUS:
					case ASTERISK:
					case DIV:
					case MOD:
					case BIT_NOT:
					case BIT_OR:
					case BIT_XOR:
					case LSHIFT:
					case RSHIFT:
					case EQEQ:
					case LESS:
					case BIT_AND_ASSIGN:
					case BIT_OR_ASSIGN:
					case BIT_XOR_ASSIGN:
					case PLUS_ASSIGN:
					case MINUS_ASSIGN:
					case MULT_ASSIGN:
					case DIV_ASSIGN:
					case MOD_ASSIGN:
					case RSHIFT_ASSIGN:
					case LSHIFT_ASSIGN:
						if (!next_is_rparen) nextcase
					default;
					expr = make_overload(ctx, ctx.current);
					OverloadExpr* ov_expr = expr.as(OverloadExpr);
					// `-` on a method with no operand besides `self` is unary minus.
					if (ov_expr.overload_kind == OV_MINUS && parent_node && callable_param_count(parent_node) == 1) ov_expr.overload_kind = OV_UNARY_MINUS;
					diagnostics::log_debug("parse_attributes - found op overload: %s", ov_expr.kind.description);
					break;
					case AMP:
						if (next_is_rparen)
						{
							expr = make_overload(ctx, ctx.current);
							break;
						}
						expr = (Node*)ctx.ast.alloc_node(OverloadExpr, t.range);
						OverloadExpr* ov_expr = expr.as(OverloadExpr);
						advance(ctx);
						(void)expect(ctx, expr, LBRACKET);
						expr.range.end = ctx.current.range.end;
						(void)expect(ctx, expr, RBRACKET);
						ov_expr.overload_kind = OV_ELEMENT_REF;
						break;
					case LBRACKET:
						expr = (Node*)ctx.ast.alloc_node(OverloadExpr, t.range);
						OverloadExpr* ov_expr = expr.as(OverloadExpr);
						advance(ctx);
						(void)expect(ctx, expr, RBRACKET);
						ov_expr.overload_kind = consume(ctx, EQ) ? OV_ELEMENT_SET : OV_ELEMENT_AT;
						expr.range.end = ctx.peek(-1).range.end;
						break;
					case NOT_EQUAL:
					case LESS_EQ:
					case GREATER:
					case GREATER_EQ:
						diagnostics::error(ctx.context, ctx.current.range, "use '<' and '==', other comparison operations will be derived from those");
						attr_node.flags.has_error = true;
						expr = ctx.ast.error(ctx.current.range);
						advance(ctx);
					case PLUSPLUS:
					case MINUSMINUS:
						diagnostics::error(ctx.context, ctx.current.range, "Increment and decrement operators '++' and '--' cannot be directly overloaded, use '+=' and '-=' instead");
						attr_node.flags.has_error = true;
						expr = ctx.ast.error(ctx.current.range);
						advance(ctx);
					case DOT:
						diagnostics::error(ctx.context, ctx.current.range, "Cannot overload '.'");
						attr_node.flags.has_error = true;
						expr = ctx.ast.error(ctx.current.range);
						advance(ctx);
					case IDENT:
						bool is_operator = attr_node.attribute_kind == OPERATOR || attr_node.attribute_kind == OPERATOR_R || attr_node.attribute_kind == OPERATOR_S;
						if (!is_operator || !next_is_rparen || ctx.current.value != "len") nextcase default;
						expr = make_overload(ctx, ctx.current);
						expr.as(OverloadExpr).overload_kind = OV_LEN;
					default:
						expr = parse_constant_expr(scope);
						break;
				}

				exprs.push(expr);
				if (!consume(ctx, COMMA)) break;
			}
			expect(ctx, attr_node, RPAREN);
			attr_node.exprs = alloc::clone_slice(ctx.allocator, exprs.array_view());
		}

		nodes.push(attr_node);

		if (flags.use_comma)
		{
			consume(ctx, COMMA);
		}
	}

	if (parent_node && nodes.len() > 0) parent_node.flags.has_attributes = true;

	return alloc::clone_slice(ctx.allocator, nodes.array_view());
}

<*
 ct_expand_decl ::= $expand '(' expr ')' attributes? ';'
 @require scope.ctx.current.kind == CT_EXPAND
*>
fn Node* parse_expand_decl(ContextScope scope)
{
	ParseContext* ctx = scope.ctx;
	Range start = ctx.current.range;
	advance(ctx);
	CtExpandDecl* node = ctx.ast.alloc_node(CtExpandDecl, start);
	defer node.range.end = ctx.peek(-1).range.end;
	if (!consume(ctx, LPAREN))
	{
		node.flags.has_error = true;
		diagnostics::error(ctx.context, ctx.missing_token_range(), "Expected '('");

		skip_until(ctx, { RPAREN, EOS });
	}

	node.expr = parse_constant_expr(scope);

	expect(ctx, (Node*)node, RPAREN);

	parse_decl_tail(scope, node);

	expect(ctx, (Node*)node, EOS);

	return node;
}

<*
 struct_decl ::= "struct | union" TYPE_IDENT ("(" type ("," type)* ")")? attributes? "{" struct_body "}"
 @require (scope.ctx.current.kind == STRUCT || scope.ctx.current.kind == UNION)
*>
fn Node* parse_struct_union_decl(ContextScope scope, bool is_sub = false) => @pool()
{
	ParseContext* ctx = scope.ctx;
	ParseFlags flags = scope.flags;

	Range start  = ctx.current.range;
	bool is_struct = ctx.is(STRUCT);
	advance(ctx);
	StructDecl* node = ctx.ast.alloc_node(StructDecl, start);
	defer node.range.end = ctx.peek(-1).range.end;
	node.is_union = !is_struct;

	if (!is_sub)
	{
		if (ctx.is(TYPE_IDENT))
		{
			node.name.set(ctx.ident(ctx.current));
			advance(ctx);
		}
		else
		{
			diagnostics::error(ctx.context, ctx.current.range, "Structs must have a 'Type' identifier");
			node.flags.has_error = true;
		}
	}
	else if (ctx.is(IDENT))
	{
		node.name.set(ctx.ident(ctx.current));
		advance(ctx);
	}

	if (ctx.is(LPAREN))
	{
		node.interfaces = parse_interface_type_list(scope);
	}
	parse_decl_tail(scope, node);

	if (!consume(ctx, LBRACE))
	{
		diagnostics::error(ctx.context, ctx.missing_token_range(), "Expected '{' to start struct body");
		node.flags.has_error = true;
		return (Node*)node;
	}

	List{Node*} fields;
	fields.tinit();


	while (!ctx.is(RBRACE) && !ctx.eof())
	{
		if (consume(ctx, EOS)) continue;

		int start_pos = ctx.pos;
		Node* member_contract = null;
		if (ctx.is(DOCS_START))
		{
			member_contract = parse_contract_decl(scope);
		}

		Location member_start = ctx.current.range.start;
		ParseFlags struct_flags;
		struct_flags.is_struct = true;
		struct_flags.is_inline = consume(ctx, INLINE);

		if (ctx.is(STRUCT) || ctx.is(UNION) || ctx.is(BITSTRUCT))
		{
			Node* sub_decl;

			if (ctx.is(BITSTRUCT))
			{
				sub_decl = parse_bitstruct_decl(scope, true);
			}
			else
			{
				sub_decl = parse_struct_union_decl(scope, true);
			}

			if (sub_decl && sub_decl.kind != ERROR)
			{
				starting_at(sub_decl, member_start);
				if (member_contract)
				{
					sub_decl.as(StructDecl).contract.set(member_contract);
				}
				fields.push(sub_decl);
			}
		}
		else
		{
			Node* field = starting_at(parse_var_decl(scope.with_only_flags(struct_flags), null), member_start);
			if (field)
			{
				if (member_contract && field.kind == VAR_DECL)
				{
					field.as(VarDecl).contract.set(member_contract);
				}
				fields.push(field);
			}
		}

		if (ctx.pos == start_pos)
		{
			diagnostics::error(ctx.context, ctx.current.range, "Unexpected token in struct body");
			error_node(ctx, (Node*)node);
			skip_until(ctx, { EOS, RBRACE });
			if (ctx.pos == start_pos)
			{
				advance(ctx);
			}
			else
			{
				consume(ctx, EOS);
			}
		}
	}

	if (!consume(ctx, RBRACE))
	{
		diagnostics::error(ctx.context, ctx.missing_token_range(), "Expected '}' to terminate struct");
		node.flags.has_error = true;
	}

	node.fields = alloc::clone_slice(ctx.allocator, fields.array_view());
	return (Node*)node;
}

<*
 bitstruct_decl ::= "bitstruct" TYPE_IDENT ("(" type ("," type)* ")")? ":" type attributes? "{" bitstruct_body "}"
 @require scope.ctx.current.kind == BITSTRUCT
*>
fn Node* parse_bitstruct_decl(ContextScope scope, bool is_nested = false) => @pool()
{
	ParseContext* ctx = scope.ctx;
	StructDecl* node = ctx.ast.alloc_node(StructDecl, ctx.current.range);
	node.is_bitstruct = true;
	advance(ctx);
	defer node.range.end = ctx.peek(-1).range.end;

	if (!is_nested || ctx.is(IDENT) || ctx.is(TYPE_IDENT))
	{
		if (ctx.is(IDENT) || ctx.is(TYPE_IDENT))
		{
			node.name.set(ctx.ident(ctx.current));
			advance(ctx);
		}
		else
		{
			diagnostics::error(ctx.context, ctx.current.range, "Bitstructs must have a name");
			node.flags.has_error = true;
		}
	}

	if (ctx.is(LPAREN))
	{
		node.interfaces = parse_interface_type_list(scope.with_only_flags(
		{
			.no_generics
		}
		));
	}

	if (consume(ctx, COLON))
	{
		node.type.set(parse_type_expr(scope.with_only_flags(
		{
			.no_generics
		}
		), null));
	}
	parse_decl_tail(scope, node);

	if (!consume(ctx, LBRACE))
	{
		diagnostics::error(ctx.context, ctx.missing_token_range(), "Expected '{'");
		node.flags.has_error = true;
		return (Node*)node;
	}

	List{Node*} fields;
	fields.tinit();

	while (!ctx.is(RBRACE) && !ctx.eof())
	{
		if (!ctx.is(DOCS_START) && !is_type_primitive(ctx.current.kind) && !ctx.is(IDENT) && !ctx.is(TYPE_IDENT))
		{
			diagnostics::error(ctx.context, ctx.current.range, "Unexpected token in bitstruct");
			skip_until(ctx, { EOS, RBRACE });
			if (consume(ctx, EOS)) continue;
			break;
		}

		VarDecl* field_node = ctx.ast.alloc_node(VarDecl, ctx.current.range);
		defer field_node.range.end = ctx.peek(-1).range.end;
		field_node.var_kind = VAR_BITFIELD;

		if (ctx.is(DOCS_START)) field_node.contract.set(parse_contract_decl(scope));

		field_node.type.set(parse_type_expr(scope));

		if (ctx.is(IDENT))
		{
			field_node.name.set(ctx.ident(ctx.current));
			advance(ctx);
		}
		else
		{
			diagnostics::error(ctx.context, ctx.current.range, "Expected field name");
			field_node.flags.has_error = true;
		}

		if (consume(ctx, COLON))
		{
			field_node.init_expr.set(parse_constant_expr(scope));
			if (consume(ctx, DOTDOT))
			{
				field_node.bit_end.set(parse_constant_expr(scope));
			}
		}
		field_node.attributes = parse_attributes(scope, field_node);

		if (!consume(ctx, EOS))
		{
			diagnostics::error(ctx.context, ctx.missing_token_range(), "Expected ';'");
			skip_until(ctx, { EOS, RBRACE });
			consume(ctx, EOS);
		}

		fields.push((Node*)field_node);
	}

	if (!consume(ctx, RBRACE))
	{
		diagnostics::error(ctx.context, ctx.missing_token_range(), "Expected '}'");
		node.flags.has_error = true;
	}

	node.fields = alloc::clone_slice(ctx.allocator, fields.array_view());

	return (Node*)node;
}

<*
 One fault of a faultdef, with its doc contract and attributes, or null when no name follows.
*>
fn Node* parse_fault(ContextScope scope)
{
	ParseContext* ctx = scope.ctx;
	Node* contract = ctx.is(DOCS_START) ? parse_contract_decl(scope) : null;
	if (!ctx.is(CONST_IDENT)) return null;
	FaultDecl* fault_node = ctx.ast.alloc_node(FaultDecl, ctx.current.range);
	fault_node.name.set(ctx.ident(ctx.current));
	fault_node.contract.set(contract);
	advance(ctx);
	parse_decl_tail(scope, fault_node);
	fault_node.range.end = ctx.peek(-1).range.end;
	return (Node*)fault_node;
}

<*
 faultdef_decl ::= (FAULTDEF CONST_IDENT (',' CONST_IDENT)* ','? ';')
                 | (FAULTDEF '{' CONST_IDENT (',' CONST_IDENT)* ','? '}')
 @require scope.ctx.current.kind == FAULTDEF
*>
fn Node* parse_faultdef_decl(ContextScope scope) => @pool()
{
	ParseContext* ctx = scope.ctx;
	Range start = ctx.current.range;
	advance(ctx);

	FaultdefDecl* node = ctx.ast.alloc_node(FaultdefDecl, start);
	defer node.range.end = ctx.peek(-1).range.end;

	List{Node*} faults;
	faults.tinit();

	// A fault block takes no name; c3c reads it as a fault name.
	if ((ctx.is(TYPE_IDENT) || ctx.is(IDENT)) && ctx.peek(1).kind == LBRACE)
	{
		diagnostics::error(ctx.context, ctx.current.range, "Names of faults must be all uppercase.");
		advance(ctx);
	}

	// 1. Block syntax: { FAULT_A, FAULT_B }
	if (consume(ctx, LBRACE))
	{
		while (!ctx.eof() && !ctx.is(RBRACE))
		{
			Node* fault_node = parse_fault(scope);
			if (!fault_node)
			{
				diagnostics::error(ctx.context, ctx.current.range, "Expected constant identifier for fault");
				error_node(ctx, (Node*)node);
				skip_until(ctx, { COMMA, RBRACE, EOS });
				if (consume(ctx, COMMA)) continue;
				break;
			}
			faults.push(fault_node);
			if (!consume(ctx, COMMA))
			{
				if (!ctx.is(RBRACE))
				{
					diagnostics::error(ctx.context, ctx.missing_token_range(), "Expected ',' or '}' in fault list");
					error_node(ctx, (Node*)node);
					skip_until(ctx, { COMMA, RBRACE, EOS });
					if (consume(ctx, COMMA)) continue;
					break;
				}
			}
		}

		expect(ctx, (Node*)node, RBRACE);
		if (ctx.is(EOS))
		{
			diagnostics::error(ctx.context, ctx.current.range, "';' wasn't expected here, try removing it.");
			advance(ctx);
		}

		node.faults = alloc::clone_slice(ctx.allocator, faults.array_view());
		return (Node*)node;
	}

	// 2. Inline syntax: FAULT_A, FAULT_B;
	while (!ctx.eof() && !ctx.is(EOS))
	{
		Node* fault_node = parse_fault(scope);
		if (!fault_node)
		{
			diagnostics::error(ctx.context, ctx.current.range, "Expected constant identifier for fault");
			error_node(ctx, (Node*)node);
			skip_until(ctx, { COMMA, EOS });
			if (consume(ctx, COMMA)) continue;
			break;
		}
		faults.push(fault_node);

		if (!consume(ctx, COMMA)) break;
	}

	if (!consume(ctx, EOS))
	{
		diagnostics::error(ctx.context, ctx.missing_token_range(), "Expected ';' to terminate fault declaration");
		error_node(ctx, (Node*)node);
	}

	node.faults = alloc::clone_slice(ctx.allocator, faults.array_view());

	return (Node*)node;
}

<*
 interface_decl ::= 'interface' TYPE_IDENT (':' TYPE_IDENT (',' TYPE_IDENT)*)? generic_decl? attributes? interface_body
 @require scope.ctx.current.kind == INTERFACE
*>
fn Node* parse_interface_decl(ContextScope scope) => @pool()
{
	ParseContext* ctx = scope.ctx;
	Range start = ctx.current.range;
	advance(ctx);
	InterfaceDecl* node = ctx.ast.alloc_node(InterfaceDecl, start);
	defer node.range.end = ctx.peek(-1).range.end;

	if (ctx.is(TYPE_IDENT))
	{
		node.name.set(ctx.ident(ctx.current));
		advance(ctx);
	}
	else
	{
		diagnostics::error(ctx.context, ctx.current.range, "Interfaces must have a 'Type' identifier");
		node.flags.has_error = true;
	}

	List{Node*} list;
	list.tinit();

	if (consume(ctx, COLON))
	{
		while (true)
		{
			list.push(parse_type_expr(scope.with_only_flags(
			{
				.no_generics
			}
			), null));
			if (!consume(ctx, COMMA)) break;
		}
	}

	node.interfaces = alloc::clone_slice(ctx.allocator, list.array_view());
	parse_decl_tail(scope, node);

	if (!consume(ctx, LBRACE))
	{
		diagnostics::error(ctx.context, ctx.missing_token_range(), "Expected '{' to start interface body");
		node.flags.has_error = true;
		return (Node*)node;
	}

	List{Node*} methods;
	methods.tinit();

	while (!ctx.eof() && !ctx.is(RBRACE))
	{
		if (!ctx.is(DOCS_START) && !ctx.is(FN))
		{
			diagnostics::error(ctx.context, ctx.current.range, "Unexpected token in interface body");
			skip_until(ctx, { FN, RBRACE });
			if (!ctx.is(FN) && !ctx.is(DOCS_START)) break;
		}

		Node* contract;
		if (ctx.is(DOCS_START))
		{
			contract = parse_contract_decl(scope);
		}
		if (!ctx.is(FN)) continue;
		Node* func_node = parse_fn_decl(scope.with_only_flags(
		{
			.is_interface
		}
		));
		if (func_node && func_node.kind != ERROR)
		{
			FnDecl* func = func_node.as(FnDecl);
			if (contract) func.contract.set(contract);
			methods.push(func_node);
		}
	}

	node.methods = alloc::clone_slice(ctx.allocator, methods.array_view());

	if (!consume(ctx, RBRACE))
	{
		diagnostics::error(ctx.context, ctx.missing_token_range(), "Expected '}' to terminate interface");
		node.flags.has_error = true;
	}

	return (Node*)node;
}

<*
 attrdef_decl ::= "attrdef" AT_IDENT ("(" parameter_list? ")")? ("=" attribute_list)? ";"
 @require scope.ctx.current.kind == ATTRDEF
*>
fn Node* parse_attrdef_decl(ContextScope scope) => @pool()
{
	ParseContext* ctx = scope.ctx;
	Range start = ctx.current.range;
	advance(ctx);
	AttrdefDecl* node = ctx.ast.alloc_node(AttrdefDecl, start);
	defer node.range.end = ctx.peek(-1).range.end;

	if (ctx.is(AT_TYPE_IDENT))
	{
		node.name.set(ctx.ident(ctx.current));
		advance(ctx);
	}
	else
	{
		diagnostics::error(ctx.context, ctx.current.range, "Attrdef must have a '@Type' identifier");
		node.flags.has_error = true;
		skip_until(ctx, { LPAREN, EQ, EOS });
	}

	if (ctx.is(LPAREN))
	{
		node.params = parse_parameter_list(scope);
	}

	parse_decl_tail(scope, node);

	if (consume(ctx, EQ))
	{
		node.defined_attributes = parse_attributes(scope, (Node*)node, { .use_comma });
	}

	if (!consume(ctx, EOS))
	{
		diagnostics::error(ctx.context, ctx.missing_token_range(), "Expected ';' to terminate attrdef declaration");
		node.flags.has_error = true;
		skip_until(ctx, { EOS });
		consume(ctx, EOS);
	}

	return (Node*)node;
}

<*
 enum_decl ::= "enum" TYPE_IDENT ("(" type ("," type)* ")")? (":" type? enum_param_list?)? attributes? "{" enum_body "}"

	constdef_decl ::= "constdef" TYPE_IDENT ("(" type ("," type)* ")")? (":" "inline"? type)? attributes? "{" constdef_body "}"
	@require scope.ctx.current.kind == ENUM || scope.ctx.current.kind == CONSTDEF
*>
fn Node* parse_enum_constdef_decl(ContextScope scope) => @pool()
{
	ParseContext* ctx = scope.ctx;
	ParseFlags flags = scope.flags;
	Range start = ctx.current.range;
	bool is_constdef = ctx.is(CONSTDEF);

	advance(ctx);

	EnumDecl* node = ctx.ast.alloc_node(EnumDecl, start);
	defer node.range.end = ctx.peek(-1).range.end;
	node.is_constdef = is_constdef;

	if (ctx.is(TYPE_IDENT))
	{
		node.name.set(ctx.ident(ctx.current));
		advance(ctx);
	}
	else
	{
		diagnostics::error(ctx.context, ctx.current.range, "constdef & enum must have a 'Type' identifier");
		node.flags.has_error = true;
		skip_until(ctx, { LPAREN, EQ, LBRACE, EOS });
	}

	if (ctx.is(LPAREN))
	{
		node.interfaces = parse_interface_type_list(scope);
	}

	if (consume(ctx, COLON))
	{
		node.is_inline_backing = consume(ctx, INLINE);

		if (!ctx.is(LPAREN))
		{
			node.backing_type.set(parse_type_expr(scope.with_only_flags(
			{
				.no_generics
			}
			), null));
		}

		if (consume(ctx, LPAREN))
		{
			List{Node*} assoc;
			assoc.init(tmem, 4);
			while (!ctx.is(RPAREN) && !ctx.eof())
			{
				VarDecl* param = ctx.ast.alloc_node(VarDecl, ctx.current.range);

				param.type.set(parse_type_expr(scope));
				if (is_non_type_ident(ctx.current.kind))
				{
					param.name.set(ctx.ident(ctx.current));
					advance(ctx);
				}
				if (ctx.is(AT_IDENT))
				{
					parse_attributes(scope, param);
				}

				param.range.end = ctx.peek(-1).range.end;

				assoc.push((Node*)param);
				if (!consume(ctx, COMMA)) break;
			}

			if (!consume(ctx, RPAREN))
			{
				diagnostics::error(ctx.context, ctx.missing_token_range(), "Expected ')' in parameter list");
			}

			node.assoc_params = alloc::clone_slice(ctx.allocator, assoc.array_view());
		}
	}

	parse_decl_tail(scope, node);

	if (!consume(ctx, LBRACE))
	{
		diagnostics::error(ctx.context, ctx.missing_token_range(), "Expected '{'");
		node.flags.has_error = true;
		return (Node*)node;
	}

	List{Node*} variants;
	variants.init(tmem, 4);
	while (!ctx.is(RBRACE) && !ctx.eof())
	{
		if (!ctx.is(DOCS_START) && !ctx.is(CONST_IDENT))
		{
			diagnostics::error(ctx.context, ctx.current.range, "Expected enum variant or contract");
			skip_until(ctx, { COMMA, RBRACE });
			if (is_token_start_of_decl(ctx.current.kind)) break;
			consume(ctx, COMMA);
			continue;
		}

		Node* contract;
		if (ctx.is(DOCS_START))
		{
			contract = parse_contract_decl(scope);
		}

		VarDecl* variant = ctx.ast.alloc_node(VarDecl, ctx.current.range);
		variant.var_kind = VAR_GLOBAL;
		variant.contract.set(contract);
		variant.var_flags.is_const = true;
		variant.name.set(ctx.ident(ctx.current));
		advance(ctx);

		if (ctx.is(AT_IDENT) || ctx.is(AT_TYPE_IDENT))
		{
			variant.attributes = parse_attributes(scope, variant);
		}

		if (consume(ctx, EQ))
		{
			variant.init_expr.set(parse_expr(scope));
		}

		if (ctx.is(LBRACE))
		{
			variant.assoc_values.set(parse_expr(scope));
		}
		variant.range.end = ctx.peek(-1).range.end;

		variants.push(variant);

		if (!consume(ctx, COMMA)) break;
	}

	if (!consume(ctx, RBRACE))
	{
		diagnostics::error(ctx.context, ctx.missing_token_range(), "Expected '}'");
		node.flags.has_error = true;
	}

	node.variants = alloc::clone_slice(ctx.allocator, variants.array_view());

	return (Node*)node;
}

<*
 featdef_decl ::= '$featdef' CONST_IDENT ('=' expr | 'default' ('true' | 'false'))? ';'
 @require scope.ctx.current.kind == CT_FEATDEF
*>
fn Node* parse_featdef_decl(ContextScope scope)
{
	ParseContext* ctx = scope.ctx;
	FeatdefDecl* node = ctx.ast.alloc_node(FeatdefDecl, ctx.current.range);
	defer node.range.end = ctx.peek(-1).range.end;
	advance(ctx);
	if (!ctx.is(CONST_IDENT))
	{
		diagnostics::error(ctx.context, ctx.current.range, "Expected a feature name, like '$featdef MY_FEATURE;'.");
		node.flags.has_error = true;
		synchronize(ctx, DECLARATION);
		return node;
	}
	node.name.set(ctx.ident(ctx.current));
	advance(ctx);
	if (consume(ctx, EQ))
	{
		node.value.set(parse_expr(scope));
	}
	else if (consume(ctx, DEFAULT))
	{
		if (ctx.is(TRUE) || ctx.is(FALSE))
		{
			node.default_on = ctx.is(TRUE);
			advance(ctx);
		}
		else
		{
			diagnostics::error(ctx.context, ctx.current.range, "Expected 'true' or 'false' after 'default'.");
			node.flags.has_error = true;
		}
	}
	expect(ctx, node, EOS);
	return node;
}

<*
 decl_tail ::= generic_decl? attributes?
 Read after the name and signature of every global declaration.
*>
fn void parse_decl_tail(ContextScope scope, DeclHeader* decl)
{
	ParseContext* ctx = scope.ctx;
	if (ctx.is(LESS))
	{
		decl.generics.set(parse_generic_decl(scope));
		if (!can_be_generic(decl))
		{
			diagnostics::error(ctx.context, decl.name.get().range ?? decl.range, "This declaration cannot be generic.");
		}
	}
	decl.attributes = parse_attributes(scope, decl);
}

<*
 Methods, faults, module aliases and `$expand` take no generic parameters, as in c3c's `decl_inherits_module_generic`.
*>
fn bool can_be_generic(DeclHeader* decl) @local
{
	switch (decl.kind)
	{
		case FN_DECL: return !@ok(decl.as(FnDecl).associated_type.get());
		case MACRO_DECL: return !@ok(decl.as(MacroDecl).associated_type.get());
		case ALIAS_DECL: return decl.as(AliasDecl).alias_kind != MODULE_ALIAS;
		case FAULT_DECL:
		case CT_EXPAND_DECL: return false;
		default: return true;
	}
}

<*
 generic_decl ::= '<' (type_expr | ident_expr)* '>'
 @return "null if no generics are present"
 @require scope.ctx.current.kind == LESS
*>
fn Node* parse_generic_decl(ContextScope scope) => @pool()
{
	ParseContext* ctx = scope.ctx;
	Range start = ctx.current.range;
	advance(ctx);
	if (ctx.is(GREATER))
	{
		diagnostics::error(ctx.context, ctx.current.range, "At least one parameter is required");
		return ctx.ast.error(ctx.current.range);
	}

	GenericDecl* node = ctx.ast.alloc_node(GenericDecl, start);
	defer node.range.end = ctx.peek(-1).range.end;

	List{Node*} params;
	params.tinit();
	while (!ctx.eof())
	{
		if (!ctx.is(TYPE_IDENT) && !ctx.is(CONST_IDENT) && !ctx.is(IDENT))
		{
			diagnostics::error(ctx.context, ctx.current.range, "Expected type or constant identifier in generic list");
			node.flags.has_error = true;

			skip_until(ctx, { COMMA, GREATER });

			if (consume(ctx, COMMA)) continue;
			break;
		}

		params.push(parse_expr(scope, HIGHEST));

		if (!consume(ctx, COMMA))
		{
			if (!ctx.is(GREATER))
			{
				diagnostics::error(ctx.context, ctx.missing_token_range(), "Expected ',' or '>'");
				node.flags.has_error = true;
				skip_until(ctx, { GREATER });
			}
			break;
		}
	}

	if (!consume(ctx, GREATER))
	{
		diagnostics::error(ctx.context, ctx.missing_token_range(), "Expected '>' to close generic list");
		node.flags.has_error = true;
	}

	node.params = alloc::clone_slice(ctx.allocator, params.array_view());
	return (Node*)node;
}
