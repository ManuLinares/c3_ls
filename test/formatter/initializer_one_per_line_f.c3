module initializer_one_per_line;

struct Row
{
	int a;
	String[] names;
}

struct Info
{
	int code;
}

const uint[24] CRC = {
	0x00000000,
	0x77073096,
	0xEE0E612C,
	0x990951BA,
	0x076DC419,
	0x706AF48F,
	0xE963A535,
	0x9E6495A3,
	0x0EDB8832,
	0x79DCB8A4,
	0xE0D5E91E,
	0x97D2D988,
	0x09B64C2B,
	0x7EB17CBD,
	0xE7B82D07,
	0x90BF1D91,
	0x1DB71064,
	0x6AB020F2,
	0xF3B97148,
	0x84BE41DE,
	0x1ADAD47D,
	0x6DDDE4EB,
	0xF4D4B551,
	0x83D385C7
};

const Row[*] ROWS = {
	{
		1,
		{
			"a",
			"b",
			"c",
			"d",
			"e",
			"f",
			"g",
			"h",
			"i",
			"j",
			"k",
			"l",
			"m",
			"n",
			"o",
			"p",
			"q",
			"r",
			"s",
			"t"
		}
	},
};

fn void put(int a, int[] b) {}

fn void main()
{
	foreach (n : (int[]){
		1,
		2,
		3,
		4,
		5,
		6,
		7,
		8,
		9,
		10,
		11,
		12,
		13,
		22,
		23,
		24
	}) put(n, {});
	Info[] infos = {
		{
			.code = 1,
		},
		{ .code = 2 },
		{ .code = 3 },
		{ .code = 4 },
		{ .code = 5 },
		{ .code = 6 }
	};
}