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
 Declaration of the type `type_expr`, written in `sf`, names.
*>
fn Node*? type_named_by(AnalyzerContext* context, SourceFile* sf, Node* type_expr) @local
{
	return query::find_type_node_in_context(context, sf, cursor::raw_type_identifier(type_expr)!, type_expr.range.start);
}

fn LspLocation[] locations_of(LspProject* project, Uri uri, Node*[] nodes) @local
{
	List{LspLocation} locations;
	locations.tinit();
	foreach (node : nodes)
	{
		LspLocation location;
		if (definition::node_to_location(project, uri, node, &location)) locations.push(location);
	}
	return locations.array_view();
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
						if (try named = type_named_by(context, sf, entry) && named == parent)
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

	return locations_of(project, uri, found.array_view());
}

<*
 Methods named `method` of the interfaces `type` lists, and of their parents.
*>
fn void? collect_interface_methods(AnalyzerContext* context, Node* type, String method, List{Node*}* visited, List{Node*}* found) @local
{
	SourceFile* sf = source_file::file_of(context, type)!;
	foreach (entry : declared_interfaces(type))
	{
		if (try iface = type_named_by(context, sf, entry) && iface.kind == INTERFACE_DECL && !visited.contains(iface))
		{
			visited.push(iface);
			foreach (candidate : iface.as(InterfaceDecl).methods)
			{
				if (try name = cursor::decl_name(candidate) && name.text == method) found.push(candidate);
			}
			collect_interface_methods(context, iface, method, visited, found)!;
		}
	}
}

<*
 Interface methods the method at `pos` implements; for anything else, its definition,
 the only place C3 declares it.
*>
fn LspLocation[]? find_declarations(LspProject* project, Uri uri, LspPosition pos)
{
	SourceFile* sf = project.workspace.get_source_file_by_path(uri.path)!;
	AnalyzerContext* context = project.workspace.ctx;
	Node* decl = query::resolve_symbol_at(context, sf, { (int)pos.line, (int)pos.character })!;

	List{Node*} found;
	found.tinit();
	if (try receiver = query::receiver_type_expr(decl) && try type = type_named_by(context, source_file::file_of(context, decl)!, receiver))
	{
		List{Node*} visited;
		visited.tinit();
		collect_interface_methods(context, type, cursor::decl_name(decl)!.text, &visited, &found)!;
	}
	if (!found.len()) found.push(decl);

	return locations_of(project, uri, found.array_view());
}
