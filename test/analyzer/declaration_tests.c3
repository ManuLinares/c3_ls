module decl_tests @test;

import parser_tests;

import analyzer::parser;
import analyzer::lexer;
import analyzer::core;
import analyzer::sema;
import analyzer::cursor;
import std::io;
import std::collections::list;
import std::io::file;
import std::io::path;

fn void basic_module()
{
	String source_code = `
		<* doc *>
		module hello <Type, Second> @local;

		fn void greet() {}
	`;
	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	test::eq(mod.name, "hello");

	test::eq(parser_tests::count_kind(mod, MODULE_DECL), 1);
	test::eq(parser_tests::count_kind(mod, FN_DECL), 1);
}

fn void function_with_params()
{
	String source_code = `
		module hello;
		fn void greet(int foo, Bar baz) => @pool() {}
		fn int get_int() => 10;
		fn void foo(Type... name) {}
		fn void default_value(Type name = 15) {}
		fn void untyped_variadic(...) {}
		fn void with_attributes(Type name @noalias) {}
		fn void untyped(args...) {}
		fn void path_prefixed(bar::Foo* foo) {}
	`;
	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	test::eq(parser_tests::count_kind(mod, MODULE_DECL), 1);
	test::eq(parser_tests::count_kind(mod, FN_DECL), 8);
}

fn void method_with_params()
{
	String source_code = `
		module hello;
		fn void Foo.greet(&self, Bar baz) {}
		fn void Foo.greet_2(self, Bar baz) {}
	`;
	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	FunctionInfo* func_info = context.registry.functions.get("hello::greet")!!;
	test::ne(func_info, null);
	FnDecl* func = func_info.node.as(FnDecl);
	TypeExpr* type = func.associated_type.get()!!.as(TypeExpr);
	test::eq(type.unresolved.name.text(), "Foo");

	test::eq(parser_tests::count_kind(mod, MODULE_DECL), 1);
	test::eq(parser_tests::count_kind(mod, FN_DECL), 2);
}

fn void macro_with_params()
{
	String source_code = `
		module hello;
		macro void greet(int foo, Bar baz) <Foo> {}
		macro foo(int foo, Bar baz) {}
		macro bar(int foo, Bar baz) => 2;
	`;
	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	assert(context.registry.macros.has_key("hello::greet"));
	assert(context.registry.macros.has_key("hello::foo"));
	assert(context.registry.macros.has_key("hello::bar"));

	MacroInfo* macro_info = context.registry.macros.get("hello::greet")!!;
	MacroDecl* macro_decl = macro_info.node.as(MacroDecl);
	test::eq(macro_decl.name.text(), "greet");

	macro_info = context.registry.macros.get("hello::foo")!!;
	macro_decl = macro_info.node.as(MacroDecl);
	test::eq(macro_decl.name.text(), "foo");

	macro_info = context.registry.macros.get("hello::bar")!!;
	macro_decl = macro_info.node.as(MacroDecl);
	test::eq(macro_decl.name.text(), "bar");

	test::eq(parser_tests::count_kind(mod, MODULE_DECL), 1);
	test::eq(parser_tests::count_kind(mod, MACRO_DECL), 3);
}

fn void macro_method_with_params()
{
	String source_code = `
		module hello;
		macro void Foo.greet(&self, Bar baz) {}
		macro Foo.wow(&self, Bar bar) {}
		macro @expect_else_skip(ParseContext* ctx, TokenKind kind, TokenKind[] targets; @body(err)) {}
	`;
	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	test::eq(parser_tests::count_kind(mod, MODULE_DECL), 1);
	test::eq(parser_tests::count_kind(mod, MACRO_DECL), 3);
}

