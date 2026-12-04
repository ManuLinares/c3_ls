module analyzer::sema::registry;
import analyzer, std::collections, std::io;

fn Registry* create(Allocator alloc)
{
	Registry* registry = alloc::new(alloc, Registry);

	registry.arena.init(alloc, 4096);

	registry.functions.init(&registry.arena);
	registry.types.init(&registry.arena);
	registry.macros.init(&registry.arena);
	registry.attrmacros.init(&registry.arena);
	registry.methods_by_type.init(&registry.arena);
	registry.features.init(&registry.arena);

	return registry;
}

fn void free(AnalyzerContext* context, Registry* reg)
{
	if (!reg) return;
	reg.arena.free();

	alloc::free(context.allocator, reg);
}

fn void register(AnalyzerContext* context, SourceFile* sf) => @pool()
{
	Module* current_mod;

	foreach (Node* statement : sf.ast.statements)
	{
		if (!statement || statement.kind == CONTRACT_DECL) continue;

		switch (statement.kind)
		{
			case MODULE_DECL:
				ModuleDecl* mod_decl = statement.as(ModuleDecl);
				if (try path_node = mod_decl.path.get())
				{
					PathExpr* path = path_node.as(PathExpr);
					if (path.path.text.len > 0)
					{
						current_mod = mod::create(context, path.path.text);
					}
				}
			default:
				break;
		}

		if (current_mod == null)
		{
			String mod_name = query::file_stem_from_path(sf.path);
			if (mod_name.len == 0) mod_name = "default";
			current_mod = mod::create(context, mod_name);
		}
		FileState* state = context::file_state(context, sf);
		if (!state.modules.contains(current_mod)) state.modules.push(current_mod);

		register_and_dispatch(context, sf, current_mod, statement);
	}
}

fn void register_and_dispatch(AnalyzerContext* context, SourceFile* sf, Module* mod, Node* node)
{
	mod::add_node(mod, node);

	switch (node.kind)
	{
		case STRUCT_DECL:
		case ENUM_DECL:
		case TYPEDEF_DECL:
		case ALIAS_DECL:
		case INTERFACE_DECL:
			register_type(context, sf, mod, node);
		case FN_DECL:
			register_function(context, sf, mod, node);
		case MACRO_DECL:
			register_macro(context, sf, mod, node);
		case ATTRDEF_DECL:
			register_attrdef(context, sf, mod, node);
		case FEATDEF_DECL:
			// Features are global, not members of a module.
			if (try name = cursor::decl_name(node)) @index(context.registry.features, FEATURES, FeatureInfo, context, sf, mod, node, name.text);
		default:
			break;
	}
}

<*
 Adds `node` of `mod` to the front of its `mod::name` list in `#map`, which is `$map`.
 @return "The qualified name, or \"\" when the declaration has no name"
*>
macro String @register(#map, RegistryMap $map, $Info, AnalyzerContext* context, SourceFile* sf, Module* mod, Node* node) @local
{
	Ident*? name = cursor::decl_name(node);
	if (catch name) return "";
	return @index(#map, $map, $Info, context, sf, mod, node, string::tformat("%s::%s", mod.name, name.text));
}

<*
 Adds `node` of `mod` to the front of the `key` list in `#map`, which is `$map`.
 @return "The registry's copy of `key`"
*>
macro String @index(#map, RegistryMap $map, $Info, AnalyzerContext* context, SourceFile* sf, Module* mod, Node* node, String key) @local
{
	String owned_key = key.copy(&context.registry.arena);
	$Info* info = alloc::new(&context.registry.arena, $Info);
	*info = { .next = #map.get(owned_key) ?? null, .mod = mod.name, .node = node };
	#map.set(owned_key, info);
	context::file_state(context, sf).registrations.push({ $map, owned_key });
	return owned_key;
}

fn void register_type(AnalyzerContext* context, SourceFile* sf, Module* mod, Node* node)
{
	switch (node.kind)
	{
		case STRUCT_DECL:
		case ENUM_DECL:
		case TYPEDEF_DECL:
		case ALIAS_DECL:
		case INTERFACE_DECL:
			break;
		default:
			return;
	}

	String qname = @register(context.registry.types, TYPES, TypeInfo, context, sf, mod, node);
	if (qname.len) lookup::register_type(context.lookup, context.allocator, qname);
}

fn void register_function(AnalyzerContext* context, SourceFile* sf, Module* mod, Node* node)
{
	@register(context.registry.functions, FUNCTIONS, FunctionInfo, context, sf, mod, node);
	if (try receiver = node.as(FnDecl).associated_type.get()) register_method(context, sf, mod, node, receiver);
}

fn void register_macro(AnalyzerContext* context, SourceFile* sf, Module* mod, Node* node)
{
	@register(context.registry.macros, MACROS, MacroInfo, context, sf, mod, node);
	if (try receiver = node.as(MacroDecl).associated_type.get()) register_method(context, sf, mod, node, receiver);
}

<*
 Indexes the method `node` under the name of its receiver type, and a
 method of vectors also under ANY_VECTOR.
*>
fn void register_method(AnalyzerContext* context, SourceFile* sf, Module* mod, Node* node, Node* receiver) @local
{
	String type_name = cursor::raw_type_identifier(receiver) ?? "";
	if (!type_name.len) return;
	index_method(context, sf, mod, node, type_name);
	if (receiver.kind == TYPE_EXPR && receiver.as(TypeExpr).type_kind == TYPE_VECTOR) index_method(context, sf, mod, node, query::ANY_VECTOR);
}

fn void index_method(AnalyzerContext* context, SourceFile* sf, Module* mod, Node* node, String key) @local
{
	@index(context.registry.methods_by_type, METHODS_BY_TYPE, MethodInfo, context, sf, mod, node, key);
}

fn void register_attrdef(AnalyzerContext* context, SourceFile* sf, Module* mod, Node* node)
{
	@register(context.registry.attrmacros, ATTRMACROS, AttrdefInfo, context, sf, mod, node);
}
