module lsp::server;

import lsp, uri, std::io, std::thread, std::os::process, std::collections::object, std::collections::list, std::collections::set, std::encoding::json;

bool is_ready;
bool cli_std_path_set;
bool cli_compiler_path_set;
bool running @local;
ClientSupport client @local;
<*
 What the client declared it supports in its initialize request.
*>
struct ClientSupport
{
	bool multiline_tokens;
	bool snippets;
	bool label_details;
	bool resolves_detail;
	bool watches_files;
}

LogLevel log_level;
String log_path;
String std_path;
String compiler_path;
ProjectManager project_manager;

<*
 Replaces `std_path` with a heap copy of `path` without trailing separators; an empty `path` clears it.
*>
fn void set_std_path(String path)
{
	path = path.trim_right("/\\");
	String old = std_path;
	std_path = path.len > 0 ? path.copy(mem) : {};
	alloc::free(mem, old.ptr);
}

<*
 Replaces `compiler_path` with a heap copy of `path`; an empty `path` clears it.
*>
fn void set_compiler_path(String path)
{
	String old = compiler_path;
	compiler_path = path.len > 0 ? path.copy(mem) : {};
	alloc::free(mem, old.ptr);
}

struct Document
{
	Uri uri;
	LspProject* project;
}

<*
 Parses `raw_uri` and finds or creates the project owning it.
 @return? builtin::NOT_FOUND : "`raw_uri` is not a valid uri"
*>
fn Document? open_document(String raw_uri)
{
	Uri u = uri::parse(tmem, raw_uri)!;
	return { u, project_manager.get_or_create_project_for_uri(u) };
}

fn LspProject* get_project_for_raw_uri(String raw_uri)
{
	Uri? u = uri::parse(tmem, raw_uri);
	if (catch u) return &project_manager.default_project;
	return project_manager.get_or_create_project_for_uri(u);
}

struct LspResponse <Result>
{
	String jsonrpc;
	Object* id;
	Result result;
}

struct LspResponseError
{
	int code;
	String message;
}

struct LspErrorResponse
{
	String jsonrpc;
	Object* id;
	LspResponseError error;
}

const int REQUEST_CANCELLED = -32800;

<*
 Answers `message` with the RequestCancelled error, which a request the client cancelled still needs.
*>
fn void respond_cancelled(LspMessage* message)
{
	LspErrorResponse resp = { .jsonrpc = message.rpc, .id = message.id, .error = { REQUEST_CANCELLED, "Request cancelled" } };
	io_handler::write(translator::encode(resp, tmem));
}

<*
 Writes the JSON-RPC response to `message` carrying `result`.
*>
fn void respond(LspMessage* message, Result result) <Result>
{
	LspResponse{Result} resp = {
		.jsonrpc = message.rpc,
		.id = message.id ?: object::new_int(tmem, -1),
		.result = result,
	};
	io_handler::write(translator::encode(resp, tmem));
}

struct InitializeResult
{
	LspServerCapabilities capabilities;
	ServerInfo serverInfo;
}

struct ServerInfo
{
	String name;
	String version;
}

struct HoverResult
{
	MarkupContent contents;
	LspRange range @JsonOmitEmpty;
}

struct CompletionResult
{
	bool isIncomplete;
	CompletionItem[] items;
}

struct FileSystemWatcher
{
	String globPattern;
}

struct DidChangeWatchedFilesRegistrationOptions
{
	FileSystemWatcher[] watchers;
}

struct Registration
{
	String id;
	String method;
	DidChangeWatchedFilesRegistrationOptions registerOptions;
}

struct RegistrationParams
{
	Registration[] registrations;
}

struct LspRegisterCapabilityRequest
{
	String jsonrpc;
	String id;
	String method;
	RegistrationParams params;
}

struct LspPublishDiagnosticsNotification
{
	String jsonrpc;
	String method;
	PublishDiagnosticsResult params;
}

struct LspShowMessageNotification
{
	String jsonrpc;
	String method;
	ShowMessageParams params;
}

struct ShowMessageParams
{
	int type;
	String message;
}

fn void show_message(MessageType type, String message) => @pool()
{
	LspShowMessageNotification notif = {
		.jsonrpc = "2.0",
		.method = "window/showMessage",
		.params = { .type = (int)type, .message = message }
	};
	io_handler::write(translator::encode(notif, tmem));
}

<*
 Tells the user when an invalid `.c3fmt` prevented formatting `doc`.
*>
fn void report_formatting_failure(fault failure, Document doc)
{
	if (failure == formatting::INVALID_CONFIG) show_message(ERROR, formatting::config_problem(tmem, formatting::find_config_file(tmem, doc.uri.path)) ?? "Invalid .c3fmt");
}