fn void alias_declarations_parse()
{
	String source_code = `module hello;
		alias IntList = List{int};
		alias Stack<Ty> = List{Ty};
		alias mc = module my::collection;
		alias old_name = new_name;
		alias OLD_CONST = constants::NEW_CONST;
		alias @old = @new;
		alias int_map = map::new {String, int};
		alias ElementPredicate = fn bool(Type *type);
		alias NamedList @private @AliasAttr = List{int};
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	test::eq(mod.nodes.len(), 10);

	Node* type_node = mod.nodes[1];
	test::eq(type_node.kind, NodeKind.ALIAS_DECL);
	AliasDecl* type_alias = type_node.as(AliasDecl);
	test::eq(type_alias.alias_kind, AliasDeclKind.TYPE_ALIAS);
	test::eq(type_alias.name_kind, TokenKind.TYPE_IDENT);
	test::eq(type_alias.name.text(), "IntList");
	test::eq(type_alias.target.get()!!.kind, NodeKind.TYPE_EXPR);
	TypeExpr* type_target = type_alias.target.get()!!.as(TypeExpr);
	test::eq(type_target.type_kind, TypeExprKind.TYPE_GENERIC);
	test::eq(type_target.generic.params.len, 1);
	TypeExpr* type_base = type_target.generic.base.as(TypeExpr);
	test::eq(type_base.type_kind, TypeExprKind.TYPE_IDENTIFIER);
	test::eq(type_base.unresolved.name.text(), "List");

	AliasDecl* stack_node = mod.nodes[2].as(AliasDecl);
	test::eq(stack_node.alias_kind, AliasDeclKind.TYPE_ALIAS);
	GenericDecl* generic = stack_node.generics.get()!!.as(GenericDecl);
	test::eq(generic.params.len, 1);
	TypeExpr* first_type = generic.params[0].as(TypeExpr);
	test::eq(first_type.type_kind, TypeExprKind.TYPE_IDENTIFIER);
	test::eq(first_type.unresolved.name.text(), "Ty");
	test::eq(stack_node.target.get()!!.as(TypeExpr).type_kind, TypeExprKind.TYPE_GENERIC);

	Node* module_node       = mod.nodes[3];
	AliasDecl* module_alias = module_node.as(AliasDecl);
	test::eq(module_alias.alias_kind, AliasDeclKind.MODULE_ALIAS);
	test::eq(module_alias.name_kind, TokenKind.IDENT);
	test::eq(module_alias.target.get()!!.kind, NodeKind.PATH_EXPR);
	PathExpr* module_path = module_alias.target.get()!!.as(PathExpr);
	test::eq(module_path.path.text, "my::collection");

	Node* ident_node       = mod.nodes[4];
	AliasDecl* ident_alias = ident_node.as(AliasDecl);
	test::eq(ident_alias.alias_kind, AliasDeclKind.IDENT_ALIAS);
	test::eq(ident_alias.name_kind, TokenKind.IDENT);

	AliasDecl* attr_alias = mod.nodes[6].as(AliasDecl);
	test::eq(attr_alias.alias_kind, AliasDeclKind.IDENT_ALIAS);
	test::eq(attr_alias.name_kind, TokenKind.AT_IDENT);

	AliasDecl* generic_target_alias = mod.nodes[7].as(AliasDecl);
	test::eq(generic_target_alias.alias_kind, AliasDeclKind.IDENT_ALIAS);
	GenericIdentExpr* generic_target_path = generic_target_alias.target.get()!!.as(GenericIdentExpr);
	test::eq(generic_target_path.exprs.len, 2);

	AliasDecl* fn_ptr_alias = mod.nodes[8].as(AliasDecl);
	test::eq(fn_ptr_alias.alias_kind, AliasDeclKind.TYPE_ALIAS);
	test::eq(fn_ptr_alias.name.text(), "ElementPredicate");
	TypeExpr* fn_ptr_type = fn_ptr_alias.target.get()!!.as(TypeExpr);
	test::eq(fn_ptr_type.type_kind, TypeExprKind.TYPE_FUNCTION);
	TypeExpr* fn_ret_type = fn_ptr_type.func.ret_type.as(TypeExpr);
	test::eq(fn_ret_type.type_kind, TypeExprKind.TYPE_IDENTIFIER);
	test::eq(fn_ret_type.unresolved.name.text(), "bool");
	test::eq(fn_ptr_type.func.params.len, 1);
	VarDecl* fn_param = fn_ptr_type.func.params[0].as(VarDecl);
	test::eq(fn_param.var_kind, VarDeclKind.VAR_PARAM);
	test::eq(fn_param.name.text(), "type");
	TypeExpr* param_type = fn_param.type.get()!!.as(TypeExpr);
	test::eq(param_type.type_kind, TypeExprKind.TYPE_POINTER);
	TypeExpr* param_base_type = param_type.modify.base.as(TypeExpr);
	test::eq(param_base_type.unresolved.name.text(), "Type");

	Node* node            = mod.nodes[9];
	AliasDecl* alias_decl = node.as(AliasDecl);
	test::eq(alias_decl.alias_kind, AliasDeclKind.TYPE_ALIAS);
	test::eq(alias_decl.generics, null);
	test::eq(alias_decl.attributes.len, 2);
	test::eq(parser_tests::@attr(alias_decl, 0).attribute_kind, AttributeKind.PRIVATE);
	test::eq(parser_tests::@attr(alias_decl, 1).name.get()!!.text, "@AliasAttr");
	test::eq(node.flags.has_attributes, true);
	test::eq(node.visibility, Visibility.PRIVATE);
}

fn void typedef_declarations_parse()
{
	String source_code = `module hello; import std;
		typedef MyId = int;
		typedef MyId2 @constinit = int;
		typedef Bcd @constinit = inline int;
		typedef IntAlign2 = int @align(2);
		typedef Float4 = float[<4>] @simd;
		typedef EnumSet (Printable) = uint;
		typedef Option<Type> = Type*;
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	test::eq(mod.nodes.len(), 9);

	TypedefDecl* my_id = mod.nodes[2].as(TypedefDecl);
	test::eq(my_id.name.text(), "MyId");
	test::eq(my_id.is_inline, false);
	test::eq(my_id.attributes.len, 0);
	TypeExpr* my_id_base = my_id.base_type.get()!!.as(TypeExpr);
	test::eq(my_id_base.type_kind, TypeExprKind.TYPE_IDENTIFIER);
	test::eq(my_id_base.unresolved.name.text(), "int");

	TypedefDecl* my_id2 = mod.nodes[3].as(TypedefDecl);
	test::eq(my_id2.name.text(), "MyId2");
	test::eq(my_id2.attributes.len, 1);

	TypedefDecl* bcd = mod.nodes[4].as(TypedefDecl);
	test::eq(bcd.name.text(), "Bcd");
	test::eq(bcd.is_inline, true);
	test::eq(bcd.attributes.len, 1);

	TypedefDecl* int_align = mod.nodes[5].as(TypedefDecl);
	test::eq(int_align.name.text(), "IntAlign2");
	test::eq(int_align.attributes.len, 1);

	TypedefDecl* float4 = mod.nodes[6].as(TypedefDecl);
	test::eq(float4.name.text(), "Float4");
	test::eq(float4.attributes.len, 0);
	TypeExpr* float4_base = float4.base_type.get()!!.as(TypeExpr);
	test::eq(float4_base.type_kind, TypeExprKind.TYPE_VECTOR);
	test::eq(float4_base.array.simd.get()!!.as(AttributeDecl).attribute_kind, AttributeKind.SIMD);
	test::eq(float4_base.array.len_expr.get()!!.kind, NodeKind.LITERAL_EXPR);

	TypedefDecl* enum_set = mod.nodes[7].as(TypedefDecl);
	test::eq(enum_set.name.text(), "EnumSet");
	test::eq(enum_set.interfaces.len, 1);
	TypeExpr* interface_type = enum_set.interfaces[0].as(TypeExpr);
	test::eq(interface_type.unresolved.name.text(), "Printable");
	TypeExpr* enum_set_base = enum_set.base_type.get()!!.as(TypeExpr);
	test::eq(enum_set_base.unresolved.name.text(), "uint");

	TypedefDecl* option = mod.nodes[8].as(TypedefDecl);
	test::eq(option.name.text(), "Option");
	GenericDecl* option_generics = option.generics.get()!!.as(GenericDecl);
	test::eq(option_generics.params.len, 1);
	TypeExpr* option_generic_param = option_generics.params[0].as(TypeExpr);
	test::eq(option_generic_param.unresolved.name.text(), "Type");
	TypeExpr* option_base = option.base_type.get()!!.as(TypeExpr);
	test::eq(option_base.type_kind, TypeExprKind.TYPE_POINTER);
	TypeExpr* option_inner = option_base.modify.base.as(TypeExpr);
	test::eq(option_inner.unresolved.name.text(), "Type");
}

