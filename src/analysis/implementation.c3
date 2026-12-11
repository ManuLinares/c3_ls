module lsp::analysis::implementation;
import analyzer, lsp, uri, std::collections::list;

<*
 Interfaces `decl` declares it implements or, for an interface, extends.
*>
fn NodeArray declared_interfaces(Node* decl) @local
{
	switch (decl.kind)
	{
		case STRUCT_DECL: return decl.as(StructDecl).interfaces;
		case ENUM_DECL: return decl.as(EnumDecl).interfaces;
		case TYPEDEF_DECL: return decl.as(TypedefDecl).interfaces;
		case INTERFACE_DECL: return decl.as(InterfaceDecl).interfaces;
		default: return {};
	}
}

<*
 Types implementing `iface`, directly or through the interfaces extending it.
*>
fn Node*[]? implementers(AnalyzerContext* context, Node* iface) @local
{
	List{Node*} interfaces;
	interfaces.tinit();
	interfaces.push(iface);
	List{Node*} types;
	types.tinit();
	for (sz i = 0; i < interfaces.len(); i++)
	{
		Node* parent = interfaces[i];
		String name = cursor::decl_name(parent)!.text;
		context.files.@each(; path, sf)
		{
			if (sf.mentions(name))
			{
				foreach (stmt : sf.ast.statements)
				{
					foreach (entry : declared_interfaces(stmt))
					{
						if (try entry_name = cursor::raw_type_identifier(entry) && try named = query::find_type_node_in_context(context, sf, entry_name, entry.range.start) && named == parent)
						{
							List{Node*}* into = stmt.kind == INTERFACE_DECL ? &interfaces : &types;
							if (!into.contains(stmt)) into.push(stmt);
						}
					}
				}
			}
		};
	}
	return types.array_view();
}

<*
 Method `name` declared on `type`, not one of its interfaces' methods, which
 looking it up on the type also finds.
*>
fn Node*? own_method(AnalyzerContext* context, Node* type, String name) @local
{
	SourceFile* sf = source_file::file_of(context, type)!;
	Node* method = query::find_method_in_type(context, cursor::decl_name(type)!.text, name, sf, type.range.start)!;
	return @ok(query::receiver_type_expr(method)) ? method : NOT_FOUND~;
}

<*
 Interface declaring the method `decl`.
*>
fn Node*? owning_interface(AnalyzerContext* context, Node* decl) @local
{
	if (decl.kind != FN_DECL) return NOT_FOUND~;
	foreach (stmt : source_file::file_of(context, decl)!.ast.statements)
	{
		if (stmt.kind == INTERFACE_DECL && array::contains(stmt.as(InterfaceDecl).methods, decl)) return stmt;
	}
	return NOT_FOUND~;
}

<*
 Types implementing the interface at `pos`, or methods implementing the interface method there.
*>
fn LspLocation[]? find_implementations(LspProject* project, Uri uri, LspPosition pos)
{
	SourceFile* sf = project.workspace.get_source_file_by_path(uri.path)!;
	AnalyzerContext* context = project.workspace.ctx;
	Node* decl = query::resolve_symbol_at(context, sf, { (int)pos.line, (int)pos.character })!;

	List{Node*} found;
	found.tinit();
	if (decl.kind == INTERFACE_DECL)
	{
		found.push_all(implementers(context, decl)!);
	}
	else if (try iface = owning_interface(context, decl))
	{
		String method = cursor::decl_name(decl)!.text;
		foreach (type : implementers(context, iface)!)
		{
			if (try impl = own_method(context, type, method)) found.push(impl);
		}
	}

	List{LspLocation} locations;
	locations.tinit();
	foreach (node : found)
	{
		LspLocation location;
		if (definition::node_to_location(project, uri, node, &location)) locations.push(location);
	}
	return locations.array_view();
}