struct PublishDiagnosticsResult
{
	DocumentUri uri;
	LspDiagnostic[] diagnostics;
}

<*
 Diagnostics shown for `file_path`: all of the project that owns it, or of `ws` when none does,
 and c3c's from every other project, whose build also reports on the files it uses.
*>
fn LspDiagnostic[] diagnostics_for_path(String file_path, LspWorkspace* ws)
{
	String norm_path = uri::normalize_path(tmem, file_path);
	LspWorkspace* owner = ws;
	LspProject* owner_project;
	project_manager.@each_project(; LspProject* p)
	{
		if (try f = p.files.get(norm_path))
		{
			if (f && !f.is_library)
			{
				owner = &p.workspace;
				owner_project = p;
			}
		}
	};

	List{LspDiagnostic} all;
	all.tinit();
	all.push_all(owner.get_diagnostics(file_path));
	// c3c checks a file outside any project's build only when it needs nothing a build supplies.
	if (owner_project == &project_manager.default_project && !is_stdlib_file(file_path) && !owner_project.checks_alone(norm_path))
	{
		bool in_project_folder;
		project_manager.projects.@each(; root, p)
		{
			in_project_folder = in_project_folder || core::is_in_dir(norm_path, root);
		};
		String message = in_project_folder
			? "Not in the project's sources: compiler checks are off. Add it to \"sources\" in project.json for full diagnostics."
			: "Not in a project: compiler checks are off. Add a project.json for full diagnostics.";
		all.push({ .severity = 3, .source = "c3ls", .message = message });
	}
	project_manager.@each_project(; LspProject* p)
	{
		if (&p.workspace != owner)
		{
			if (try list = p.workspace.c3c_diagnostics.get_ref(norm_path))
			{
				foreach (d : *list)
				{
					bool seen;
					foreach (a : all) seen = seen || (mem::equals(&a.range, &d.range, 1) && a.severity == d.severity && a.message == d.message);
					if (!seen) all.push(d);
				}
			}
		}
	};
	return all.array_view();
}

fn void publish_diagnostics_for_path(String file_path, LspWorkspace* ws) => @pool()
{
	if (!ws || file_path.len == 0) return;

	Uri file_uri = uri::from_file_path(tmem, file_path);
	DocumentUri formatted_uri = file_uri.to_raw_string(tmem);

	LspDiagnostic[] diags = diagnostics_for_path(file_path, ws);

	LspPublishDiagnosticsNotification notif = {
		.jsonrpc = "2.0",
		.method = "textDocument/publishDiagnostics",
		.params = {
			.uri = formatted_uri,
			.diagnostics = diags,
		}
	};

	String response_json = translator::encode(notif, tmem);
	log::debug("Sending diagnostics for file: %s", response_json);
	io_handler::write(response_json);
}

fn void start(CliArgs args)
{
	@assert_leak()
	{
		log::set_logger(&& (LspLogger){});
		log_level = args.log_level;
		log::set_priority_all(VERBOSE);

		log_path = args.log_path;
		set_std_path(args.stdlib_path);
		set_compiler_path(args.compiler_path.len > 0 ? args.compiler_path : "c3c");
		defer
		{
			set_std_path("");
			set_compiler_path("");
		};
		log_level = args.log_level;

		logger::init();
		defer logger::close();

		log::info("LogPath = %s", log_path);
		log::info("std_path = %s", std_path);
		log::info("compiler_path = %s", compiler_path);
		log::info("log_level = %s", log_level);

		io_handler::init();
		io_handler::stdin_reader.init(&io_handler::raw_stdin, &io_handler::stdin_buffer);

		project_manager.init(mem);
		defer project_manager.free();

		running = true;

		if (std_path.len == 0) setup_stdlib_path();

		cli_std_path_set = args.stdlib_path.len > 0;
		cli_compiler_path_set = args.compiler_path.len > 0;

		loop();
	};
}

fn void loop()
{
	while (running) @pool()
	{
		// Everything the client already sent is read together, so stale edits and cancelled requests can be skipped.
		List{LspMessage} batch;
		batch.tinit();
		do
		{
			LspMessage? data = io_handler::read(tmem);
			if (catch err = data)
			{
				if (err == io::EOF)
				{
					log::info("Client disconnected (EOF). Terminating process.");
					running = false;
					break;
				}
				log::error("Stream read error encountered: %s", err);
				continue;
			}
			batch.push(data);
		}
		while (io_handler::has_pending());

		process_batch(batch.array_view());

		if (is_ready && running && !io_handler::has_pending())
		{
			project_manager.update_all();
			// One file at a time, so a message arriving meanwhile waits for one file at most.
			while (!io_handler::has_pending())
			{
				bool analyzed;
				@pool() { analyzed = project_manager.analyze_next_stale(); };
				if (!analyzed) break;
			}
		}
	};
}