fn void generic_typedef_with_interfaces_parse()
{
	String source_code = `module hello;
		import std::io;
		struct Boo <Type> { Type x; }
		typedef Foo (Printable) <Type> = Boo{Type};
		typedef Bar (Printable) <Type> = int;
		fn void main() { Foo{int} a; Bar{int} b; }
	`;

	AnalyzerContext* context = context::create(tmem);
	test::eq(context::process(context, source_code, "test"), true);
	Module* mod = context.modules.get("hello")!!;

	foreach (i, String name : { "Foo", "Bar" })
	{
		TypedefDecl* td = mod.nodes[i + 3].as(TypedefDecl);
		test::eq(td.flags.has_error, false);
		test::eq(td.name.text(), name);
		test::eq(td.interfaces.len, 1);
		test::eq(td.interfaces[0].as(TypeExpr).unresolved.name.text(), "Printable");
		GenericDecl* generics = td.generics.get()!!.as(GenericDecl);
		test::eq(generics.params.len, 1);
		test::eq(generics.params[0].as(TypeExpr).unresolved.name.text(), "Type");
		test::eq(td.base_type.get()!!.kind, NodeKind.TYPE_EXPR);
	}
}

fn void bitstruct_member_attributes_parse()
{
	String source_code = `module hello;
		bitstruct Flags : int
		{
			bool a @tag("foo", "a");
		}
		bitstruct Bits : int
		{
			int b : 1..2 @tag("foo", "b");
		}
	`;

	AnalyzerContext* context = context::create(tmem);
	test::eq(context::process(context, source_code, "test"), true);
	Module* mod = context.modules.get("hello")!!;

	foreach (int i : { 1, 2 })
	{
		StructDecl* bits = mod.nodes[i].as(StructDecl);
		test::eq(bits.fields[0].as(VarDecl).attributes.len, 1);
	}
}

