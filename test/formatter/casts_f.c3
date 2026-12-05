module casts;

macro check(x)
{
	var y   = ($Typeof(x))1;
	void* p = null;
	return $Typeof(p) != void* ||| y == x;
}
