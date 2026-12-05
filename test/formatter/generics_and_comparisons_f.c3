module generics_and_comparisons;
import std::collections::list;

alias IntList = List{int};

macro sort_all(list) => list;

fn IntType? parse(String text, int base = 10) <IntType>
{
	IntType value;
	for (int i = 0; i < text.len; i++)
	{
		value = value * (IntType)base + (IntType)(text[i] - '0');
	}
	return value;
}

fn void run(int[] values, bool flag)
{
	int? number = parse{int}("12");
	int first   = values[0];
	int last    = values[0] < values[1] ? first : values[1];
	IntList list;
	list.push(first);
	sort_all(list);
}