<*
 Handles messages read together. A request the batch also cancels is answered
 as cancelled, one whose document it edits later with null; an edit only queues
 its analysis, which runs before any other message is handled.
*>
fn void process_batch(LspMessage[] batch)
{
	foreach (i, &message : batch)
	{
		if (message.id && is_cancelled_in(batch, message.id))
		{
			respond_cancelled(message);
			continue;
		}
		if (is_superseded_in(batch, i))
		{
			respond{Object*}(message, null);
			continue;
		}
		if (is_ready && message.method != DID_CHANGE) project_manager.update_all();
		if (is_ready && message.id)
		{
			switch (message.method)
			{
				// Their answers draw on the analysis of every file.
				case REFERENCES:
				case RENAME:
				case IMPLEMENTATION:
				case WS_SYMBOL:
				case PREPARE_CALL_HIER:
				case CALL_INCOMING:
				case CALL_OUTGOING:
				case PREPARE_TYPE_HIER:
				case TYPE_SUPERTYPES:
				case TYPE_SUBTYPES:
					project_manager.analyze_all_stale();
				default:
					String uri = message.document_uri();
					if (uri.len) get_project_for_raw_uri(uri).analyze_stale(uri);
			}
		}
		dispatch(message);
	}
}

<*
 Whether `batch[index]` is a request about a document that a later message of
 `batch` edits, so its answer would already be outdated.
 @require index >= 0
*>
fn bool is_superseded_in(LspMessage[] batch, sz index)
{
	String uri = batch[index].document_uri();
	if (!batch[index].id || !uri.len) return false;
	foreach (&later : batch[index + 1..])
	{
		if (later.method == DID_CHANGE && later.params.did_change.document.uri == uri) return true;
	}
	return false;
}

<*
 Whether `batch` cancels the request with `id`.
*>
fn bool is_cancelled_in(LspMessage[] batch, Object* id)
{
	foreach (&message : batch)
	{
		if (message.method != CANCEL) continue;
		Object* cancelled = message.params.cancel.id;
		if (!cancelled || cancelled.type != id.type) continue;
		if (id.is_int() ? cancelled.i == id.i : id.is_string() && cancelled.s == id.s) return true;
	}
	return false;
}

<*
 Handles `message`. A failed request is logged and answered with a null result, so the client stops waiting.
*>
fn void dispatch(LspMessage* message)
{
	if (catch err = route(message))
	{
		log::error("%s failed: %s", message.method, err);
		if (message.id) respond{Object*}(message, null);
	}
}

