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
	Node*? first = query::featdef_of(context, name.text);
	if (try first && first != fd && !same_featdef(first.as(FeatdefDecl), fd))
	{
		diagnostics::error(context, name.range, "'%s' was already declared with a different default.", name.text);
		return;
	}
	Node*? value = fd.value.get();
	if (catch value) return;
	if (array::contains(context::features_of(context, context.current_source_file), name.text))
	{
		diagnostics::error(context, name.range, "'%s' is a derived feature (declared with '=') and cannot be set with '-D' or the project 'features'.", name.text);
	}
	if (!check_derivation(context, value)) return;
	List{String} seen;
	seen.tinit();
	if (derives_from(context, value, name.text, &seen))
	{
		diagnostics::error(context, name.range, "The default of feature '%s' depends on itself.", name.text);
	}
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
			diagnostics::error(context, expr.range, "A derived feature may only refer to other features, use 'default true' or 'default false' for a constant.");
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

fn bool same_featdef(FeatdefDecl* a, FeatdefDecl* b) @local
{
	return a.default_on == b.default_on && same_feature_list(a.value.get() ?? null, b.value.get() ?? null);
}

fn bool same_feature_list(Node* a, Node* b) @local
{
	if (!a || !b) return a == b;
	if (a.kind == GROUP_EXPR) return same_feature_list(a.as(GroupExpr).inner, b);
	if (b.kind == GROUP_EXPR) return same_feature_list(a, b.as(GroupExpr).inner);
	if (a.kind != b.kind) return false;
	switch (a.kind)
	{
		case IDENT_EXPR:
			return a.as(IdentExpr).ident.text == b.as(IdentExpr).ident.text;
		case UNARY_EXPR:
			return a.as(UnaryExpr).operator == b.as(UnaryExpr).operator && same_feature_list(a.as(UnaryExpr).expr, b.as(UnaryExpr).expr);
		case BINARY_EXPR:
			BinaryExpr* x = a.as(BinaryExpr);
			BinaryExpr* y = b.as(BinaryExpr);
			return x.op == y.op && same_feature_list(x.left, y.left) && same_feature_list(x.right, y.right);
		default:
			return false;
	}
}

<*
 Whether a module of the stdlib declares a feature, which means the stdlib's
 c3c checks that `@feat` and `$feat` name declared features.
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
