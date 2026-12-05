module lsp::self_reference_cycle_test @test;
import lsp, uri;

<*
 Hover, completion and definition at every position of `source` must return.
*>
macro query_everywhere(String source)
{
	LspProject proj;
	proj.init(mem);
	defer proj.free();
	proj.workspace.process_file("/virtual/cycle.c3", source);
	Uri u = uri::from_file_path(mem, "/virtual/cycle.c3");
	defer u.free();
	uint line;
	uint character;
	foreach (c : source)
	{
		@pool()
		{
			LspPosition pos = { .line = line, .character = character };
			(void)hover::hover(&proj, u, pos);
			(void)completion::resolve(&proj, u, pos);
			(void)definition::goto_definition(&proj, u, pos);
		};
		if (c == '\n')
		{
			line++;
			character = 0;
		}
		else
		{
			character++;
		}
	}
}

fn void const_initialized_with_itself()
{
	query_everywhere("const C = C;\nfn void main() { C; }\n");
}

fn void consts_initialized_with_each_other()
{
	query_everywhere("const A = B;\nconst B = A;\nfn void main() { A; }\n");
}

fn void try_binding_initialized_with_itself()
{
	query_everywhere("fn void main()\n{\n\twhile (try f = f.pop()) {}\n}\n");
}

fn void unfinished_try_binding_initialized_with_itself()
{
	query_everywhere("fn void main()\n{\n\tif (try next = next\n}\n");
}

fn void foreach_over_its_own_variable()
{
	query_everywhere("fn void main()\n{\n\tforeach (x : x) {}\n}\n");
}

fn void member_of_alias_cycle()
{
	query_everywhere("alias Bb = Cc;\nalias Cc = Bb;\nfn void main() { Bb b; b.x; }\n");
}
