module ternary_init_lines;
struct Range { int start; int end; }
fn Range g(Range* left, Range current)
{
	Range start = left
		? (Range){ left.start, current.end }
		: current;
	int x = left
		? 1
		: 2;
	return start;
}
