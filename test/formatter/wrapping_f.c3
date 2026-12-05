module wrapping;

faultdef
	FIRST_FAULT,
	SECOND_FAULT,
	THIRD_FAULT,
	FOURTH_FAULT,
	FIFTH_FAULT;

struct Builder
{
	int count;
}

fn Builder* Builder.add(&self, int value) => self;

fn int sum_of_many(
	int first_value,
	int second_value,
	int third_value
) => first_value;

fn void joined(int a, int b) {}

fn void run(
	Builder* builder,
	bool ready,
	bool paused,
	long interval,
	int total
)
{
	int result = sum_of_many(
		1000000,
		2000000,
		3000000
	) + sum_of_many(4, 5, 6);
	bool go = ready && !paused && interval > 0
		&& total <= 100000
		&& interval < 99999;
	int pick = ready ? sum_of_many(1, 2, 3)
		: paused ? sum_of_many(4, 5, 6)
		: 0;
	builder.add(1).add(2)
		.add(sum_of_many(10000000, 20000000, 30000000));
	int[12] table = {
		1, 2, 3,
		4, 5, 6,
		7, 8, 9,
		10, 11, 12
	};
}