fn void featdef_declarations_parse()
{
	String source_code = `module hello;
		$featdef PLAIN;
		$featdef ON default true;
		$featdef OFF default false;
		<* Both on *>
		$featdef BOTH = ON & !OFF;
	`;

	AnalyzerContext* context = context::create(tmem);
	test::eq(context::process(context, source_code, "test"), true);
	Module* mod = context.modules.get("hello")!!;

	String[] names = { "PLAIN", "ON", "OFF", "BOTH" };
	bool[] defaults = { false, true, false, false };
	foreach (i, name : names)
	{
		FeatdefDecl* fd = mod.nodes[i + 1].as(FeatdefDecl);
		test::eq(fd.flags.has_error, false);
		test::eq(fd.name.text(), name);
		test::eq(fd.default_on, defaults[i]);
		test::eq(@ok(fd.value.get()), i == 3);
	}
	FeatdefDecl* both = mod.nodes[4].as(FeatdefDecl);
	test::eq(both.contract.get()!!.kind, NodeKind.CONTRACT_DECL);
	test::eq(both.value.get()!!.kind, NodeKind.BINARY_EXPR);
}

fn void function_pointer_types_are_alias_only()
{
	String source_code = `module hello;
		alias CallbackDefault = fn void(int value = 0);
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	AliasDecl* alias_decl  = mod.nodes[1].as(AliasDecl);
	TypeExpr* alias_target = alias_decl.target.get()!!.as(TypeExpr);
	test::eq(alias_target.type_kind, TypeExprKind.TYPE_FUNCTION);
	test::eq(alias_target.func.params.len, 1);
	VarDecl* alias_param = alias_target.func.params[0].as(VarDecl);
	test::eq(alias_param.init_expr.get()!!.kind, NodeKind.LITERAL_EXPR);
}

fn void global_var_const()
{
	String source_code = `
		module hello;

		const int[4]* FOO = null;
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	Node* target_node = mod.nodes[1];
	VarDecl* decl     = target_node.as(VarDecl);
	test::eq(decl.var_kind, VarDeclKind.VAR_GLOBAL);
	test::eq(decl.type.get()!!.kind, NodeKind.TYPE_EXPR);
	TypeExpr* type_data = decl.type.get()!!.as(TypeExpr);
}

fn void global_var_multi_decl()
{
	String source_code = `
		module hello;

		int foo, bar, z;
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	Node* target_node = mod.nodes[1];
	VarDecl* decl     = target_node.as(VarDecl);
	test::eq(decl.var_kind, VarDeclKind.VAR_GLOBAL);
	test::eq(decl.type.get()!!.kind, NodeKind.TYPE_EXPR);
	test::eq(decl.name.text(), "foo");
	test::eq(decl.init_expr, null);
	test::eq(decl.type.get()!!.as(TypeExpr).unresolved.name.get()!!.text, "int");

	test::ne(decl.next, null);
	VarDecl* decl_2 = decl.next.as(VarDecl);
	test::eq(decl_2.name.text(), "bar");
	test::eq(decl_2.init_expr, null);
	test::eq(decl_2.type.get()!!.as(TypeExpr).unresolved.name.get()!!.text, "int");

	test::ne(decl_2.next, null);
	VarDecl* decl_3 = decl_2.next.as(VarDecl);
	test::eq(decl_3.name.text(), "z");
	test::eq(decl_3.next, null);
	test::eq(decl_3.init_expr, null);
	test::eq(decl_3.type.get()!!.as(TypeExpr).unresolved.name.get()!!.text, "int");
}

fn void global_var()
{
	String source_code = `
		module hello;

		int[4] foo;
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	Node* target_node = mod.nodes[1];
	VarDecl* decl     = target_node.as(VarDecl);
	test::eq(decl.var_kind, VarDeclKind.VAR_GLOBAL);
	test::eq(decl.type.get()!!.kind, NodeKind.TYPE_EXPR);
	TypeExpr* type_data = decl.type.get()!!.as(TypeExpr);
}

fn void global_var_tlocal()
{
	String source_code = `
		module hello;

		tlocal int foo = 1;
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	Node* target_node = mod.nodes[1];
	VarDecl* decl     = target_node.as(VarDecl);
	test::eq(decl.var_kind, VarDeclKind.VAR_GLOBAL);
	test::eq(decl.type.get()!!.kind, NodeKind.TYPE_EXPR);
	TypeExpr* type_data = decl.type.get()!!.as(TypeExpr);
}

fn void global_var_extern()
{
	String source_code = `
		module hello;

		extern int foo;
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	Node* target_node = mod.nodes[1];
	VarDecl* decl     = target_node.as(VarDecl);
	test::eq(decl.var_kind, VarDeclKind.VAR_GLOBAL);
	test::eq(decl.type.get()!!.kind, NodeKind.TYPE_EXPR);
	TypeExpr* type_data = decl.type.get()!!.as(TypeExpr);
}

