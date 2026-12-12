module analyzer::sema;

import analyzer::core;
import analyzer::cursor;
import analyzer::core::arch;
import analyzer::core::constants;
import analyzer::lexer;
import analyzer::sema::query;
import std::collections::list;
import std::collections::map;

struct ReferenceCheck
{
	TypeNameScope scope;
	HashMap{String, NullableNode} anywhere; // name -> declaration in any module, or null
	FeatureReport feature_report;
}

<*
 Report type names that resolve to a declaration only reachable through an
 import the file lacks, and c3c's errors on `$featdef`s and on the feature
 lists of `@feat` and `$feat`. Once the stdlib declares features with
 `$featdef`, also note c3c's deprecation of feature names that are neither
 built in, set for the build nor declared.
*>
fn void run_reference_pass(SemaContext* ctx) => @pool()
{
	SourceFile* sf = ctx.context.current_source_file;
	if (!sf) return;

	ReferenceCheck check;
	check.scope.init(ctx.context, sf);
	check.anywhere.tinit();
	check.feature_report = { .errors = true, .notes = stdlib_declares_features(ctx.context) };
	foreach (stmt : sf.ast.statements)
	{
		if (!stmt || stmt.kind == ERROR) continue;
		check.scope.enter(stmt);
		cursor::visit(stmt, null, { .on_enter = &check_reference }, &check);
	}
}

fn ChildVisitResult check_reference(Node* node, Node* parent, void* user_data) @local
{
	if (!node || node.kind == ERROR) return CONTINUE;
	ReferenceCheck* check = (ReferenceCheck*)user_data;
	AnalyzerContext* context = check.scope.context;
	switch (node.kind)
	{
		case TYPE_EXPR:
			check_type_reference(check, node.as(TypeExpr));
		case FEATDEF_DECL:
			check_featdef(context, node.as(FeatdefDecl));
		case ATTRIBUTE_DECL:
			AttributeDecl* attr = node.as(AttributeDecl);
			if (attr.attribute_kind == FEAT) query::any_feature_list_holds(context, context.features, context.current_source_file, attr.exprs, check.feature_report);
		case CT_FEATURE_EXPR:
			query::any_feature_list_holds(context, context.features, context.current_source_file, node.as(CtFeatureExpr).expr_list, check.feature_report);
		default:
			break;
	}
	return RECURSE;
}

fn void check_type_reference(ReferenceCheck* check, TypeExpr* te) @local
{
	if (te.type_kind != TYPE_IDENTIFIER || @ok(te.unresolved.path.get())) return;

	Ident*? name = te.unresolved.name.get();
	if (catch name) return;
	if (constants::is_primitive(name.text)) return;

	if (@ok(check.scope.resolve(name))) return;

	Node*? decl;
	if (try cached = check.anywhere.get(name.text))
	{
		decl = cached.get();
	}
	else
	{
		decl = query::find_type_node_in_context(check.scope.context, null, name.text);
		check.anywhere.set(name.text, ast::@nullable(decl));
	}
	if (catch decl) return;

	String mod = module_of(check.scope.context, decl);
	if (mod.len == 0) return;
	diagnostics::error(check.scope.context, name.range, "Did you mean the %s '%s' in module %s? If so please add 'import %s'.",
		type_decl_word(decl), name.text, mod, mod);
}

fn String module_of(AnalyzerContext* context, Node* decl) @local
{
	String found = "";
	context.modules.@each(; mod_name, mod)
	{
		if (!found.len && mod)
		{
			foreach (n : mod.nodes)
			{
				if (n == decl)
				{
					found = mod_name;
					break;
				}
			}
		}
	};
	return found;
}

fn String type_decl_word(Node* decl) @local
{
	switch (decl.kind)
	{
		case STRUCT_DECL:
			StructDecl* sd = decl.as(StructDecl);
			return sd.is_union ? "union" : sd.is_bitstruct ? "bitstruct" : "struct";
		case ENUM_DECL: return "enum";
		case TYPEDEF_DECL: return "typedef";
		case ALIAS_DECL: return "alias";
		case INTERFACE_DECL: return "interface";
		default: return "type";
	}
}

