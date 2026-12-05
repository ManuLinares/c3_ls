module trailing_comma;

struct Info
{
	int code;
}

fn void call(
	int a,
	int b = 0,
) {}

fn int pick(int x, int y) => x;

fn void main()
{
	Info info = {
		.code = 1,
	};

	int[] kept = { 1, 2, 3 };

	call(
		1,
		2,
	);
	call(
		pick(
			1,
			2,
		),
		3
	);
	call(
		1,
		2,
	);

	Info[] infos = {
		{
			.code = 1,
		},
		{ .code = 2 }
	};
}