fn void expand()
{
	String source_code = `
		module hello;

		$expand("fn void foo();");
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	Node* target_node    = mod.nodes[1];
	CtExpandDecl* decl   = target_node.as(CtExpandDecl);
	LiteralExpr* literal = decl.expr.as(LiteralExpr);
	test::eq(literal.string, "fn void foo();");
}

fn void struct_decl()
{
	String source_code = `
		module hello;
		import std::io;

		struct Bar { int x; }

		<*
		*>
		struct Foo (Printable) <Type> @local
		{
			<*
				Comment
			*>
			inline Bar b;
			int a;

			struct sub
			{
				int sub_a;

				union sub_union
				{
					int faf;
					float faf_f;
				}
			}

			struct
			{
				int anon_x;
				int anon_y;
			}

			union
			{
				int as_int;
				float as_float;
				char[4] as_bytes;
			}

			bitstruct bits : char
			{
				bool a : 0;
				bool b : 1;
				bool c : 2;
			}
		}

		fn usz? Foo.to_format(&self, Formatter* f) @dynamic => f.print("Foo");
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	StructDecl* head = null;
	foreach (n : mod.nodes)
	{
		if (n && n.kind == STRUCT_DECL && n.as(StructDecl).name.is("Foo")) head = n.as(StructDecl);
	}
	test::ne(head, null);

	// b, a, sub, anonymous struct, anonymous union, bits
	test::eq(head.fields.len, 6);
	test::eq(head.fields[0].as(VarDecl).var_flags.is_inline, true);

	StructDecl* sub = head.fields[2].as(StructDecl);
	test::eq(sub.name.text(), "sub");
	test::eq(sub.is_union, false);
	test::eq(sub.fields.len, 2);
	StructDecl* sub_union = sub.fields[1].as(StructDecl);
	test::eq(sub_union.is_union, true);
	test::eq(sub_union.fields.len, 2);

	StructDecl* anon_struct = head.fields[3].as(StructDecl);
	test::eq(anon_struct.is_union, false);
	test::eq(anon_struct.fields.len, 2);

	StructDecl* anon_union = head.fields[4].as(StructDecl);
	test::eq(anon_union.is_union, true);
	test::eq(anon_union.fields.len, 3);

	StructDecl* bits = head.fields[5].as(StructDecl);
	test::eq(bits.is_bitstruct, true);
	test::eq(bits.fields.len, 3);
	test::eq(parser_tests::count_kind(mod, MODULE_DECL), 1);
	test::eq(parser_tests::count_kind(mod, STRUCT_DECL), 2);
}

fn void bitstruct_decl()
{
	String source_code = `
		module hello;

		<*
		*>
		bitstruct Foo : char[4] @bigendian
		{
			ushort v : 0..15;
		}

		bitstruct Bar : short
		{
			int a : 0..2; // Exact bit ranges, bits 0-2
			uint b : 3..6;
			MyEnum c : 7..13;
		}
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	Node* target_node = mod.nodes[2];
	StructDecl* head  = target_node.as(StructDecl);
	test::eq(parser_tests::count_kind(mod, MODULE_DECL), 1);
	test::eq(parser_tests::count_kind(mod, STRUCT_DECL), 2);
}

fn void union_decl()
{
	String source_code = `
		module hello;

		union Foo
		{
			int a;
			Foo b;

			struct bar
			{
				int x;
				int y;
			}

			struct baz
			{
				int z;
				int w;
			}
		}
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	Node* target_node = mod.nodes[1];

	test::eq(parser_tests::count_kind(mod, MODULE_DECL), 1);
	test::eq(parser_tests::count_kind(mod, STRUCT_DECL), 1);
}

fn void faultdef_decl()
{
	String source_code = `
		module hello;

		<*
		 My Faultdef
		*>
		faultdef ERROR, FOO, BAR;
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	Node* target_node = mod.nodes[1];

	test::eq(parser_tests::count_kind(mod, MODULE_DECL), 1);
	test::eq(parser_tests::count_kind(mod, FAULTDEF_DECL), 1);
}

fn void faultset_decl()
{
	String source_code = `
		module hello;

		excuse
		{
			RESULT_ERROR,
			RESULT_OK
		}

		excuse NAMED_ONE, NAMED_TWO;

		faultdef SINGLE;
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test_faultset.c3");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	test::eq(parser_tests::count_kind(mod, MODULE_DECL), 1);
	test::eq(parser_tests::count_kind(mod, FAULTDEF_DECL), 3);

	FaultdefDecl* fd1 = mod.nodes[1].as(FaultdefDecl);
	test::eq(fd1.faults.len, 2);
	test::eq(fd1.faults[0].as(FaultDecl).name.text(), "RESULT_ERROR");
	test::eq(fd1.faults[1].as(FaultDecl).name.text(), "RESULT_OK");

	FaultdefDecl* fd2 = mod.nodes[2].as(FaultdefDecl);
	test::eq(fd2.faults.len, 2);
	test::eq(fd2.faults[0].as(FaultDecl).name.text(), "NAMED_ONE");
	test::eq(fd2.faults[1].as(FaultDecl).name.text(), "NAMED_TWO");

	FaultdefDecl* fd3 = mod.nodes[3].as(FaultdefDecl);
	test::eq(fd3.faults.len, 1);
	test::eq(fd3.faults[0].as(FaultDecl).name.text(), "SINGLE");
}