fn void? route(LspMessage* message) @local
{
	switch (message.method)
	{
		case INITIALIZE: on_initialize(message, &message.params.initialize)!;
		case INITIALIZED:
			log::info("received Initialized");
			is_ready = true;
			if (client.watches_files) watch_project_configs();
			project_manager.initial_process_all();
		case DID_OPEN: on_did_open(message, &message.params.did_open)!;
		case DID_CHANGE: on_did_change(message, &message.params.did_change)!;
		case DID_CLOSE: on_did_close(message, &message.params.did_close)!;
		case DID_SAVE: on_did_save(message, &message.params.did_save)!;
		case FULL: on_semantic_tokens(message, &message.params.semantic_tokens)!;
		case SYMBOL: on_document_symbol(message, &message.params.document_symbol)!;
		case HOVER: on_hover(message, &message.params.hover)!;
		case COMPLETION: on_completion(message, &message.params.completion)!;
		case DEFINITION: on_definition(message, &message.params.text_document_position)!;
		case TYPE_DEFINITION: on_type_definition(message, &message.params.text_document_position)!;
		case IMPLEMENTATION: on_implementation(message, &message.params.text_document_position)!;
		case DECLARATION: on_declaration(message, &message.params.text_document_position)!;
		case REFERENCES: on_references(message, &message.params.references)!;
		case DOCUMENT_HIGHLIGHT: on_document_highlight(message, &message.params.text_document_position)!;
		case PREPARE_CALL_HIER: on_prepare_call_hierarchy(message, &message.params.text_document_position)!;
		case CALL_INCOMING: on_incoming_calls(message, &message.params.hierarchy_item)!;
		case CALL_OUTGOING: on_outgoing_calls(message, &message.params.hierarchy_item)!;
		case PREPARE_TYPE_HIER: on_prepare_type_hierarchy(message, &message.params.text_document_position)!;
		case TYPE_SUPERTYPES: on_supertypes(message, &message.params.hierarchy_item)!;
		case TYPE_SUBTYPES: on_subtypes(message, &message.params.hierarchy_item)!;
		case HELP: on_signature_help(message, &message.params.signature_help)!;
		case RENAME: on_rename(message, &message.params.rename)!;
		case PREPARE_RENAME: on_prepare_rename(message, &message.params.prepare_rename)!;
		case FORMATTING: on_formatting(message, &message.params.formatting)!;
		case RANGE_FORMATTING: on_range_formatting(message, &message.params.range_formatting)!;
		case CODE_ACTION: on_code_action(message, &message.params.code_action)!;
		case FOLDING_RANGE: on_folding_range(message, &message.params.folding_range)!;
		case SELECTION_RANGE: on_selection_range(message, &message.params.selection_range)!;
		case INLAY_HINT: on_inlay_hint(message, &message.params.inlay_hint)!;
		case WS_CHANGE_WATCHED: on_did_change_watched(message, &message.params.did_change_watched)!;
		case WS_SYMBOL: on_workspace_symbol(message, &message.params.workspace_symbol)!;
		case WS_EXECUTE_COMMAND: on_execute_command(message, &message.params.execute_command)!;
		case COMPLETION_RESOLVE: on_completion_resolve(message, &message.params.completion_resolve)!;
		case SHUTDOWN: respond{Object*}(message, null);
		case EXIT:
			log::info("Exit notification received. Terminating process.");
			running = false;
		case SET_TRACE:
			break;
		case UNKNOWN:
		case WILL_SAVE:
		case WILL_SAVE_WAIT:
		case ON_TYPE_FORMAT:
		case CODE_LENS:
		case CODE_LENS_RESOLVE:
		case INLAY_HINT_RESOLVE:
		case DIAGNOSTIC:
		case SEM_TOKENS_RANGE:
		case SEM_TOKENS_DELTA:
		case LINKED_EDITING:
		case MONIKER:
		case PUB_DIAG:
		case SHOW_MESSAGE:
		case LOG_MESSAGE:
		case SHOW_MSG_REQUEST:
		case SHOW_DOCUMENT:
		case WDP_CREATE:
		case WDP_CANCEL:
		case WS_CHANGE_CONFIG:
		case WS_CHANGE_FOLDERS:
		case WS_APPLY_EDIT:
		case WS_CONFIGURATION:
		case WS_DIAGNOSTIC:
		case WS_DIAG_REFRESH:
		case WS_SEM_REFRESH:
		case WS_CODELENS_REFRESH:
		case WS_INLAY_REFRESH:
		case CANCEL:
		case PROGRESS:
		case LOG_TRACE:
			log::verbose("Unhandled LSP method: %s", message.method);
	}
}

