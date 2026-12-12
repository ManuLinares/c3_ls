module analyzer::core::context;
import analyzer, std::io;

<* The analyzer built as a command-line tool or for the web. *>
$featdef ANALYZER_CLI;
<* Diagnostics printed to stderr as they are reported. *>
$featdef ANALYZER_PRINT;

<*
 If target.os or target.arch is `UNKNOWN` it will be inferred
*>
fn AnalyzerContext* create(Allocator alloc, Target target = {})
{
	AnalyzerContext* ctx = alloc::new(alloc, AnalyzerContext);

	ctx.allocator = alloc;
	ctx.files.init(alloc);
	ctx.files_by_node_id.init(alloc);
	ctx.modules.init(alloc);
	ctx.file_states.init(alloc);
	if (target.arch == UNKNOWN)
	{
		target.arch = arch::current();
	}

	if (target.os == UNKNOWN)
	{
		target.os = os::current();
	}

	target.layout = arch::get_platform_layout(target.os, target.arch);
	ctx.target = target;
	ctx.features = arch::features(alloc, target);

	ctx.lookup = lookup::create(ctx, alloc);
	ctx.registry = registry::create(alloc);

	return ctx;
}<*
 @require ctx != null
*>
fn void free(AnalyzerContext* ctx)
{
	foreach (sf : ctx.files.values(tmem))
	{
		source_file::free(ctx, sf);
	}
	ctx.files.free();
	ctx.files_by_node_id.free();

	foreach (m : ctx.modules.values(tmem))
	{
		mod::free(ctx, m);
	}
	ctx.modules.free();
	ctx.file_states.free();

	if (ctx.lookup) lookup::free(ctx, ctx.lookup);
	if (ctx.registry) registry::free(ctx, ctx.registry);
	alloc::free(ctx.allocator, ctx.features.ptr);

	alloc::free(ctx.allocator, ctx);
}

<*
 What `ctx` holds for `sf`, created empty on first use.
*>
fn FileState* file_state(AnalyzerContext* ctx, SourceFile* sf)
{
	if (try state = ctx.file_states.get_ref(sf.path)) return state;
	ctx.file_states.set(sf.path, {});
	FileState* state = ctx.file_states.get_ref(sf.path)!!;
	state.registrations.init(ctx.allocator);
	state.modules.init(ctx.allocator);
	return state;
}

<*
 Features enabled for `sf` in `ctx` in addition to the context's.
*>
fn String[] features_of(AnalyzerContext* ctx, SourceFile* sf)
{
	if (!sf) return {};
	if (try state = ctx.file_states.get_ref(sf.path)) return state.features;
	return {};
}

<*
 Sets the features enabled for `sf` in `ctx` to a copy of `features`.
 @param [&in] ctx
*>
fn void set_features(AnalyzerContext* ctx, SourceFile* sf, String[] features)
{
	FileState* state = file_state(ctx, sf);
	alloc::free(ctx.allocator, state.features.ptr);
	state.features = features.len ? alloc::clone_slice(ctx.allocator, features) : {};
}

<*
 Adds `sf`, which another context parsed and owns, to `ctx`. Freeing it from `ctx` only removes it.
 @param [&in] sf
*>
fn void register_borrowed(AnalyzerContext* ctx, SourceFile* sf)
{
	ctx.files.set(sf.path, sf);
	// Its nodes may be older than this context's files; `file_of` needs the list in node order.
	sz at = ctx.files_by_node_id.len();
	while (at > 0 && ctx.files_by_node_id[at - 1].min_node_id > sf.min_node_id) at--;
	ctx.files_by_node_id.insert_at(at, sf);
	file_state(ctx, sf).borrowed = true;
	registry::register(ctx, sf);
}

<*
 Phase 1: Parse a buffer and register its top-level declarations and modules into the workspace symbol table.
 @return "Whether lexing and parsing reported no error"
*>
fn bool parse_and_register(AnalyzerContext* context, String buffer, String path) => @pool()
{
	if (try existing = context.files.get(path))
	{
		source_file::free(context, existing);
	}

	int errors_before = context.error_count;
	SourceFile* source = source_file::create(context, buffer, path);

	ParseContext parse_ctx = { .context = context };
	parser::parse(&parse_ctx, source);
	source.max_node_id = ast::next_node_id;

	registry::register(context, source);

	return context.error_count == errors_before;
}

<*
 Phase 2: Run semantic analysis on a parsed SourceFile when all workspace modules are registered.
*>
fn bool analyze_file(AnalyzerContext* context, String path) => @pool()
{
	SourceFile*? source = context.files.get(path);
	if (catch source) return false;

	SemaContext* sema_ctx = sema::create(context, tmem);
	sema::analyze_source_file(sema_ctx, source);

	return true;
}

<*
 Convenience wrapper combining parsing, registration, and analysis for standalone files and tests.
*>
fn bool process(AnalyzerContext* context, String buffer, String path) => @pool()
{
	bool parse_ok = parse_and_register(context, buffer, path);
	analyze_file(context, path);
	return parse_ok;
}

fn bool process_file(AnalyzerContext* context, String path) => @pool()
{
	String? buffer = (String)file::load(tmem, path);
	if (catch err = buffer)
	{
		diagnostics::log_error("core::process_file - failed to load file (&s) %s", err, path);
		return false;
	}

	return process(context, buffer, path);
}
