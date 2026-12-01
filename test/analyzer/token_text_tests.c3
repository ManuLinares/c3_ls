module token_text_tests;
import analyzer::core, analyzer::lexer, diag_capture;

fn void every_token_text_is_in_the_buffer() @test
{
	AnalyzerContext* context = context::create(tmem);
	foreach (src : (String[]){ "", "module t;", "module t;\nint x = 1 § 2;\n<* @param [out{] x *>" })
	{
		Lexer* lx = lexer::create(context, src);
		lexer::tokenize(lx);
		foreach (t : lx.tokens)
		{
			assert(src.ptr <= t.value.ptr && t.value.ptr + t.value.len <= src.ptr + src.len, "%s '%s' outside '%s'", t.kind, t.value, src);
		}
	}
}

fn void contract_param_cut_short_parses() @test
{
	(void)diag_capture::errors_for("module t;\n<* @param [out{] x *>\nfn void wr(int* x) {}\n");
}