fn void? on_initialize(LspMessage* message, InitializeParams* params)
{
	respond{InitializeResult}(message, {
		.capabilities = {
			.textDocumentSync = {
				.openClose = true,
				.change = INCREMENTAL,
				.save = { .includeText = false },
			},
			.completionProvider = {
				.triggerCharacters = { ".", ":", "@", "$", " " },
				.resolveProvider = true,
				.completionItem = {.labelDetailSupport = true }
			},
			.hoverProvider = true,
			.declarationProvider = true,
			.definitionProvider = true,
			.typeDefinitionProvider = true,
			.implementationProvider = true,
			.signatureHelpProvider = {
				.triggerCharacters = { "(", "," },
				.retriggerCharacters = { "," }
			},
			.referencesProvider = true,
			.documentHighlightProvider = true,
			.callHierarchyProvider = true,
			.typeHierarchyProvider = true,
			.renameProvider = {.prepareProvider = true },
			.semanticTokensProvider = {
				.legend = {
					.tokenTypes = semantic_tokens::get_token_types(),
					.tokenModifiers = semantic_tokens::get_token_modifiers()
				},
				.full = true
			},
			.documentSymbolProvider = true,
			.workspaceSymbolProvider = true,
			.inlayHintProvider = true,
			.foldingRangeProvider = true,
			.selectionRangeProvider = true,
			.documentFormattingProvider = true,
			.documentRangeFormattingProvider = true,
			.codeActionProvider = true,
			.executeCommandProvider = {
				.commands = { code_actions::CMD_GENERATE_BINDINGS, code_actions::CMD_SET_TRUST }
			}
		},
		.serverInfo = {
			.name = "c3ls",
			.version = env::PROJECT_VERSION,
		},
	});

	InitializationOptions init_opts = params.options();
	{
		if (!cli_compiler_path_set && init_opts.compiler_path.len > 0)
		{
			set_compiler_path(init_opts.compiler_path);
			log::info("Updated compiler_path from initializationOptions: %s", compiler_path);
			if (!cli_std_path_set && init_opts.stdlib_path.len == 0) setup_stdlib_path();
		}
		if (!cli_std_path_set && init_opts.stdlib_path.len > 0)
		{
			set_std_path(init_opts.stdlib_path);
			log::info("Updated std_path from initializationOptions: %s", std_path);
		}
	}

	CompletionItemClientCapabilities completion_item = params.capabilities.text_document.completion.completion_item;
	client = {
		.multiline_tokens = params.capabilities.text_document.semantic_tokens.multiline_token_support,
		.snippets = completion_item.snippet_support,
		.label_details = completion_item.label_details_support,
		.watches_files = params.capabilities.workspace.did_change_watched_files.dynamic_registration,
	};
	foreach (property : completion_item.resolve_support.properties)
	{
		if (property == "detail") client.resolves_detail = true;
	}
	if (params.trace == TraceKind.VERBOSE) log::set_priority_all(VERBOSE);
	if (try pid = params.process_id.value()) watch_parent_process(pid);
	WorkspaceFolder[] folders = params.workspace_folders;
	foreach (wf : folders)
	{
		project_manager.add_workspace_folder(wf);
	}
	DocumentUri root = params.root(tmem);
	if (folders.len == 0 && root.len > 0)
	{
		project_manager.add_workspace_folder({ .uri = root });
	}
}

fn void? on_did_open(LspMessage* message, DidOpenParams* params)
{
	LspProject* proj = get_project_for_raw_uri(params.document.uri);
	proj.open_file(params.document, is_open: true);
	mirror_to_other_projects(proj, params.document.uri);
}

fn void? on_did_change(LspMessage* message, DidChangeParams* params)
{
	LspProject* proj = get_project_for_raw_uri(params.document.uri);
	proj.change_file(*params);
	mirror_to_other_projects(proj, params.document.uri);
}

fn void? on_did_close(LspMessage* message, DidCloseParams* params)
{
	LspProject* proj = get_project_for_raw_uri(params.document.uri);
	proj.close_document(params.document.uri);
	mirror_to_other_projects(proj, params.document.uri);
	if (try u = uri::parse(tmem, params.document.uri)) project_manager.reshare_file(u.path);
}

<*
 Gives every other project that loaded the document `owner`'s copy of it, so sources several
 projects list stay in step with the editor.
*>
fn void mirror_to_other_projects(LspProject* owner, DocumentUri document)
{
	Uri? u = uri::parse(tmem, document);
	if (catch u) return;
	LspFile owned;
	if (try file = owner.files.get(u.path)) owned = *file;
	project_manager.@each_project(; LspProject* proj)
	{
		if (proj != owner) proj.mirror_file(u.path, owned.is_open ? owned.text : "", owned.version, owned.is_open);
	};
}

fn void? on_did_save(LspMessage* message, DidSaveParams* params)
{
	// A client that watches files reports the save as a change too.
	if (!client.watches_files)
	{
		if (try u = uri::parse(tmem, params.document.uri))
		{
			if (config::is_project_config_file(u.path))
			{
				project_manager.reload_config(u.path.path_tdirname()!);
				return;
			}
		}
	}
	LspProject* proj = get_project_for_raw_uri(params.document.uri);
	proj.save_file(params.document.uri);
}

fn void? on_completion(LspMessage* message, CompletionParams* params)
{
	Document doc = open_document(params.text_document.uri)!;
	CompletionItem[]? items = completion::resolve(doc.project, doc.uri, params.position, params.context);
	if (try list = items)
	{
		foreach (&item : list)
		{
			if (!client.snippets) item.drop_snippet();
			item.compact(client.label_details, client.resolves_detail);
		}
	}
	respond{CompletionResult}(message, {
		.isIncomplete = true,
		.items = items ?? {},
	});
}

fn void? on_completion_resolve(LspMessage* message, CompletionItem* params)
{
	CompletionItem item = *params;
	completion::resolve_item(project_manager.get_active_project(), &item);
	respond{CompletionItem}(message, item);
}

