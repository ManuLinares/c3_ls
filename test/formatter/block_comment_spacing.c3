module block_comment_spacing;
fn void put(int a) {}
fn void main()
{
	/* c */ put(1);
	put(1); /* d */ put(2);
	put(/* e */1);
	put(3 /* f */);
	/* a
	 b */ put(3);
}
