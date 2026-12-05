module unary_binary;

struct Buf
{
	int[4] data;
}

fn int* Buf.get_ref(&self, sz index) @operator(&[]) => &self.data[index];

fn int? read() => 1;

fn void? run(Buf* buf, int* n, char* s, int[] m, int x)
{
	*n = 10 * *n + (*s - '0');
	int prod = m[0] * (m[1] - m[2]);
	*--s = '0';
	int total = read()! + 1;
	int* p    = &&-x;
	int last  = m[^1];
}
