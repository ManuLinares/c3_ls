module lsp::bindgen;

import std;

<*
 Emits preprocessor constants as C3 const declarations.
 @param sb : "String buffer accumulator."
 @param tu : "Parsed translation unit."
*>
fn void emit_constants(DString* sb, CTranslationUnit* tu) @local
{
	if (tu.constants.len() == 0)
	{
		return;
	}

	sb.append("// Constants\n");
	foreach (c : tu.constants)
	{
		if (c.c3_type.len > 0)
		{
			sb.appendf("const %s %s = %s;\n", c.c3_type, c.name, c.value);
		}
		else
		{
			sb.appendf("const %s = %s;\n", c.name, c.value);
		}
	}
	sb.append_char('\n');
}

<*
 Emits typedefs and function pointer callbacks as C3 alias declarations.
 Expects `cleanup_typedef_conflicts` to have run.
 @param sb : "String buffer accumulator."
 @param tu : "Parsed translation unit."
*>
fn void emit_typedefs(DString* sb, CTranslationUnit* tu) @local
{
	if (tu.typedefs.len() == 0)
	{
		return;
	}

	sb.append("// Type Aliases & Callbacks\n");
	foreach (td : tu.typedefs)
	{
		sb.appendf(td.is_simd ? "typedef %s = %s @simd;\n" : "alias %s = %s;\n", td.c3_name, td.underlying_c3);
	}
	sb.append_char('\n');
}

<*
 Emits C enums conforming to vendor guidelines:
 - Sequential 0-started enums emit as 'enum Name { ... }'
 - Non-sequential or bitflag enums emit as 'constdef Name : int { ... }'
 @param sb : "String buffer accumulator."
 @param tu : "Parsed translation unit."
*>
fn void emit_enums(DString* sb, CTranslationUnit* tu) @local
{
	if (tu.enums.len() == 0)
	{
		return;
	}

	HashSet{String} seen_enum_type_names;
	seen_enum_type_names.tinit();

	foreach (e : tu.enums)
	{
		String e_name = deduplicate_name(&seen_enum_type_names, e.c3_name, tmem);

		if (e.variants.len() == 0)
		{
			sb.appendf("typedef %s = int;\n\n", e_name);
			continue;
		}

		HashSet{String} seen_var_names;
		seen_var_names.tinit();

		if (e.is_constdef)
		{
			sb.appendf("constdef %s : %s%s\n{\n", e_name, e.is_inline ? "inline " : "", e.backing_type);
			foreach (i, v : e.variants)
			{
				String vname = deduplicate_name(&seen_var_names, v.c3_name, tmem);

				if (e.backing_type == "uint" && v.value > int::max)
				{
					sb.appendf("\t%s = %du", vname, (uint)v.value);
				}
				else if (e.backing_type == "ulong" && v.value > int::max)
				{
					sb.appendf("\t%s = %dUL", vname, (ulong)v.value);
				}
				else if (e.backing_type == "long" && (v.value > int::max || v.value < int::min))
				{
					sb.appendf("\t%s = %dL", vname, v.value);
				}
				else
				{
					sb.appendf("\t%s = %d", vname, v.value);
				}

				if (i + 1 < e.variants.len())
				{
					sb.append_char(',');
				}
				sb.append_char('\n');
			}
			sb.append("}\n\n");
		}
		else
		{
			sb.appendf("enum %s\n{\n", e_name);
			foreach (i, v : e.variants)
			{
				String vname = deduplicate_name(&seen_var_names, v.c3_name, tmem);

				sb.appendf("\t%s", vname);
				if (i + 1 < e.variants.len())
				{
					sb.append_char(',');
				}
				sb.append_char('\n');
			}
			sb.append("}\n\n");
		}
	}
}

fn String extract_base_type_ident(String type_str) @local
{
	String s = type_str.trim();
	if (try idx = s.index_of_char('['))
	{
		s = s[:idx];
	}
	s = s.trim_right("*& \t");
	return s.trim();
}

