module lsp::analysis;

import analyzer::core;
import analyzer::cursor;
import lsp::core;
import lsp;

import analyzer::sema;
import std::collections::list;
import uri;

<*
 Retrieves the canonical identifier text for any AST node with robust fallbacks.
*>
fn String get_node_symbol_name(Node* node)
{
	if (!node) return "";
	String symbol_name = cursor::spelling(node, tmem);
	switch (true)
	{
		case symbol_name.len == 0 && node.kind == IDENT_EXPR:
			{
				IdentExpr* ident_expr = node.as(IdentExpr);
				return ident_expr.ident.text;
			}
		case symbol_name.len == 0 && node.kind == TYPE_EXPR:
			{
				return cursor::raw_type_identifier(node) ?? "";
			}
		case symbol_name.len == 0:
			return query::label_of(node).text ?? "";
		default:
			return symbol_name;
	}
}

fn SymbolKind to_symbol_kind(AnalyzerContext* context, Node* node)
{
	if (!node) return VARIABLE;
	switch (node.kind)
	{
		case MODULE_DECL: return MODULE;
		case FN_DECL:
			{
				FnDecl* fd = node.as(FnDecl);
				return @ok(fd.associated_type.get()) ? METHOD : FUNCTION;
			}
		case MACRO_DECL: return FUNCTION;
		case STRUCT_DECL: return STRUCT;
		case ENUM_DECL: return ENUM;
		case INTERFACE_DECL: return INTERFACE;
		case TYPEDEF_DECL: return CLASS;
		case ALIAS_DECL:
			switch (node.as(AliasDecl).alias_kind)
			{
				case TYPE_ALIAS: return CLASS;
				case MODULE_ALIAS: return MODULE;
				case IDENT_ALIAS:
					Node* named = query::aliased_declaration(context, node);
					return named.kind == ALIAS_DECL ? VARIABLE : to_symbol_kind(context, named);
			}
		case FAULT_DECL: return CONSTANT;
		case FAULTDEF_DECL: return CONSTANT;
		case ATTRDEF_DECL: return PROPERTY;
		case VAR_DECL:
			{
				VarDecl* vd = node.as(VarDecl);
				if (vd.var_flags.is_const) return CONSTANT;
				return vd.var_kind == VAR_FIELD ? FIELD : VARIABLE;
			}
		default:
			return VARIABLE;
	}
}

fn CompletionItemKind to_completion_kind(Node* node)
{
	if (!node) return VALUE;
	switch (node.kind)
	{
		case MODULE_DECL: return MODULE;
		case FN_DECL:
			{
				FnDecl* fd = node.as(FnDecl);
				return @ok(fd.associated_type.get()) ? METHOD : FUNCTION;
			}
		case MACRO_DECL: return FUNCTION;
		case STRUCT_DECL: return STRUCT;
		case ENUM_DECL: return ENUM;
		case INTERFACE_DECL: return INTERFACE;
		case TYPEDEF_DECL: return CLASS;
		case ALIAS_DECL: return node.as(AliasDecl).alias_kind == MODULE_ALIAS ? MODULE : CLASS;
		case FAULT_DECL: return CONSTANT;
		case FAULTDEF_DECL: return CONSTANT;
		case ATTRDEF_DECL: return KEYWORD;
		case VAR_DECL:
			{
				VarDecl* vd = node.as(VarDecl);
				if (vd.var_flags.is_const) return CONSTANT;
				return vd.var_kind == VAR_FIELD ? FIELD : VARIABLE;
			}
		default:
			return VALUE;
	}
}

fn Module*? find_module_by_identifier(LspWorkspace* ws, String current_module_name, String identifier)
{
	if (!ws.ctx) return NOT_FOUND~;

	if (try mod = ws.ctx.modules.get(identifier)) return mod;
	if (current_module_name.len > 0)
	{
		if (try mod = ws.ctx.modules.get(string::tformat("%s::%s", current_module_name, identifier))) return mod;
	}
	String suffix_path = string::tformat("::%s", identifier);

	ws.ctx.modules.@each(; mod_name, mod)
	{
		if (mod_name.ends_with(suffix_path)) return mod;
	};

	return NOT_FOUND~;
}

fn LspRange to_lsp_range(Range r)
{
	return {
		.start = {
			.line = r.start.line >= 0 ? (uint)r.start.line : 0,
			.character = r.start.column >= 0 ? (uint)r.start.column : 0
		},
		.end = {
			.line = r.end.line >= 0 ? (uint)r.end.line : (r.start.line >= 0 ? (uint)r.start.line : 0),
			.character = r.end.column >= 0 ? (uint)r.end.column : (r.start.column >= 0 ? (uint)r.start.column : 0)
		}
	};
}

fn Location to_location(LspPosition pos) => { (int)pos.line, (int)pos.character };

<*
 Declaration of the symbol at `pos` in the file `uri` names.
*>
fn Node*? decl_at(LspProject* project, Uri uri, LspPosition pos)
{
	SourceFile* sf = project.workspace.get_source_file_by_path(uri.path)!;
	return query::resolve_symbol_at(project.workspace.ctx, sf, to_location(pos));
}

<*
 Adds the symbol `name` when it contains `query_lower`, ignoring case; nothing for an empty name.