fn void? on_hover(LspMessage* message, HoverParams* params)
{
	Document doc = open_document(params.document.uri)!;
	String text = hover::hover(doc.project, doc.uri, params.position) ?? "";
	respond{HoverResult}(message, {
		.contents = {
			.kind = MARKDOWN,
			.value = text,
		},
		.range = text.len ? hover::hover_range(doc.project, doc.uri, params.position) ?? {} : {},
	});
}

fn void? on_definition(LspMessage* message, TextDocumentPositionParams* params)
{
	Document doc = open_document(params.document.uri)!;
	LspLocation[]? defs = definition::goto_definition(doc.project, doc.uri, params.position);
	respond{LspLocation[]}(message, defs ?? {});
}

fn void? on_signature_help(LspMessage* message, SignatureHelpParams* params)
{
	Document doc = open_document(params.text_document.uri)!;
	SignatureHelpResult? help_res = signature_help::signature_help(doc.project, doc.uri, params.position);
	respond{SignatureHelpResult}(message, help_res ?? { .signatures = {} });
}

fn void? on_type_definition(LspMessage* message, TextDocumentPositionParams* params)
{
	Document doc = open_document(params.document.uri)!;
	LspLocation[]? defs = definition::goto_type_definition(doc.project, doc.uri, params.position);
	respond{LspLocation[]}(message, defs ?? {});
}

fn void? on_declaration(LspMessage* message, TextDocumentPositionParams* params)
{
	Document doc = open_document(params.document.uri)!;
	LspLocation[]? found = implementation::find_declarations(doc.project, doc.uri, params.position);
	respond{LspLocation[]}(message, found ?? {});
}

fn void? on_implementation(LspMessage* message, TextDocumentPositionParams* params)
{
	Document doc = open_document(params.document.uri)!;
	LspLocation[]? found = implementation::find_implementations(doc.project, doc.uri, params.position);
	respond{LspLocation[]}(message, found ?? {});
}

fn void? on_selection_range(LspMessage* message, SelectionRangeParams* params)
{
	Document doc = open_document(params.text_document.uri)!;
	SelectionRange[]? ranges = selection_ranges::get_selection_ranges(doc.project, doc.uri, params.positions);
	respond{SelectionRange[]}(message, ranges ?? {});
}

fn void? on_references(LspMessage* message, ReferenceParams* params)
{
	Document doc = open_document(params.text_document.uri)!;
	LspLocation[]? refs = references::find_references(doc.project, doc.uri, params.position, params.context);
	respond{LspLocation[]}(message, refs ?? {});
}

fn void? on_document_highlight(LspMessage* message, TextDocumentPositionParams* params)
{
	Document doc = open_document(params.document.uri)!;
	DocumentHighlight[]? highlights = references::highlights(doc.project, doc.uri, params.position);
	respond{DocumentHighlight[]}(message, highlights ?? {});
}

fn void? on_prepare_call_hierarchy(LspMessage* message, TextDocumentPositionParams* params)
{
	Document doc = open_document(params.document.uri)!;
	HierarchyItem[]? items = call_hierarchy::prepare(doc.project, doc.uri, params.position);
	respond{HierarchyItem[]}(message, items ?? {});
}

fn void? on_incoming_calls(LspMessage* message, HierarchyItemParams* params)
{
	Document doc = open_document(params.item.uri)!;
	CallHierarchyIncomingCall[]? calls = call_hierarchy::incoming(doc.project, params.item);
	respond{CallHierarchyIncomingCall[]}(message, calls ?? {});
}

fn void? on_outgoing_calls(LspMessage* message, HierarchyItemParams* params)
{
	Document doc = open_document(params.item.uri)!;
	CallHierarchyOutgoingCall[]? calls = call_hierarchy::outgoing(doc.project, params.item);
	respond{CallHierarchyOutgoingCall[]}(message, calls ?? {});
}

fn void? on_prepare_type_hierarchy(LspMessage* message, TextDocumentPositionParams* params)
{
	Document doc = open_document(params.document.uri)!;
	HierarchyItem[]? items = implementation::prepare_type_hierarchy(doc.project, doc.uri, params.position);
	respond{HierarchyItem[]}(message, items ?? {});
}

fn void? on_supertypes(LspMessage* message, HierarchyItemParams* params)
{
	Document doc = open_document(params.item.uri)!;
	HierarchyItem[]? items = implementation::supertypes(doc.project, params.item);
	respond{HierarchyItem[]}(message, items ?? {});
}

fn void? on_subtypes(LspMessage* message, HierarchyItemParams* params)
{
	Document doc = open_document(params.item.uri)!;
	HierarchyItem[]? items = implementation::subtypes(doc.project, params.item);
	respond{HierarchyItem[]}(message, items ?? {});
}