fn void interface_decl()
{
	String source_code = `
		module hello;

		interface MyInterface : Foo, Bar @local
		{
			fn void foo() @optional;
			fn bool bar(int a);
		}
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	Node* target_node = mod.nodes[1];

	test::eq(parser_tests::count_kind(mod, MODULE_DECL), 1);
	test::eq(parser_tests::count_kind(mod, INTERFACE_DECL), 1);
}

fn void generic_interface_decl()
{
	String source_code = `module hello;
		interface Getter <Type>
		{
			fn Type get();
		}
	`;

	AnalyzerContext* context = context::create(tmem);
	test::eq(context::process(context, source_code, "test"), true);
	Module* mod = context.modules.get("hello")!!;

	InterfaceDecl* getter = mod.nodes[1].as(InterfaceDecl);
	test::eq(getter.flags.has_error, false);
	test::eq(getter.name.text(), "Getter");
	GenericDecl* generics = getter.generics.get()!!.as(GenericDecl);
	test::eq(generics.params.len, 1);
	test::eq(generics.params[0].as(TypeExpr).unresolved.name.text(), "Type");
	test::eq(getter.methods.len, 1);
}

fn void attrdef_decl()
{
	String source_code = `
		module hello;

		attrdef @MyAttribute       = @noreturn, @inline;
		attrdef @MyCname(x)        = @cname(x);
		attrdef @TagFoo(value)     = @tag("foo", value);
		attrdef @MyAttributeEmpty;
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	Node* target_node = mod.nodes[1];

	test::eq(parser_tests::count_kind(mod, MODULE_DECL), 1);
	test::eq(parser_tests::count_kind(mod, ATTRDEF_DECL), 4);
}

