module analyzer::parser;

import analyzer::core;
import analyzer::lexer;

<*
 @require scope.ctx.current.kind == ASM
*>
fn Node* parse_asm_block_stmt(ContextScope scope)
{
	ParseContext* ctx = scope.ctx;
	ParseFlags flags = scope.flags;
	Range start = ctx.current.range;
	advance(ctx);
	diagnostics::log_debug("parse_macro");
	AsmBlockStmt* node = ctx.ast.alloc_node(AsmBlockStmt, start);
	parse_asm_attributes(ctx, true);

	if (consume(ctx, LPAREN))
	{
		node.is_string = true;
		parse_expr(scope);
		(void)expect(ctx, (Node*)node, RPAREN);
		parse_asm_attributes(ctx, false);
		(void)expect(ctx, (Node*)node, EOS);
	}
	else if (ctx.current.kind == LBRACE)
	{
		skip_until(ctx, { RBRACE, EOF });
		consume(ctx, RBRACE);
	}
	else
	{
		skip_until(ctx, { RBRACE, EOS, EOF });
		if (ctx.current.kind == RBRACE || ctx.current.kind == EOS)
		{
			advance(ctx);
		}
	}

	return node;
}

<*
 asm_attributes ::= ('@pure' | '@align')*
 Each appears at most once; before a block, '{' must follow them.
*>
fn void parse_asm_attributes(ParseContext* ctx, bool before_block) @local
{
	bool pure;
	bool aligned;
	while (ctx.is(AT_IDENT))
	{
		Token t = ctx.current;
		switch (AttributeKind::lookup_field(str, t.value) ?? AttributeKind.NONE)
		{
			case PURE:
				if (pure) diagnostics::error(ctx.context, t.range, "'@pure' should only appear once.");
				pure = true;
			case ALIGN:
				if (aligned) diagnostics::error(ctx.context, t.range, "'@align' should only appear once.");
				aligned = true;
			default:
				diagnostics::error(ctx.context, t.range, "Only '@pure' and '@align' attributes are allowed.");
		}
		advance(ctx);
		if (before_block && !ctx.is(AT_IDENT) && !ctx.is(LBRACE))
		{
			diagnostics::error(ctx.context, ctx.current.range, "Expected '{' after the attribute.");
		}
	}
}