fn void? on_prepare_rename(LspMessage* message, PrepareRenameParams* params)
{
	Document doc = open_document(params.text_document.uri)!;
	LspRange? prep_res = rename::prepare_rename(doc.project, doc.uri, params.position);
	if (catch prep_res)
	{
		respond{Object*}(message, null);
		return;
	}
	respond{LspRange}(message, prep_res);
}

fn void? on_rename(LspMessage* message, RenameParams* params)
{
	Document doc = open_document(params.text_document.uri)!;
	WorkspaceEdit? edit_res = rename::rename(doc.project, doc.uri, params.position, params.newName);
	respond{WorkspaceEdit}(message, edit_res ?? { .documentChanges = {} });
}

fn void? on_semantic_tokens(LspMessage* message, SemanticTokensParams* params)
{
	Document doc = open_document(params.text_document.uri)!;
	SemanticTokensResult? tokens_res = semantic_tokens::compute_semantic_tokens(doc.project, doc.uri, client.multiline_tokens);
	respond{SemanticTokensResult}(message, tokens_res ?? { .data = {} });
}

fn void? on_document_symbol(LspMessage* message, DocumentSymbolParams* params)
{
	Document doc = open_document(params.text_document.uri)!;
	SymbolInformation[]? syms = symbols::get_document_symbols(doc.project, doc.uri);
	respond{SymbolInformation[]}(message, syms ?? {});
}

fn void? on_workspace_symbol(LspMessage* message, WorkspaceSymbolParams* params)
{
	respond{SymbolInformation[]}(message, workspace_symbols(params.query));
}

<*
 Symbols matching `query` across every project. A file several projects load, as a stdlib file, is listed once.
*>
fn SymbolInformation[] workspace_symbols(String query)
{
	List{SymbolInformation} all_syms;
	all_syms.tinit();
	HashSet{String} seen;
	seen.tinit();
	project_manager.@each_project(; LspProject* proj)
	{
		if (try syms = symbols::query_workspace_symbols(proj, query))
		{
			foreach (s : syms)
			{
				LspPosition start = s.location.range.start;
				if (seen.add(string::tformat("%s|%s|%d|%d", s.name, s.location.uri, start.line, start.character))) all_syms.push(s);
			}
		}
	};
	return all_syms.to_tarray();
}

fn void? on_inlay_hint(LspMessage* message, InlayHintParams* params)
{
	Document doc = open_document(params.text_document.uri)!;
	InlayHint[]? hints = inlay_hints::get_inlay_hints(doc.project, doc.uri, params.range);
	respond{InlayHint[]}(message, hints ?? {});
}

fn void? on_folding_range(LspMessage* message, FoldingRangeParams* params)
{
	Document doc = open_document(params.text_document.uri)!;
	FoldingRange[]? ranges = folding_ranges::get_folding_ranges(doc.project, doc.uri);
	respond{FoldingRange[]}(message, ranges ?? {});
}

fn void? on_formatting(LspMessage* message, DocumentFormattingParams* params)
{
	Document doc = open_document(params.text_document.uri)!;
	TextEdit[]? edits = formatting::format_document(doc.project, doc.uri, params.options);
	if (catch failure = edits) report_formatting_failure(failure, doc);
	respond{TextEdit[]}(message, edits ?? {});
}

fn void? on_range_formatting(LspMessage* message, DocumentRangeFormattingParams* params)
{
	Document doc = open_document(params.text_document.uri)!;
	TextEdit[]? edits = formatting::format_range(doc.project, doc.uri, params.range, params.options);
	if (catch failure = edits) report_formatting_failure(failure, doc);
	respond{TextEdit[]}(message, edits ?? {});
}

fn void? on_code_action(LspMessage* message, CodeActionParams* params)
{
	Document doc = open_document(params.text_document.uri)!;
	CodeAction[]? actions = code_actions::get_code_actions(doc.project, doc.uri, *params);
	respond{CodeAction[]}(message, actions ?? {});
}