fn void check_featdef(AnalyzerContext* context, FeatdefDecl* fd) @local
{
	Ident*? name = fd.name.get();
	if (catch name) return;
	if (@ok(BuiltinFeature::lookup_field(name, name.text)))
	{
		diagnostics::error(context, name.range, "'%s' is a built-in feature and cannot be redeclared.", name.text);
		return;
	}
	// Like c3c, a derived feature declared more than once is reported on its
	// later declarations and not evaluated.
	bool redeclared;
	for (FeatureInfo* info = context.registry.features.get(name.text) ?? null; info; info = info.next)
	{
		if (info.node != fd && (@ok(info.node.as(FeatdefDecl).value.get()) || @ok(fd.value.get()))) redeclared = true;
	}
	if (redeclared)
	{
		Node* first = query::featdef_of(context, name.text)!!;
		if (first == fd) return;
		diagnostics::error(context, name.range, "'%s' was already declared, and derived $featdefs may only be declared once.", name.text);
		if ((source_file::file_of(context, first) ?? null) == context.current_source_file)
		{
			diagnostics::diagnose(context, first.as(FeatdefDecl).name.get().range ?? first.range, NOTE, "The previous declaration was here.");
		}
		return;
	}
	Node*? value = fd.value.get();
	if (catch value) return;
	if (array::contains(context::features_of(context, context.current_source_file), name.text))
	{
		diagnostics::error(context, name.range, "'%s' is a derived feature (declared with '=') and cannot be set with '-D' or added as a project 'feature'.", name.text);
	}
	if (!check_derivation(context, value)) return;
	List{String} seen;
	seen.tinit();
	if (!derives_from(context, value, name.text, &seen)) return;
	// Like c3c, a cycle is reported once: on the first of its features declared in this file.
	foreach (feature : seen)
	{
		Node*? def = query::featdef_of(context, feature);
		if (catch def) continue;
		if (def == fd || (source_file::file_of(context, def) ?? null) != context.current_source_file || !def.range.start.before(fd.range.start)) continue;
		List{String} back;
		back.tinit();
		if (derives_from(context, def.as(FeatdefDecl).value.get() ?? null, name.text, &back)) return;
	}
	diagnostics::error(context, name.range, "The default of feature '%s' depends on itself.", name.text);
}

<*
 Whether `expr` only combines declared features with `!`, `&`, `|` and
 parentheses; reports the first part that does not.
*>
fn bool check_derivation(AnalyzerContext* context, Node* expr) @local
{
	switch (expr.kind)
	{
		case IDENT_EXPR:
			IdentExpr* ie = expr.as(IdentExpr);
			String name = ie.ident.text;
			if (@ok(ie.path_expr.get()) || !name.len || !name[0].is_upper() || !lexer::is_all_upper(name)) break;
			if (query::is_declared_feature(context, name)) return true;
			diagnostics::error(context, expr.range, "'%s' is not a defined feature.", ie.ident.text);
			return false;
		case UNARY_EXPR:
			UnaryExpr* ue = expr.as(UnaryExpr);
			if (ue.operator != UNARYOP_NOT) break;
			return check_derivation(context, ue.expr);
		case BINARY_EXPR:
			BinaryExpr* be = expr.as(BinaryExpr);
			if (be.op != OP_BIT_AND && be.op != OP_BIT_OR) break;
			return check_derivation(context, be.left) && check_derivation(context, be.right);
		case GROUP_EXPR:
			return check_derivation(context, expr.as(GroupExpr).inner);
		case LITERAL_EXPR:
			if (expr.as(LiteralExpr).literal_kind != BOOL_LITERAL) break;
			diagnostics::error(context, expr.range, "A derived feature may only refer to other features.");
			return false;
		default:
			break;
	}
	diagnostics::error(context, expr.range, "Only feature names, '!', '&', '|' and '( )' are allowed in a derived feature.");
	return false;
}

<*
 Whether the feature list `expr` reaches `name` through the derived features it names.
 `seen` holds the features already followed.
*>
fn bool derives_from(AnalyzerContext* context, Node* expr, String name, List{String}* seen) @local
{
	List{FeatureName} names;
	names.tinit();
	query::feature_names(expr, &names);
	foreach (n : names)
	{
		String feature = n.ident.ident.text;
		if (feature == name) return true;
		if (array::contains(seen.array_view(), feature)) continue;
		seen.push(feature);
		if (try def = query::featdef_of(context, feature) && derives_from(context, def.as(FeatdefDecl).value.get() ?? null, name, seen)) return true;
	}
	return false;
}

<*
 Whether a module of the stdlib declares a feature, which means the stdlib's
 c3c checks that `@feat` and `$feat` name declared features.
 @param [&in] context
*>
fn bool stdlib_declares_features(AnalyzerContext* context) @local
{
	bool found;
	context.registry.features.@each(; key, info)
	{
		for (FeatureInfo* i = info; i && !found; i = i.next) found = i.mod == "std" || i.mod.starts_with("std::");
	};
	return found;
}
