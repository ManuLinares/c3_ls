module brace_cknr;

struct Point
{
	int x;
}

fn void run(int v)
{
	if (v)
	{
		return;
	}
	else
	{
		v++;
	}
	switch (v)
	{
		case 1:
			break;
	}
	while (v)
	{
		v--;
	}
}
