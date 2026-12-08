module ternary_init_wrap;

struct Range
{
  int start;
  int end;
}

fn Range g(Range* left, Range current)
{
  Range start = left
    ? (Range){ left.start, current.end }
    : current;
  return start;
}