fn CStruct*? find_struct_by_name(CTranslationUnit* tu, String name) @local
{
	foreach (&st : tu.structs)
	{
		if (st.c3_name == name || st.c_name == name)
		{
			return st;
		}
	}
	foreach (&td : tu.typedefs)
	{
		if (td.c3_name == name)
		{
			if (td.is_func_ptr || td.underlying_c3.contains("*") || td.underlying_c3.contains("["))
			{
				return NOT_FOUND~;
			}
			return find_struct_by_name(tu, extract_base_type_ident(td.underlying_c3));
		}
	}
	return NOT_FOUND~;
}

<*
 The struct holding the flexible array member that `st` ends with, following by-value last fields.
 @param [&in] st : "Struct to inspect."
*>
fn CStruct*? fam_owner(CTranslationUnit* tu, CStruct* st) @local
{
	if (st.is_union || st.is_opaque || st.fields.len() == 0) return NOT_FOUND~;
	CField last_f = st.fields.get(st.fields.len() - 1);
	if (last_f.c3_type.ends_with("[*]")) return st;
	if (last_f.c3_type.contains("*") || last_f.c3_type.contains("[")) return NOT_FOUND~;
	CStruct* sub = find_struct_by_name(tu, extract_base_type_ident(last_f.c3_type))!;
	if (sub == st) return NOT_FOUND~;
	return fam_owner(tu, sub);
}

<*
 Prevents C3 compile errors by sanitizing arrays of structs containing flexible array members.
*>
fn void sanitize_fam_arrays(Allocator allocator, CTranslationUnit* tu) @local
{
	foreach (&st : tu.structs)
	{
		if (st.is_union || st.is_opaque)
		{
			continue;
		}

		sz non_fam_count = 0;
		foreach (&f : st.fields)
		{
			if (!f.c3_type.ends_with("[*]"))
			{
				non_fam_count++;
			}
		}

		if (non_fam_count == 0)
		{
			st.is_opaque = true;
			st.fields.clear();
			continue;
		}

		if (st.fields.len() <= 1)
		{
			continue;
		}

		sz write_idx = 0;
		sz total_fields = st.fields.len();
		for (sz j = 0; j < total_fields; j++)
		{
			CField f = st.fields.get(j);
			bool is_fam = f.c3_type.ends_with("[*]");
			bool is_last = (j + 1 == total_fields);

			if (is_fam && !is_last)
			{
				continue;
			}

			if (write_idx != j)
			{
				st.fields.set(write_idx, f);
			}
			write_idx++;
		}

		while (st.fields.len() > write_idx)
		{
			st.fields.remove_last();
		}
	}

	bool fam_modified = true;
	while (fam_modified)
	{
		fam_modified = false;
		foreach (&st : tu.structs)
		{
			if (st.is_union || st.is_opaque || st.fields.len() <= 1)
			{
				continue;
			}

			foreach (&f : st.fields.array_view()[:^1])
			{
				if (!f.c3_type.contains("*") && !f.c3_type.contains("["))
				{
					String base = extract_base_type_ident(f.c3_type);
					CStruct*? sub_st = find_struct_by_name(tu, base);
					if (catch sub_st) continue;
					if (sub_st == st) continue;
					if (try owner = fam_owner(tu, sub_st))
					{
						owner.fields.remove_last();
						fam_modified = true;
					}
				}
			}
		}
	}

	HashSet{String} fam_structs;
	fam_structs.tinit();

	bool changed = true;
	while (changed)
	{
		changed = false;
		foreach (st : tu.structs)
		{
			if (st.is_union || fam_structs.contains(st.c3_name))
			{
				continue;
			}
			foreach (f : st.fields)
			{
				if (f.c3_type.ends_with("[*]"))
				{
					fam_structs.add(st.c3_name);
					changed = true;
					break;
				}
				String base = extract_base_type_ident(f.c3_type);
				if (!f.c3_type.contains("*") && !f.c3_type.contains("[") && fam_structs.contains(base))
				{
					fam_structs.add(st.c3_name);
					changed = true;
					break;
				}
			}
		}
		foreach (td : tu.typedefs)
		{
			if (!td.is_func_ptr && fam_structs.contains(td.underlying_c3))
			{
				if (fam_structs.add(td.c3_name))
				{
					changed = true;
				}
			}
		}
	}

	if (fam_structs.len() == 0)
	{
		return;
	}

	foreach (&st : tu.structs)
	{
		foreach (&f : st.fields)
		{
			String base = extract_base_type_ident(f.c3_type);
			if (fam_structs.contains(base))
			{
				if (try open_b = f.c3_type.index_of_char('['))
				{
					String before_bracket = f.c3_type[:open_b];
					if (!before_bracket.ends_with("*"))
					{
						if (f.c3_type.ends_with("[*]"))
						{
							f.c3_type = "char[*]";
						}
						else
						{
							f.c3_type = "void*";
						}
					}
				}
			}
		}
	}

	foreach (&td : tu.typedefs)
	{
		String base = extract_base_type_ident(td.underlying_c3);
		if (fam_structs.contains(base))
		{
			if (try open_b = td.underlying_c3.index_of_char('['))
			{
				String before_bracket = td.underlying_c3[:open_b];
				if (!before_bracket.ends_with("*"))
				{
					if (td.underlying_c3.ends_with("[*]"))
					{
						td.underlying_c3 = "char[*]";
					}
					else
					{
						td.underlying_c3 = "void*";
					}
				}
			}
		}
	}

	foreach (&fn_decl : tu.functions)
	{
		foreach (&p : fn_decl.params)
		{
			String base = extract_base_type_ident(p.c3_type);
			if (fam_structs.contains(base))
			{
				if (try open_b = p.c3_type.index_of_char('['))
				{
					String before_bracket = p.c3_type[:open_b];
					if (!before_bracket.ends_with("*"))
					{
						p.c3_type = string::format(allocator, "%s*", base);
					}
				}
			}
		}
	}
}

