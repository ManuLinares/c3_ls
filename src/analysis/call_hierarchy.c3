module lsp::analysis::call_hierarchy;
import analyzer, lsp, uri, std::collections::list;

struct CallGroup @local
{
	Node* decl;
	List{LspRange} ranges;
}

<*
 Walk collecting calls made inside functions and macros. With `target` set, only calls
 to it are kept, grouped by caller; otherwise every call, grouped by callee.
*>
struct CallWalk @local
{
	AnalyzerContext* context;
	SourceFile* sf;
	Node* target;
	Node* caller;
	List{CallGroup} groups;
}

fn bool is_callable(Node* decl) @local => decl.kind == FN_DECL || decl.kind == MACRO_DECL;

fn CallHierarchyItem? item_of(AnalyzerContext* context, Node* decl) @local
{
	SourceFile* sf = source_file::file_of(context, decl)!;
	Ident* name = cursor::decl_name(decl)!;
	NullableNode receiver = decl.kind == FN_DECL ? decl.as(FnDecl).associated_type : decl.as(MacroDecl).associated_type;
	String detail;
	if (try receiver_type = receiver.get()) detail = cursor::raw_type_identifier(receiver_type) ?? "";
	return {
		.name = name.text,
		.kind = analysis::to_symbol_kind(context, decl),
		.detail = detail,
		.uri = uri::from_file_path(tmem, sf.path).to_raw_string(tmem),
		.range = analysis::to_lsp_range(decl.range),
		.selection_range = analysis::to_lsp_range(name.range),
	};
}

<*
 The function or macro `item` names, found again from its position.
*>
fn Node*? decl_of(LspProject* project, CallHierarchyItem item) @local
{
	Uri u = uri::parse(tmem, item.uri)!;
	SourceFile* sf = project.workspace.get_source_file_by_path(u.path)!;
	Location at = { (int)item.selection_range.start.line, (int)item.selection_range.start.character };
	Node* decl = query::resolve_symbol_at(project.workspace.ctx, sf, at)!;
	return is_callable(decl) ? decl : NOT_FOUND~;
}

fn ChildVisitResult enter(Node* node, Node* parent, void* data) @local
{
	CallWalk* walk = data;
	if (is_callable(node)) walk.caller = node;
	if (node.kind != CALL_EXPR || !walk.caller) return RECURSE;

	CallExpr* call = node.as(CallExpr);
	Node* callee = query::call_target(walk.context, walk.sf, call).decl;
	if (!callee || !is_callable(callee)) return RECURSE;
	if (walk.target && callee != walk.target) return RECURSE;

	// `call_target` resolved through the name, so an access names its member.
	Node* name = call.callee.kind == ACCESS_EXPR ? call.callee.as(AccessExpr).member.get()!! : call.callee;
	if (name.kind == GENERIC_IDENT_EXPR) name = name.as(GenericIdentExpr).left;
	LspRange range = analysis::to_lsp_range(name.as(IdentExpr).ident.range);

	Node* key = walk.target ? walk.caller : callee;
	foreach (&group : walk.groups)
	{
		if (group.decl != key) continue;
		group.ranges.push(range);
		return RECURSE;
	}
	CallGroup group = { .decl = key };
	group.ranges.tinit();
	group.ranges.push(range);
	walk.groups.push(group);
	return RECURSE;
}

fn ChildVisitResult exit(Node* node, Node* parent, void* data) @local
{
	if (is_callable(node)) ((CallWalk*)data).caller = null;
	return CONTINUE;
}

fn CallHierarchyItem[]? prepare(LspProject* project, Uri uri, LspPosition pos)
{
	SourceFile* sf = project.workspace.get_source_file_by_path(uri.path)!;
	Node* decl = query::resolve_symbol_at(project.workspace.ctx, sf, { (int)pos.line, (int)pos.character })!;
	if (!is_callable(decl)) return {};
	CallHierarchyItem[] items = alloc::new_array(tmem, CallHierarchyItem, 1);
	items[0] = item_of(project.workspace.ctx, decl)!;
	return items;
}

fn CallHierarchyIncomingCall[]? incoming(LspProject* project, CallHierarchyItem item)
{
	Node* target = decl_of(project, item)!;
	AnalyzerContext* context = project.workspace.ctx;
	// A call may name the target through aliases, of it or of each other, declared in
	// files that never spell its name.
	List{String} names;
	names.tinit();
	names.push(item.name);
	for (sz i = 0; i < names.len(); i++)
	{
		String name = names[i];
		context.files.@each(; path, sf)
		{
			if (sf.mentions(name))
			{
				foreach (stmt : sf.ast.statements)
				{
					if (stmt.kind != ALIAS_DECL || query::aliased_declaration(context, stmt) != target) continue;
					if (try alias_name = cursor::decl_name(stmt) && !names.contains(alias_name.text)) names.push(alias_name.text);
				}
			}
		};
	}

	CallWalk walk = { .context = context, .target = target };
	walk.groups.tinit();
	context.files.@each(; path, sf)
	{
		bool mentioned;
		foreach (name : names) mentioned = mentioned || sf.mentions(name);
		if (mentioned)
		{
			walk.sf = sf;
			foreach (stmt : sf.ast.statements) cursor::visit(stmt, null, { &enter, &exit }, &walk);
		}
	};

	List{CallHierarchyIncomingCall} calls;
	calls.tinit();
	foreach (group : walk.groups)
	{
		if (try from = item_of(context, group.decl)) calls.push({ from, group.ranges.array_view() });
	}
	return calls.array_view();
}

fn CallHierarchyOutgoingCall[]? outgoing(LspProject* project, CallHierarchyItem item)
{
	Node* caller = decl_of(project, item)!;
	AnalyzerContext* context = project.workspace.ctx;
	CallWalk walk = { .context = context, .sf = source_file::file_of(context, caller)! };
	walk.groups.tinit();
	cursor::visit(caller, null, { &enter, &exit }, &walk);

	List{CallHierarchyOutgoingCall} calls;
	calls.tinit();
	foreach (group : walk.groups)
	{
		if (try to = item_of(context, group.decl)) calls.push({ to, group.ranges.array_view() });
	}
	return calls.array_view();
}
