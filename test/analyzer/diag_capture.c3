module diag_capture;

import analyzer::core;
import std::collections::list;
import std::io;

struct Diag (Printable)
{
	Range range;
	String message;
}

fn sz? Diag.to_format(&self, Formatter* f) @dynamic
{
	return f.printf("%d:%d %s", self.range.start.line, self.range.start.column, self.message);
}

List{Diag} captured @local;
DiagnosticLevel wanted @local;

fn void record(SourceFile* file, Range range, DiagnosticLevel level, String message) @local
{
	// Diagnostics are reported inside @pool scopes, so record on the heap.
	if (level == wanted) captured.push({ .range = range, .message = message.copy(mem) });
}

<* Errors reported while processing `src` as a standalone file. *>
fn Diag[] errors_for(String src) => diagnostics_for(src, ERROR);

<* Diagnostics of `level` reported while processing `src` as a standalone file built with `features`. *>
fn Diag[] diagnostics_for(String src, DiagnosticLevel level, String[] features = {})
{
	wanted = level;
	captured.init(mem);
	defer captured.free();
	diagnostics::callback = &record;
	defer diagnostics::callback = null;
	AnalyzerContext* context = context::create(tmem);
	context::parse_and_register(context, src, "capture.c3");
	context::set_features(context, context.files.get("capture.c3")!!, features);
	context::analyze_file(context, "capture.c3");

	Diag[] out = mem::temp_array(Diag, captured.len());
	foreach (i, d : captured)
	{
		out[i] = { .range = d.range, .message = d.message.copy(tmem) };
		d.message.free(mem);
	}
	return out;
}