fn void record_missing_type(HashSet{String}* known, List{String}* missing, String type_str) @local
{
	String t = extract_base_type_ident(type_str);
	String name = t.trim_left("_");
	if (name.len == 0 || t.len > MAX_IDENTIFIER_LEN || !name[0].is_upper() || t.contains("(") || t.contains(" ") || is_c3_type(t))
	{
		return;
	}
	if (!known.contains(t) && known.add(t))
	{
		missing.push(t);
	}
}

<*
 Drops typedefs that cannot be emitted as aliases: identity or builtin names, keywords,
 names taken by a struct or enum, and later duplicates. Breaks self-referential handles into void*.
*>
fn void cleanup_typedef_conflicts(CTranslationUnit* tu) @local
{
	HashSet{String} taken_names;
	taken_names.tinit();
	tu.add_type_names(&taken_names, typedefs: false);

	sz kept;
	foreach (td : tu.typedefs)
	{
		if (td.c3_name == td.underlying_c3 || is_c3_type(td.c3_name) || is_c3_keyword(td.c3_name) || !taken_names.add(td.c3_name)) continue;
		tu.typedefs[kept++] = td;
	}
	while (tu.typedefs.len() > kept) tu.typedefs.remove_last();
}

fn void emit_bitfield_members(DString* sb, List{CField}* fields, sz start_idx, sz end_idx, String indent) @local
{
	HashSet{String} seen;
	seen.tinit();

	for (sz j = start_idx; j < end_idx; j++)
	{
		CField* bf = fields.get_ref(j);
		if (bf.c3_name.len == 0 || bf.bit_width <= 0)
		{
			continue;
		}
		String bfname = deduplicate_name(&seen, bf.c3_name, tmem);
		int start_bit = bf.bit_offset;
		int end_bit = bf.bit_offset + bf.bit_width - 1;
		String btype = (bf.c3_type.len > 0 && bf.c3_type != "void*") ? bf.c3_type : "uint";
		if (bf.bit_width > 8 && (btype == "char" || btype == "ichar" || btype == "bool"))
		{
			btype = (bf.bit_width > 16) ? "uint" : "ushort";
		}
		if (bf.bit_width > 16 && (btype == "ushort" || btype == "short"))
		{
			btype = "uint";
		}
		if (bf.bit_width > 32 && (btype == "uint" || btype == "int"))
		{
			btype = (btype == "int") ? "long" : "ulong";
		}
		if (bf.bit_width > 64 && (btype == "ulong" || btype == "long" || btype == "CLong" || btype == "CULong"))
		{
			btype = (btype == "long" || btype == "CLong") ? "int128" : "uint128";
		}
		sb.appendf("%s%s %s : %d..%d;\n", indent, btype, bfname, start_bit, end_bit);
	}
}

