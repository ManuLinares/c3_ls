module raw_string_lines;

fn void put(String s, int a = 0) {}

fn void main()
{
    put(
        `{ "kind": "TranslationUnitDecl", "inner": [
		{ "kind": "RecordDecl" },`
    );
    put(`short
	    keeps its indent`, 1);
    put(
        `first
		{ "kind": "RecordDecl", "name": "Ctx" },`,
        3
    );
    /* a block
	     comment */ put(
        "after the comment, long enough",
        2
    );
}