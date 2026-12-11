module lsp;

struct CompletionItemCapability
{
	bool labelDetailSupport;
}

struct CompletionOptions
{
	String[] triggerCharacters;
	String[] allCommitCharacters;
	bool resolveProvider;
	CompletionItemCapability completionItem;
}

struct SignatureHelpOptions
{
	String[] triggerCharacters;
	String[] retriggerCharacters;
}

struct SemanticTokensLegend
{
	String[] tokenTypes;
	String[] tokenModifiers;
}

struct SemanticTokensOptions
{
	SemanticTokensLegend legend;
	bool full;
}

struct RenameOptions
{
	bool prepareProvider;
}

struct ExecuteCommandOptions
{
	String[] commands;
}

<*
	https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/#serverCapabilities
*>
struct LspServerCapabilities
{
	TextDocumentSyncOptions textDocumentSync;
	CompletionOptions completionProvider;
	bool hoverProvider;
	bool declarationProvider;
	bool definitionProvider;
	bool typeDefinitionProvider;
	bool implementationProvider;
	SignatureHelpOptions signatureHelpProvider;
	bool referencesProvider;
	bool documentHighlightProvider;
	bool callHierarchyProvider;
	bool typeHierarchyProvider;
	RenameOptions renameProvider;
	SemanticTokensOptions semanticTokensProvider;
	bool documentSymbolProvider;
	bool workspaceSymbolProvider;
	bool inlayHintProvider;
	bool foldingRangeProvider;
	bool selectionRangeProvider;
	bool documentFormattingProvider;
	bool documentRangeFormattingProvider;
	bool codeActionProvider;
	ExecuteCommandOptions executeCommandProvider;
}