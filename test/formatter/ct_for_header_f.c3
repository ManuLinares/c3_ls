module ct_for_header;

macro int count($Type)
{
	int total;
	$for int $e = 0; $e < $Type::len; ++$e:
		total++;
	$endfor
	var $i = 0;
	$for; $i < 2;:
		total++;
		$i++;
	$endfor
	return total;
}

fn void run()
{
	count(int[3]);
}
