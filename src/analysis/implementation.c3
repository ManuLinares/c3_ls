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
 Declarations whose interface list names `iface`: implementing types and extending interfaces.
*>
fn Node*[]? listers(AnalyzerContext* context, Node* iface) @local
{
	String name = cursor::decl_name(iface)!.text;
	List{Node*} found;
	found.tinit();
	context.files.@each(; path, sf)
	{
		if (sf.mentions(name))
		{
			foreach (stmt : sf.ast.statements)
			{
				foreach (entry : declared_interfaces(stmt))
				{
					if (try named = type_named_by(context, sf, entry) && named == iface && !found.contains(stmt)) found.push(stmt);
				}
			}
		}
	};
	return found.array_view();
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
		foreach (lister : listers(context, interfaces[i])!)
		{
			List{Node*}* into = lister.kind == INTERFACE_DECL ? &interfaces : &types;
			if (!into.contains(lister)) into.push(lister);
		}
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

fn bool is_type(Node* decl) @local
{
	switch (decl.kind)
	{
		case STRUCT_DECL:
		case ENUM_DECL:
		case TYPEDEF_DECL:
		case INTERFACE_DECL:
			return true;
		default:
			return false;
	}
}

fn HierarchyItem[] items_of(AnalyzerContext* context, Node*[] decls) @local
{
	List{HierarchyItem} items;
	items.tinit();
	foreach (decl : decls)
	{
		if (try item = analysis::hierarchy_item(context, decl)) items.push(item);
	}
	return items.array_view();
}

fn HierarchyItem[]? prepare_type_hierarchy(LspProject* project, Uri uri, LspPosition pos)
{
	SourceFile* sf = project.workspace.get_source_file_by_path(uri.path)!;
	Node* decl = query::resolve_symbol_at(project.workspace.ctx, sf, { (int)pos.line, (int)pos.character })!;
	return is_type(decl) ? items_of(project.workspace.ctx, { decl }) : {};
}

<*
 Interfaces the type or interface `item` lists.
*>
fn HierarchyItem[]? supertypes(LspProject* project, HierarchyItem item)
{
	Node* decl = analysis::hierarchy_decl(project, item)!;
	AnalyzerContext* context = project.workspace.ctx;
	SourceFile* sf = source_file::file_of(context, decl)!;
	List{Node*} parents;
	parents.tinit();
	foreach (entry : declared_interfaces(decl))
	{
		if (try parent = type_named_by(context, sf, entry)) parents.push(parent);
	}
	return items_of(context, parents.array_view());
}

<*
 Types and interfaces listing the interface `item`.
*>
fn HierarchyItem[]? subtypes(LspProject* project, HierarchyItem item)
{
	Node* decl = analysis::hierarchy_decl(project, item)!;
	if (decl.kind != INTERFACE_DECL) return {};
	return items_of(project.workspace.ctx, listers(project.workspace.ctx, decl)!);
}

<*
 Stubs for the methods of the interfaces `type` lists, and of their parents, that it lacks,
 each marked unimplemented; empty when it lacks none.
*>
fn String? missing_method_stubs(AnalyzerContext* context, Node* type)
{
	SourceFile* sf = source_file::file_of(context, type)!;
	String type_name = cursor::decl_name(type)!.text;
	List{Node*} interfaces;
	interfaces.tinit();
	foreach (entry : declared_interfaces(type))
	{
		if (try iface = type_named_by(context, sf, entry) && iface.kind == INTERFACE_DECL && !interfaces.contains(iface)) interfaces.push(iface);
	}
	DString stubs = dstring::temp();
	List{String} seen;
	seen.tinit();
	for (sz i = 0; i < interfaces.len(); i++)
	{
		SourceFile* iface_sf = source_file::file_of(context, interfaces[i])!;
		foreach (method : interfaces[i].as(InterfaceDecl).methods)
		{
			String name = cursor::decl_name(method)!.text;
			if (seen.contains(name) || @ok(own_method(context, type, name))) continue;
			seen.push(name);
			FnDecl* fd = method.as(FnDecl);
			stubs.appendf("\n\nfn %s %s.%s(&self", declaration::node_text(context, fd.ret_type), type_name, name);
			foreach (param : fd.params) stubs.appendf(", %s", declaration::node_text(context, param));
			stubs.append(") @dynamic\n{\n\tunreachable(\"Not implemented\");\n}");
		}
		foreach (entry : declared_interfaces(interfaces[i]))
		{
			if (try parent = type_named_by(context, iface_sf, entry) && parent.kind == INTERFACE_DECL && !interfaces.contains(parent)) interfaces.push(parent);
		}
	}
	return stubs.str_view();
}
