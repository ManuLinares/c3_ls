module analyzer::core::ast;

import analyzer::lexer, analyzer::core::constants;

<*
 Shared start of declarations, holding the name, generics and attributes of those that have them; see `NodeKind.has_decl_header`.
 - `generics`: generic_decl | null
*>
struct DeclHeader
{
	inline Node node;
	NullableIdent name;
	NullableNode generics;
	NodeArray attributes;
}

struct ContractParam
{
	inline Node node;
	NullableIdent ident;
	NullableIdent description;
	InOutModifier modifier;
	bool by_ref;
}

struct ContractDecl
{
	inline Node node;
	NodeArray requires;
	NodeArray ensures;
	NodeArray returns;
	NodeArray params;  // ContractParam
	NullableIdent comment;
	NullableNode return_desc;  // ident_expr
	NullableNode deprecated;
	bool is_pure;
}

struct ModuleDecl
{
	inline DeclHeader header;
	NullableNode path;
	NullableNode contract;
}

struct ImportDecl
{
	inline DeclHeader header;
	NodeArray paths;
}

<*
 AliasDecl represents the three C3 alias forms:
- TYPE_ALIAS: a TYPE_IDENT name with a type expression target.
- MODULE_ALIAS: an IDENT name whose target is a module path after '=' 'module'.
- IDENT_ALIAS: an IDENT, CONST_IDENT, or AT_IDENT name whose target path ends
  in the same token kind.

Fields:
- name_kind: The token kind used by the alias name.
- alias_kind: Which alias form was parsed.
- target: TYPE_EXPR for TYPE_ALIAS, PATH_EXPR for MODULE_ALIAS and IDENT_ALIAS.
*>
struct AliasDecl
{
	inline DeclHeader header;
	NullableNode contract;
	TokenKind name_kind;
	AliasDeclKind alias_kind;
	NullableNode target;
}

<*
 TypedefDecl represents a C3 distinct type declaration.

 Fields:
- base_type: The underlying TYPE_EXPR this distinct type is based on.
- interfaces: Optional interface type list after the typedef name.
- is_inline: True when the declaration uses '= inline type'.
*>
struct TypedefDecl
{
	inline DeclHeader header;
	NullableNode contract;
	NullableNode base_type;
	NodeArray interfaces;
	bool is_inline;
}

struct FnDecl
{
	inline DeclHeader header;
	NullableNode associated_type;
	Node* ret_type;
	NullableNode body;
	NullableNode contract;
	NodeArray params;
}

struct MacroDecl
{
	inline DeclHeader header;
	NullableNode associated_type;
	NullableNode ret_type;
	NullableNode body;
	NullableNode contract;
	NullableNode body_params;
	NodeArray params;
}

<*
 VarDecl: represents (Global, Local, Field) variables
- type: type_expr if has type
- init_expr: if has initializer or if `VAR_BITFIELD` might be range start
- bit_end: for `VAR_BITFIELD` end bit range
- next: Var_decl if chained (e.g. int a, b, c; )
*>
struct VarDecl
{
	inline DeclHeader header;
	VarDeclKind var_kind;
	VarDeclFlags var_flags;
	NullableNode contract;
	NullableNode type;
	NullableNode init_expr;
	NullableNode bit_end;
	NullableNode assoc_values;  // enum variant associated values: VARIANT{expr, ...}
	Node* next;
}

struct EnumDecl
{
	inline DeclHeader header;
	NullableNode contract;
	NodeArray interfaces;  // optional implemented interfaces: "(" type ("," type)* ")"
	bool is_constdef;
	bool is_inline_backing;
	NullableNode backing_type;
	NodeArray assoc_params;  // optional enum_param_list inside ":"
	NodeArray variants;
}

struct AttributeDecl
{
	inline Node node;
	NullableNode path;
	NullableIdent name;
	NodeArray exprs;
	AttributeKind attribute_kind;
}

struct CtExpandDecl
{
	inline DeclHeader header;
	Node* expr;
}

<*
 StructDecl is both for structs & unions `is_union`
*>
struct StructDecl
{
	inline DeclHeader header;
	NullableNode contract;
	NodeArray interfaces;
	NodeArray fields;
	NullableNode type;
	bool is_union;
	bool is_bitstruct;
}

struct FaultDecl
{
	inline DeclHeader header;
	NullableNode contract;
}

struct FaultdefDecl
{
	inline Node node;
	NullableNode contract;
	NodeArray faults;
}

<*
 - interfaces: parent interfaces
*>
struct InterfaceDecl
{
	inline DeclHeader header;
	NullableNode contract;
	NodeArray interfaces;
	NodeArray methods;
}

<*
 - `defined_attributes` the attributes after the '='
*>
struct AttrdefDecl
{
	inline DeclHeader header;
	NodeArray params;
	NodeArray defined_attributes;
}

<*
 `$featdef NAME;`, `$featdef NAME default true;` or `$featdef NAME = A & !B;`.
 - `value`: the feature expression of a derived feature, or null
*>
struct FeatdefDecl
{
	inline DeclHeader header;
	NullableNode contract;
	NullableNode value;
	bool default_on;
}

struct CtAssertDecl
{
	inline Node node;
	Node* stmt;
}

<*
 A top-level `$include(...)` or `$exec(...)`, which compiles a file's text or a command's output in place.
*>
struct CtIncludeDecl
{
	inline Node node;
	NodeArray args;
}

struct GenericDecl
{
	inline Node node;
	NodeArray params;
}

struct BodyParamDecl
{
	inline Node node;
	NodeArray params;
}