<*
 Whether two bitfields go in one bitstruct: the same storage unit under MS layout, any adjacent
 bitfields under SysV.
 @param [&in] first
 @param [&in] other
*>
fn bool shares_storage_unit(CField* first, CField* other) @local
{
	return first.storage_bits == 0 || first.storage_unit == other.storage_unit;
}

fn bool bitfields_have_overlap(List{CField}* fields, sz start_idx, sz end_idx) @local
{
	int highest_end = 0;
	for (sz j = start_idx; j < end_idx; j++)
	{
		CField* bf = fields.get_ref(j);
		if (bf.bit_width <= 0)
		{
			continue;
		}
		if (bf.bit_offset < highest_end)
		{
			return true;
		}
		int end = bf.bit_offset + bf.bit_width;
		if (end > highest_end)
		{
			highest_end = end;
		}
	}
	return false;
}

fn String get_bitfields_backing_type(List{CField}* fields, sz start_idx, sz end_idx, bool is_pure_bitfield, bool is_packed, int c_long_bits) @local
{
	int storage_bits = fields.get(start_idx).storage_bits;
	if (storage_bits > 0) return capacity_backing_type(storage_bits);
	int max_bits = 0;
	int max_cap = 0;
	for (sz j = start_idx; j < end_idx; j++)
	{
		CField* bf = fields.get_ref(j);
		if (bf.bit_width > 0)
		{
			int end = bf.bit_offset + bf.bit_width;
			if (end > max_bits)
			{
				max_bits = end;
			}
		}
		if (is_pure_bitfield && !is_packed)
		{
			int cap = type_bit_capacity(bf.c3_type, c_long_bits);
			if (cap > max_cap)
			{
				max_cap = cap;
			}
		}
	}
	if (max_bits > max_cap)
	{
		max_cap = max_bits;
	}
	return capacity_backing_type(max_cap);
}


<*
 Emits C structs and unions.
 Deduplicates field names and generates opaque declarations for missing types.
