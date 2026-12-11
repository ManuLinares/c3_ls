module lsp::analysis::selection_ranges;
import analyzer, lsp, uri;

<*
 For each of `positions`, the ranges of the nodes enclosing it, innermost first, each
 linked to the next larger one. A position outside every node gets its own empty range.
*>
fn SelectionRange[]? get_selection_ranges(LspProject* project, Uri uri, LspPosition[] positions)
{
	SourceFile* sf = project.workspace.get_source_file_by_path(uri.path)!;
	SelectionRange[] found = alloc::new_array(tmem, SelectionRange, positions.len);
	foreach (i, pos : positions)
	{
		found[i].range = { pos, pos };
		Node*? node = query::node_at(sf, { (int)pos.line, (int)pos.character });
		if (catch node) continue;
		SelectionRange* outer;
		Range outer_range;
		foreach (enclosing : query::ancestors_of(sf, node))
		{
			if (outer && (enclosing.range == outer_range || !outer_range.contains_range(enclosing.range))) continue;
			outer = alloc::new(tmem, SelectionRange, { analysis::to_lsp_range(enclosing.range), outer });
			outer_range = enclosing.range;
		}
		if (outer) found[i] = *outer;
	}
	return found;
}