*>
fn void add_symbol(List{SymbolInformation}* out, String query_lower, String file_uri, String name, SymbolKind kind, Range range, String container) @local
{
	if (name.len == 0 || (query_lower.len > 0 && !name.to_lower_tcopy().contains(query_lower))) return;
	out.push({ .name = name, .kind = kind, .location = { .uri = file_uri, .range = to_lsp_range(range) }, .containerName = container });
}

<*
 @require context != null : "Alias kinds are resolved through the analyzer"
*>
fn void collect_file_symbols(
	AnalyzerContext* context,
	SourceFile* sf,
	String file_uri,
	String query_lower,
	sz max_symbols,
	List{SymbolInformation}* out_symbols
)
{
	if (!sf) return;

	foreach (stmt : sf.ast.statements)
	{
		if (max_symbols > 0 && out_symbols.len() >= max_symbols) break;
		if (!stmt || stmt.kind == ERROR) continue;

		if (stmt.kind == FAULTDEF_DECL)
		{
			FaultdefDecl* fd = stmt.as(FaultdefDecl);
			foreach (f : fd.faults)
			{
				if (max_symbols > 0 && out_symbols.len() >= max_symbols) break;
				if (!f || f.kind != FAULT_DECL) continue;
				add_symbol(out_symbols, query_lower, file_uri, f.as(FaultDecl).name.text(), CONSTANT, f.range, "");
			}
			continue;
		}

		String sname = "";
		String container = "";

		switch (stmt.kind)
		{
			case MODULE_DECL:
				{
					ModuleDecl* md = stmt.as(ModuleDecl);
					sname = md.path.get().as(PathExpr).path.text ?? "module";
				}
			case FN_DECL:
				{
					FnDecl* fd = stmt.as(FnDecl);
					sname = fd.name.text();
					if (try assoc_node = fd.associated_type.get())
					{
						container = cursor::raw_type_identifier(assoc_node) ?? "";
					}
				}
			case MACRO_DECL:
				{
					MacroDecl* md = stmt.as(MacroDecl);
					sname = md.name.text();
					if (try assoc_node = md.associated_type.get())
					{
						container = cursor::raw_type_identifier(assoc_node) ?? "";
					}
				}
			default:
				sname = cursor::spelling(stmt, tmem);
				break;
		}

		if (sname.len == 0) continue;
		add_symbol(out_symbols, query_lower, file_uri, sname, to_symbol_kind(context, stmt), stmt.range, container);

		switch (stmt.kind)
		{
			case STRUCT_DECL:
				{
					StructDecl* sd = stmt.as(StructDecl);
					foreach (f : sd.fields)
					{
						if (max_symbols > 0 && out_symbols.len() >= max_symbols) break;
						if (!f || f.kind != VAR_DECL) continue;
						add_symbol(out_symbols, query_lower, file_uri, f.as(VarDecl).name.text(), FIELD, f.range, sname);
					}
				}
			case ENUM_DECL:
				{
					EnumDecl* ed = stmt.as(EnumDecl);
					foreach (v : ed.variants)
					{
						if (max_symbols > 0 && out_symbols.len() >= max_symbols) break;
						if (!v || v.kind != VAR_DECL) continue;
						add_symbol(out_symbols, query_lower, file_uri, v.as(VarDecl).name.text(), ENUMMEMBER, v.range, sname);
					}
				}
			default:
				break;
		}
	}
}
<*
 Range in `content` of `text`, a view into it.

 @require text.ptr >= content.ptr && text.ptr + text.len <= content.ptr + content.len
*>
fn Range range_of(String content, String text)
{
	sz start = (sz)(text.ptr - content.ptr);
	return { core::location_at(content, start), core::location_at(content, start + text.len) };
}

<*
 Target of the call `info` describes, resolved through the last character of its callee name.
*>
fn CallTarget call_target_of(AnalyzerContext* context, SourceFile* sf, CallTargetInfo info)
{
	if (!info.is_valid || !info.callee_name.len) return {};
	Location end = range_of(sf.content, info.callee_name).end;
	return query::call_target_at(context, sf, { end.line, end.column - 1 });
}

<*
 `decl` as an item of a call or type hierarchy; a method's detail is the type it belongs to.
*>
fn HierarchyItem? hierarchy_item(AnalyzerContext* context, Node* decl)
{
	SourceFile* sf = source_file::file_of(context, decl)!;
	Ident* name = cursor::decl_name(decl)!;
	String detail;
	if (try receiver = query::receiver_type_expr(decl)) detail = cursor::raw_type_identifier(receiver) ?? "";
	return {
		.name = name.text,
		.kind = to_symbol_kind(context, decl),
		.detail = detail,
		.uri = uri::from_file_path(tmem, sf.path).to_raw_string(tmem),
		.range = to_lsp_range(decl.range),
		.selection_range = to_lsp_range(name.range),
	};
}

<*
 Declaration `item` stands for, found again from its position.
*>
fn Node*? hierarchy_decl(LspProject* project, HierarchyItem item)
{
	Uri u = uri::parse(tmem, item.uri)!;
	SourceFile* sf = project.workspace.get_source_file_by_path(u.path)!;
	return query::resolve_symbol_at(project.workspace.ctx, sf, to_location(item.selection_range.start));
}