*>
fn void emit_structs(DString* sb, CTranslationUnit* tu) @local
{
	HashSet{String} known_types;
	known_types.tinit();
	tu.add_type_names(&known_types);

	List{String} missing_structs;
	missing_structs.tinit();

	foreach (&st : tu.structs)
	{
		foreach (&f : st.fields)
		{
			record_missing_type(&known_types, &missing_structs, f.c3_type);
		}
	}

	foreach (&v : tu.variables)
	{
		record_missing_type(&known_types, &missing_structs, v.c3_type);
	}

	foreach (&fn_decl : tu.functions)
	{
		record_missing_type(&known_types, &missing_structs, fn_decl.ret_type_c3);
		foreach (&p : fn_decl.params)
		{
			record_missing_type(&known_types, &missing_structs, p.c3_type);
		}
	}

	foreach (&td : tu.typedefs)
	{
		if (td.is_func_ptr)
		{
			String sig = td.underlying_c3;
			sz open = last_paren_group_open(sig)!!;
			record_missing_type(&known_types, &missing_structs, sig["fn ".len..open - 1]);
			foreach (param : split_top_level_commas(sig[open + 1..^2]))
			{
				record_missing_type(&known_types, &missing_structs, param);
			}
		}
		else
		{
			record_missing_type(&known_types, &missing_structs, td.underlying_c3);
		}
	}

	HashSet{String} seen_struct_names;
	seen_struct_names.tinit();
	tu.add_type_names(&seen_struct_names, structs: false);

	foreach (&st : tu.structs)
	{
		String st_name = capitalize_ascii(tmem, deduplicate_name(&seen_struct_names, st.c3_name, tmem));

		if (st.is_opaque || st.fields.len() == 0)
		{
			sb.appendf("typedef %s = void;\n\n", st_name);
			continue;
		}

		if (st.is_bitfield)
		{
			String backing_type = get_bitfields_backing_type(&st.fields, 0, st.fields.len(), true, st.is_packed, tu.c_long_bits);
			bool overlap = bitfields_have_overlap(&st.fields, 0, st.fields.len());
			sb.appendf("bitstruct %s : %s", st_name, backing_type);
			if (overlap)
			{
				sb.append(" @overlap");
			}
			if (st.alignment > 0)
			{
				sb.appendf(" @align(%d)", st.alignment);
			}
			else if (st.is_packed)
			{
				sb.append(" @align(1)");
			}
			sb.append("\n{\n");
			emit_bitfield_members(sb, &st.fields, 0, st.fields.len(), "\t");
			sb.append("}\n\n");
			continue;
		}

		String kind_kw = st.is_union ? "union" : "struct";
		sb.appendf("%s %s", kind_kw, st_name);
		if (st.is_packed)
		{
			sb.append(" @packed");
		}
		if (st.alignment > 0)
		{
			sb.appendf(" @align(%d)", st.alignment);
		}
		sb.append("\n{\n");

		HashSet{String} seen_field_names;
		seen_field_names.tinit();

		for (sz i = 0; i < st.fields.len(); i++)
		{
			CField* f = st.fields.get_ref(i);
			if (f.bit_width < 0)
			{
				String fname = deduplicate_name(&seen_field_names, f.c3_name, tmem);

				// Break recursive self-containment by value (including arrays of self)
				String ftype = f.c3_type;
				String base = extract_base_type_ident(ftype);
				if (base == st.c3_name)
				{
					if (try open_b = ftype.index_of_char('['))
					{
						ftype = string::format(tmem, "void*%s", ftype[open_b..]);
					}
					else
					{
						ftype = "void*";
					}
				}

				// Flexible array members are not allowed in unions by C3
				if (st.is_union && ftype.ends_with("[*]"))
				{
					ftype = string::format(tmem, "%s*", ftype[:ftype.len - 3]);
				}

				sb.appendf("\t%s %s", ftype, fname);
				if (f.alignment > 0) sb.appendf(" @align(%d)", f.alignment);
				sb.append(";\n");
				continue;
			}

			sz grp_end = i;
			while (grp_end < st.fields.len() && st.fields.get(grp_end).bit_width >= 0 && shares_storage_unit(f, st.fields.get_ref(grp_end)))
			{
				grp_end++;
			}

			String grp_backing = get_bitfields_backing_type(&st.fields, i, grp_end, false, st.is_packed, tu.c_long_bits);
			bool overlap = bitfields_have_overlap(&st.fields, i, grp_end);
			String grp_name = deduplicate_name(&seen_field_names, "bits", tmem);
			sb.appendf("\tbitstruct %s : %s", grp_name, grp_backing);
			if (overlap)
			{
				sb.append(" @overlap");
			}
			if (f.alignment > 0) sb.appendf(" @align(%d)", f.alignment);
			sb.append("\n\t{\n");
			emit_bitfield_members(sb, &st.fields, i, grp_end, "\t\t");
			sb.append("\t}\n");
			i = grp_end - 1;
		}

		sb.append("}\n\n");
	}

	foreach (ms : missing_structs)
	{
		if (seen_struct_names.add(ms))
		{
			sb.appendf("typedef %s = void;\n\n", ms);
		}
	}
}

