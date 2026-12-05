module alignment;

enum State : int (String desc)
{
	WAITING    { "waiting" },
	RUNNING    { "running" },
	TERMINATED { "ended" }
}

constdef Code : int
{
	OK        = 0,
	NOT_FOUND = 404,
}

<*
 Grouped constants.
*>
const int FIRST         = 1;
const int SECOND_LONGER = 2;

fn void run()
{
	int a           =  1; // one
	int longer_name = -2; // two
	                      // continues two
	int b           =  3;

	int alone = 4;
}