module app;

fn int   foo  (int       x, int**   y) { return  x  +  ** y; }

alias  MyFn   = fn    void   (int    i);

struct Foo {
    bool    bar;
    int*    baz;
}

constdef Fooo : CInt
{
	BAR = 1,
}

enum Ping : CInt {
	PONG,
}

constdef Fop

{
	BAZ = 1,
}

bitstruct Flags : char
{
	bool bar : 0;
	bool baz : 1;
}

const Flags FLAGS = {  .bar,   .baz       };