<*
 Emits C functions as C3 extern declarations with @cname and @noalias attributes.
 @param sb : "String buffer accumulator."
 @param tu : "Parsed translation unit."
 @param seen_names : "Shared set tracking value/function names."
*>
fn void emit_functions(DString* sb, CTranslationUnit* tu, HashSet{String}* seen_names) @local
{
	if (tu.functions.len() == 0)
	{
		return;
	}

	sb.append("// Functions\n");
	foreach (fn_decl : tu.functions)
	{
		String fname = deduplicate_name(seen_names, fn_decl.c3_name, tmem);

		sb.appendf("extern fn %s %s(", fn_decl.ret_type_c3, fname);

		HashSet{String} seen_p_names;
		seen_p_names.tinit();

		foreach (i, p : fn_decl.params)
		{
			String pname = deduplicate_name(&seen_p_names, p.name, tmem);

			if (p.is_noalias && (p.c3_type.ends_with("*") || p.c3_type.ends_with("]")))
			{
				sb.appendf("%s %s @noalias", p.c3_type, pname);
			}
			else
			{
				sb.appendf("%s %s", p.c3_type, pname);
			}

			if (i + 1 < fn_decl.params.len())
			{
				sb.append(", ");
			}
		}

		if (fn_decl.is_variadic)
		{
			if (fn_decl.params.len() > 0)
			{
				sb.append(", ...");
			}
			else
			{
				sb.append("...");
			}
		}

		sb.appendf(") @cname(\"%s\");\n", fn_decl.c_name);
	}
	sb.append_char('\n');
}

<*
 Emits C global variables as C3 extern declarations.
 @param sb : "String buffer accumulator."
 @param tu : "Parsed translation unit."
 @param seen_names : "Shared set tracking value/function names."
*>
fn void emit_variables(DString* sb, CTranslationUnit* tu, HashSet{String}* seen_names) @local
{
	if (tu.variables.len() == 0)
	{
		return;
	}

	sb.append("// Global Variables\n");
	foreach (v : tu.variables)
	{
		String vname = deduplicate_name(seen_names, v.c3_name, tmem);
		sb.appendf("extern %s %s @cname(\"%s\");\n", v.c3_type, vname, v.c_name);
	}
	sb.append_char('\n');
}

<*
 Formats the complete CTranslationUnit into a C3 binding source string.
 Sanitizes the module header identifier.
 @param allocator : "Allocator used for the returned string."
 @param tu        : "Parsed translation unit containing all declarations."
 @param options   : "Bindgen configuration options."
 @return          "Generated C3 binding code."
*>
fn String emit_c3_bindings(Allocator allocator, CTranslationUnit* tu, BindgenOptions options)
{
	sanitize_fam_arrays(allocator, tu);
	cleanup_typedef_conflicts(tu);

	DString sb;
	sb.init(allocator);

	String mod_name = sanitize_module_name(allocator, options.module_name.len > 0 ? options.module_name : "c_lib");
	sb.appendf("module %s;\n\n", mod_name);

	HashSet{String} seen_value_names;
	seen_value_names.tinit();

	emit_constants(&sb, tu);
	emit_typedefs(&sb, tu);
	emit_enums(&sb, tu);
	emit_structs(&sb, tu);
	emit_functions(&sb, tu, &seen_value_names);
	emit_variables(&sb, tu, &seen_value_names);

	return sb.str_view().copy(allocator);
}