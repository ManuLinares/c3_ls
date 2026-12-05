module lambda_alignment;

alias OutputFn = fn void?(void*, char);

fn void run()
{
	OutputFn format_fn = fn void?(void* buf, char c)
	{
		char* buffer_ref = buf;
		char buffer      = *buffer_ref;
	};
	int x              = 1;
}
