module analyzer::core::source_file;

import analyzer::core::ast;
import analyzer::core::mod;
import analyzer::lexer;
import analyzer::sema;

import std::collections::list;
import std::sort;
import std::io;

fn SourceFile* create(AnalyzerContext* context, String buffer, String path, Allocator alloc = null)
{
	SourceFile* source_file = alloc::new(context.allocator, SourceFile);

	source_file.arena.init(context.allocator, 4096);

	source_file.content = buffer.copy(&source_file.arena);
	source_file.path = path.copy(&source_file.arena);

	context.files.set(path, source_file);
	context.current_source_file = source_file;

	Lexer* lexer = lexer::create(context, source_file.content);
	lexer::tokenize(lexer);
	source_file.lexer = lexer;

	source_file.identifiers.init(&source_file.arena);
	foreach (tok : lexer.tokens)
	{
		if (tok.kind.is_identifier()) source_file.identifiers.add(tok.value);
	}

	source_file.ast.allocator = &source_file.arena;
	source_file.ast.nodes.init(&source_file.arena);
	source_file.ast.statements.init(&source_file.arena);
	source_file.ast.module_decls.init(&source_file.arena);
	source_file.ast.import_decls.init(&source_file.arena);
	source_file.min_node_id = ast::next_node_id;
	context.files_by_node_id.push(source_file);

	return source_file;
}

<*
 File whose AST owns `node`, or null.
*>
fn SourceFile*? file_of(AnalyzerContext* context, Node* node)
{
	if (!node) return NOT_FOUND~;
	SourceFile*[] files = context.files_by_node_id.array_view();
	sz index = sort::binarysearch(files, null, &starts_after, &node.id) - 1;
	return index >= 0 && files[index].contains_node(node) ? files[index] : NOT_FOUND~;
}

<*
 Never equal, so a binary search ends past every file starting at or before `id`.
*>
fn int starts_after(SourceFile* file, SourceFile* unused, NodeID* id) @local => file.min_node_id <= *id ? -1 : 1;

fn bool node_in_file(Node** node, any sf) @local => anycast(sf, SourceFile)!!.contains_node(*node);
fn bool decl_in_file(ModuleDecl** decl, any sf) @local => anycast(sf, SourceFile)!!.contains_node((Node*)*decl);

<*
 Removes from the `name` list of the registry map `#map` the entries declared
 in `sf`, and `name` once it has none left.
*>
macro void @drop_entries_of(#map, String name, SourceFile* sf)
{
	$Typeof(#map.get(name)!!) curr = #map.get(name) ?? null;
	$Typeof(curr) prev = null;
	while (curr)
	{
		var next = curr.next;
		if (!sf.contains_node(curr.node))
		{
			prev = curr;
		}
		else if (prev)
		{
			prev.next = next;
		}
		else
		{
			*#map.get_ref(name)!! = next;
		}
		curr = next;
	}
	if (!(#map.get(name) ?? null)) (void)#map.remove(name);
}

fn void unregister_source_file(AnalyzerContext* context, SourceFile* sf)
{
	if (!context || !sf) return;

	FileState*? state = context.file_states.get_ref(sf.path);
	if (catch state) return;
	if (Registry* reg = context.registry)
	{
		foreach (r : state.registrations)
		{
			switch (r.map)
			{
				case TYPES: @drop_entries_of(reg.types, r.key, sf);
				case FUNCTIONS: @drop_entries_of(reg.functions, r.key, sf);
				case MACROS: @drop_entries_of(reg.macros, r.key, sf);
				case ATTRMACROS: @drop_entries_of(reg.attrmacros, r.key, sf);
				case METHODS_BY_TYPE: @drop_entries_of(reg.methods_by_type, r.key, sf);
				case FEATURES: @drop_entries_of(reg.features, r.key, sf);
			}
		}
	}
	foreach (mod : state.modules)
	{
		mod.nodes.remove_using_test(&node_in_file, sf);
		mod.module_decls.remove_using_test(&decl_in_file, sf);
		if (mod.nodes.len() == 0 && mod.module_decls.len() == 0)
		{
			(void)context.modules.remove(mod.name);
			mod::free(context, mod);
		}
	}
	state.registrations.free();
	state.modules.free();
	alloc::free(context.allocator, state.features.ptr);
	(void)context.file_states.remove(sf.path);
}

<*
 Removes `sf` from `context`, and frees it unless another context owns it.
*>
fn void free(AnalyzerContext* context, SourceFile* sf)
{
	bool borrowed;
	if (try state = context.file_states.get_ref(sf.path)) borrowed = state.borrowed;
	unregister_source_file(context, sf);
	(void)context.files.remove(sf.path);
	context.files_by_node_id.remove_first_item(sf);
	if (borrowed) return;
	if (sf.lexer) lexer::free(context, sf.lexer);
	sf.arena.free();
	alloc::free(context.allocator, sf);
}