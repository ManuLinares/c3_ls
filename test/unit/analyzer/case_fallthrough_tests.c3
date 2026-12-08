module case_fallthrough_tests;
import diag_capture;

fn void multi_line_case_condition_is_not_an_empty_row() @test
{
	Diag[] errs = diag_capture::errors_for(`module t;
fn int g(int a, int b) => a;
fn void main()
{
	int x = 1;
	switch (x)
	{
		case g(
			1,
			2
		):
		case 3:
			break;
	}
}
`);
	assert(errs.len == 0, "%s", errs);
}

fn void blank_row_between_fallthrough_cases_is_an_error() @test
{
	Diag[] errs = diag_capture::errors_for(`module t;
fn void main()
{
	int x = 1;
	switch (x)
	{
		case 1:

		case 3:
			break;
	}
}
`);
	assert(errs.len == 1, "%s", errs);
}