fn void ct_assert_decl()
{
	String source_code = `
		module hello;

		$assert 2 == 2;
		$assert @bar() == MY_CONST;
		$assert 98 == -2 : "no no";
		$assert 98 == -2 : @sprintf("no %s", @bar());
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	Node* target_node = mod.nodes[1];

	test::eq(parser_tests::count_kind(mod, MODULE_DECL), 1);
	test::eq(parser_tests::count_kind(mod, CT_ASSERT_DECL), 4);
}

fn void param_inline_fn_type_and_sigils()
{
	String source_code = `
		module hello;
		alias Callback = fn void(int a, double b);
		fn void register_callback(Callback cb, void* user_data) {}
		struct Type { int x; }
		fn void Type.by_ref_param(&self) {}
		macro void @for_each(#type, $count; @body(idx, elem)) {}
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;

	AliasDecl* cb_alias = mod.nodes[1].as(AliasDecl);
	test::eq(cb_alias.name.text(), "Callback");
	test::eq(cb_alias.target.get()!!.as(TypeExpr).type_kind, TypeExprKind.TYPE_FUNCTION);

	FnDecl* fn_cb = mod.nodes[2].as(FnDecl);
	test::eq(fn_cb.params.len, 2);
	VarDecl* cb_param = fn_cb.params[0].as(VarDecl);
	test::eq(cb_param.name.text(), "cb");
	test::eq(cb_param.type.get()!!.as(TypeExpr).unresolved.name.get()!!.text, "Callback");

	FnDecl* fn_ref = mod.nodes[4].as(FnDecl);
	VarDecl* ref_param = fn_ref.params[0].as(VarDecl);
	test::eq(ref_param.var_flags.is_ref, true);

	MacroDecl* mac = mod.nodes[5].as(MacroDecl);
	test::eq(mac.params.len, 2);
	VarDecl* param0 = mac.params[0].as(VarDecl);
	test::eq(param0.var_kind, VarDeclKind.VAR_PARAM_EXPR);
	test::eq(param0.name.text(), "#type");

	VarDecl* param1 = mac.params[1].as(VarDecl);
	test::eq(param1.var_kind, VarDeclKind.VAR_PARAM_CT);
	test::eq(param1.name.text(), "$count");
}


fn void test_faultdef_and_excuse_block_syntax() @test
{
	String source_code = `
		module hello;

		excuse {
			POOL_SHUTDOWN,
			POOL_SPAWN_FAILED
		}

		faultdef {
			ERR_TIMEOUT,
			ERR_IO
		}

		excuse {
			CLOSED,
			EOF
		};

		fn void? run() {
			return POOL_SHUTDOWN~;
		}
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test_excuse_block.c3");
	test::eq(success, true);

	Module* mod = context.modules.get("hello")!!;
	test::eq(parser_tests::count_kind(mod, MODULE_DECL), 1);
	test::eq(parser_tests::count_kind(mod, FAULTDEF_DECL), 3);
	test::eq(parser_tests::count_kind(mod, FN_DECL), 1);

	// 1. excuse { ... } block without semicolon
	FaultdefDecl* fd1 = mod.nodes[1].as(FaultdefDecl);
	test::eq(fd1.faults.len, 2);
	test::eq(fd1.faults[0].as(FaultDecl).name.text(), "POOL_SHUTDOWN");
	test::eq(fd1.faults[1].as(FaultDecl).name.text(), "POOL_SPAWN_FAILED");

	// 2. faultdef { ... } block without semicolon
	FaultdefDecl* fd2 = mod.nodes[2].as(FaultdefDecl);
	test::eq(fd2.faults.len, 2);
	test::eq(fd2.faults[0].as(FaultDecl).name.text(), "ERR_TIMEOUT");
	test::eq(fd2.faults[1].as(FaultDecl).name.text(), "ERR_IO");

	// 3. excuse { ... }; block with semicolon
	FaultdefDecl* fd3 = mod.nodes[3].as(FaultdefDecl);
	test::eq(fd3.faults.len, 2);
	test::eq(fd3.faults[0].as(FaultDecl).name.text(), "CLOSED");
	test::eq(fd3.faults[1].as(FaultDecl).name.text(), "EOF");
}

<*
 Verifies that lowercase identifier inside `excuse { ... }` or `faultdef { ... }`
 correctly registers a syntax error and produces an LSP diagnostic.
*>
fn void test_invalid_fault_name_in_block_emits_error() @test
{
	String source_code = `
		module hello;
		excuse { asdasd };
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test_err.c3");
	test::eq(success, false);
}

<*
 Verifies that invalid tokens or illegal function pointer field signatures
 inside a struct do not stall the parser in an infinite loop.
*>
fn void test_struct_with_invalid_field_does_not_infinite_loop() @test
{
	String source_code = `
		module hello;

		struct Sqlite3ApiRoutines
		{
			void (*xFunc)(void*);
			fn void() callback;
			int valid_field;
		}
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test_bad_struct.c3");
	test::eq(success, false);

	Module* mod = context.modules.get("hello")!!;
	test::eq(parser_tests::count_kind(mod, STRUCT_DECL), 1);
}

fn void test_core_substruct_hierarchical_fields_and_lookup() @test
{
	String source_code = `
		module test_core_substruct;

		struct Parent {
			int root_field;

			struct inner {
				int inner_field;
			}

			union {
				int anon_u_int;
				float anon_u_float;
			}
		}
	`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test_core_substruct.c3");
	test::eq(success, true);

	Module* mod = context.modules.get("test_core_substruct")!!;
	StructDecl* parent = null;
	foreach (node : mod.nodes)
	{
		if (node && node.kind == STRUCT_DECL && (node.as(StructDecl).name.get().text ?? "") == "Parent")
		{
			parent = node.as(StructDecl);
			break;
		}
	}
	assert(parent != null);

	// 1. Parent.fields must contain direct member fields and sub-struct declarations
	test::eq(parent.fields.len, 3);
	test::eq(parent.fields[0].kind, NodeKind.VAR_DECL);
	test::eq(parent.fields[0].as(VarDecl).name.text(), "root_field");

	test::eq(parent.fields[1].kind, NodeKind.STRUCT_DECL);
	test::eq(parent.fields[1].as(StructDecl).name.text(), "inner");

	test::eq(parent.fields[2].kind, NodeKind.STRUCT_DECL);
	test::eq(parent.fields[2].as(StructDecl).name, null); // Anonymous union

	// 2. Member lookup on Parent
	Node* root_mem = cursor::find_member_in_type((Node*)parent, "root_field")!!;
	test::eq(root_mem.kind, NodeKind.VAR_DECL);

	Node* inner_mem = cursor::find_member_in_type((Node*)parent, "inner")!!;
	test::eq(inner_mem.kind, NodeKind.STRUCT_DECL);

	Node* anon_mem = cursor::find_member_in_type((Node*)parent, "anon_u_int")!!;
	test::eq(anon_mem.kind, NodeKind.VAR_DECL);

	// 3. Named sub-struct fields must NOT leak into Parent
	assert(!@ok(cursor::find_member_in_type((Node*)parent, "inner_field")));

	// 4. Member lookup on inner sub-struct
	Node* sub_mem = cursor::find_member_in_type(inner_mem, "inner_field")!!;
	test::eq(sub_mem.kind, NodeKind.VAR_DECL);
	test::eq(sub_mem.as(VarDecl).name.text(), "inner_field");
}

fn void path_prefixed_method_declarations() @test
{
	String source_code = `
		module lala;

		struct GfxSurface { int id; }

		fn GfxSurface std::gfx::GfxSurface.do_something1(self) => self;
		fn GfxSurface gfx::GfxSurface.do_something2(self) => self;
		fn GfxSurface GfxSurface.do_something3(self) => self;
		macro GfxSurface std::gfx::GfxSurface.do_macro(self) => self;
	`;
	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test_prefixed_methods.c3");
	test::eq(success, true);

	Module* mod = context.modules.get("lala")!!;
	test::eq(parser_tests::count_kind(mod, FN_DECL), 3);
	test::eq(parser_tests::count_kind(mod, MACRO_DECL), 1);

	FnDecl* fn1 = mod.nodes[2].as(FnDecl);
	test::eq(fn1.name.text(), "do_something1");
	test::ne(fn1.associated_type, null);
	test::eq(cursor::spelling(fn1.associated_type.get()!!, tmem), "std::gfx::GfxSurface");
	test::eq(cursor::raw_type_identifier(fn1.associated_type.get()!!)!!, "GfxSurface");

	FnDecl* fn2 = mod.nodes[3].as(FnDecl);
	test::eq(fn2.name.text(), "do_something2");
	test::ne(fn2.associated_type, null);
	test::eq(cursor::spelling(fn2.associated_type.get()!!, tmem), "gfx::GfxSurface");
	test::eq(cursor::raw_type_identifier(fn2.associated_type.get()!!)!!, "GfxSurface");

	FnDecl* fn3 = mod.nodes[4].as(FnDecl);
	test::eq(fn3.name.text(), "do_something3");
	test::ne(fn3.associated_type, null);
	test::eq(cursor::spelling(fn3.associated_type.get()!!, tmem), "GfxSurface");

	MacroDecl* mac = mod.nodes[5].as(MacroDecl);
	test::eq(mac.name.text(), "do_macro");
	assert(@ok(mac.associated_type.get()));
	test::eq(cursor::spelling(mac.associated_type.get()!!, tmem), "std::gfx::GfxSurface");
}

fn void unfinished_enum_body()
{
	String source_code = `
		module hello;
		enum Foo { A,
		fn void foo() {}
	`;

	AnalyzerContext* context = context::create(tmem);
	context::process(context, source_code, "test");
	test::eq(@ok(context.registry.functions.get("hello::foo")), true);
}

fn void enum_body_with_decl_keyword()
{
	String source_code = `
		module hello;
		enum Foo { A, const }
	`;

	AnalyzerContext* context = context::create(tmem);
	context::process(context, source_code, "test");
	test::eq(@ok(context.registry.types.get("hello::Foo")), true);
}

fn void test_shebang_and_top_level_ct_echo() @test
{
	String source_code = `#!/usr/bin/env c3c
module test_shebang;

$echo "Testing top-level echo";

fn void main() {}
`;

	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test_shebang.c3");
	test::eq(success, true);
}

fn void test_alias_of_simd_vector() @test
{
	String source_code = `
		module test_alias_attrs;
		alias Vec4 = int[<4>] @simd;
	`;
	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test_alias_attrs.c3");
	test::eq(success, true);

	Module* mod = context.modules.get("test_alias_attrs")!!;
	AliasDecl* ad = mod.nodes[1].as(AliasDecl);
	test::eq(ad.attributes.len, 0);
	TypeExpr* vec = ad.target.get()!!.as(TypeExpr);
	test::eq(vec.array.simd.get()!!.as(AttributeDecl).attribute_kind, AttributeKind.SIMD);
}

fn void test_import_with_per_item_attributes() @test
{
	String source_code = `
		module test_import_attrs;
		import std::gfx::x11 @public, std::gfx::egl @public, std::gfx::gl @public;
	`;
	AnalyzerContext* context = context::create(tmem);
	bool success = context::process(context, source_code, "test_import_attrs.c3");
	test::eq(success, true);

	Module* mod = context.modules.get("test_import_attrs")!!;
	ImportDecl* imp = mod.nodes[1].as(ImportDecl);
	test::eq(imp.paths.len, 3);
	foreach (p : imp.paths)
	{
		test::eq(p.as(PathExpr).attributes.len, 1);
		test::eq(cursor::has_attribute(p, AttributeKind.PUBLIC, null), true);
	}
}