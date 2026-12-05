module case_align_off;

fn void pick(int t)
{
	switch (t)
	{
		case 1: pick(1);
		case 22: pick(2);
		case 333: pick(3);
		case 4:
			pick(4);
		default: pick(0);
	}
}