fn void? on_execute_command(LspMessage* message, ExecuteCommandParams* params)
{
	String cmd_name = params.command;
	if (cmd_name == code_actions::CMD_SET_TRUST && params.arguments.len >= 3)
	{
		String level = params.arguments[1];
		if (level == "include" || level == "full")
		{
			if (catch err = cache::save_trust_level(params.arguments[0], level))
			{
				log::error("Could not save the trust level of %s: %s", params.arguments[0], err);
			}
			get_project_for_raw_uri(params.arguments[2]).save_file(params.arguments[2]);
		}
	}
	if (cmd_name == code_actions::CMD_GENERATE_BINDINGS)
	{
		String[] args = params.arguments;
		if (args.len >= 3)
		{
			String header_path = args[0];
			String module_name = args[1];
			String output_path = args[2];

			sz last_slash = output_path.rindex_of_char('/') ?? output_path.rindex_of_char('\\') ?? (sz)0;
			if (last_slash > 0)
			{
				String dir = output_path[:last_slash];
				if (!file::exists(dir))
				{
					(void)path::mkdir(dir, recursive: true);
				}
			}

			BindgenOptions opts = {
				.header_path = header_path,
				.output_path = output_path,
				.module_name = module_name,
				.type_prefix = "",
				.strip_func_prefix = "",
				.clang_path = "clang"
			};

			int run_res = bindgen::run_bindgen(opts, is_cli: false);
			if (run_res == 0)
			{
				LspProject* proj = project_manager.get_or_create_project_for_uri(uri::from_file_path(tmem, output_path));
				proj.open_path(output_path);

				// Queue all open user documents for re-analysis so the new module clears diagnostics
				proj.requeue_user_files();

				proj.update();
			}
		}
	}

	respond{Object*}(message, null);
}

<*
 Asks the client to report changes to project configs, which no open document covers.
*>
fn void watch_project_configs()
{
	FileSystemWatcher[] watchers = mem::temp_array(FileSystemWatcher, config::CONFIG_NAMES.len);
	foreach (i, name : config::CONFIG_NAMES) watchers[i] = { .globPattern = string::tformat("**/%s", name) };
	LspRegisterCapabilityRequest request = {
		.jsonrpc = "2.0",
		.id = "c3ls/watch-project-configs",
		.method = "client/registerCapability",
		.params.registrations = {
			{
				.id = "c3ls/project-configs",
				.method = "workspace/didChangeWatchedFiles",
				.registerOptions.watchers = watchers,
			},
		},
	};
	io_handler::write(translator::encode(request, tmem));
}

fn void? on_did_change_watched(LspMessage* message, DidChangeWatchedFilesParams* params)
{
	HashSet{String} reloaded_roots;
	reloaded_roots.tinit();
	foreach (ev : params.changes)
	{
		if (try u = uri::parse(tmem, ev.uri))
		{
			if (config::is_project_config_file(u.path))
			{
				String root = u.path.path_tdirname()!;
				if (reloaded_roots.add(root)) project_manager.reload_config(root);
				continue;
			}
		}
		if (ev.type == 3) // FileChangeType.DELETED
		{
			LspProject* proj = get_project_for_raw_uri(ev.uri);
			proj.close_file(ev.uri);
			proj.requeue_user_files();
			proj.update();
		}
	}
}

<*
 True when `path` lies inside the stdlib directory.
*>
fn bool is_stdlib_file(String path)
{
	if (std_path.len == 0) return false;
	Path? root = path::tnew(std_path);
	if (catch root) return false;
	String r = uri::normalize_path(tmem, (String)root);
	path = uri::normalize_path(tmem, path);
	return path.starts_with(r) && (path.len == r.len || path[r.len] == '/');
}

fn void setup_stdlib_path() => @pool()
{
	char[4096] buf;
	String comp = compiler_path.len > 0 ? compiler_path : "c3c";

	// stdlib path from `c3c compile --build-env`
	if (try out = process::run_capture_stdout(&buf, { comp, "compile", "--build-env" }, INHERIT_ENV))
	{
		foreach (line : out.trim().tsplit("\n"))
		{
			if (line.starts_with("Stdlib"))
			{
				if (try idx = (int)line.index_of(":"))
				{
					String raw_path = line[idx + 1..].trim().trim_right("/\\");
					if (raw_path.len > 0)
					{
						set_std_path(raw_path);
						log::info("Set std-lib path: %s", std_path);
						return;
					}
				}
			}
		}
	}

	// Fallback to `c3c --version`
	if (try out = process::run_capture_stdout(&buf, { comp, "--version" }, INHERIT_ENV))
	{
		String[] split_lines = out.trim().tsplit("\n");
		if (split_lines.len >= 2)
		{
			if (try idx = (int)split_lines[1].index_of(":"))
			{
				String raw_path = split_lines[1][idx + 1..].trim().trim_right("/\\");
				set_std_path(raw_path.ends_with("/lib") || raw_path.ends_with("/std") ? raw_path : string::tformat("%s/lib", raw_path));
				log::info("Set std-lib path: %s", std_path);
				return;
			}
		}
	}

	log::error("Failed to detect standard library path from %s", comp);
}