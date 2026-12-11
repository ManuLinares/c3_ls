module lsp;

import std::collections::object;
import std::encoding::json;
// https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification
alias LspUri = String;
alias DocumentUri = String;

struct WorkspaceFolder
{
	LspUri uri;
	String name;
}

struct TextDocumentItem
{
	DocumentUri uri;
	String language_id @Json("languageId");
	int version;
	String text;
}

struct LspPosition
{
	uint line;
	uint character;
}

struct LspRange
{
	LspPosition start;
	LspPosition end;
}

struct LspLocation
{
	DocumentUri uri;
	LspRange range;
}

struct Diagnostic
{
	LspRange range;
	DiagnosticSeverity severity;
	String source;
	String message;
	DiagnosticTag[] tags;
}

struct MarkedString
{
	String language;
	String value;
}

struct MarkupContent
{
	MarkupKind kind;
	String value;
}

struct SaveOptions
{
	bool includeText;
}

struct TextDocumentSyncOptions
{
	bool openClose;
	TextDocumentSyncKind change;
	SaveOptions save;
}

struct CompletionContext
{
	CompletionTriggerKind triggerKind;
	String triggerCharacter;
}

<*
 Shown on every row of the completion list: `detail` right after the label, `description` right-aligned.
*>
struct CompletionItemLabelDetails
{
	String detail @JsonOmitEmpty;
	String description @JsonOmitEmpty;
}

struct CompletionItem
{
	String label;
	CompletionItemLabelDetails labelDetails @JsonOmitEmpty;
	CompletionItemKind kind @JsonOmitEmpty;
	String detail @JsonOmitEmpty;
	MarkupContent documentation @JsonOmitEmpty;
	String insertText @JsonOmitEmpty;
	InsertTextFormat insertTextFormat @JsonOmitEmpty;
	String filterText @JsonOmitEmpty;
	String sortText @JsonOmitEmpty;
	String data @JsonOmitEmpty;
	TextEdit* textEdit @JsonOmitEmpty; // Replaces the typed range; insertText is used when null.
}

<*
 Drops what the client infers, to keep a long list small: `insertText` and
 `filterText` equal to the label, the plain-text format, and of a `detail`
 repeated in `labelDetails.description`, the copy the client does without.
*>
fn void CompletionItem.compact(&self, bool shows_label_details, bool resolves_detail)
{
	if (self.insertText == self.label) self.insertText = "";
	if (self.filterText == self.label) self.filterText = "";
	if (self.insertTextFormat == PLAIN_TEXT) self.insertTextFormat = {};
	if (self.detail != self.labelDetails.description) return;
	if (!shows_label_details)
	{
		self.labelDetails.description = "";
	}
	else if (resolves_detail)
	{
		self.detail = "";
	}
}

<*
 For clients without snippets: a snippet becomes its unescaped text before the
 first tab stop, so the cursor ends where that stop was.
*>
fn void CompletionItem.drop_snippet(&self)
{
	if (self.insertTextFormat != SNIPPET) return;
	self.insertTextFormat = PLAIN_TEXT;
	self.insertText = text_before_first_stop(self.insertText);
	if (self.textEdit) self.textEdit.newText = text_before_first_stop(self.textEdit.newText);
}

fn String text_before_first_stop(String snippet) @local
{
	DString out;
	out.tinit();
	for (sz i = 0; i < snippet.len && snippet[i] != '$'; i++)
	{
		if (snippet[i] == '\\' && i + 1 < snippet.len) i++;
		out.append_char(snippet[i]);
	}
	return out.str_view();
}

struct VersionedTextDocumentIdentifier
{
	DocumentUri uri;
	int version;
}

struct ParameterInformation
{
	String label;
	String documentation;
}

struct SignatureInformation
{
	String label;
	MarkupContent documentation;
	ParameterInformation[] parameters;
	uint activeParameter;
}

struct SignatureHelpResult
{
	SignatureInformation[] signatures;
	uint activeSignature;
	uint activeParameter;
}

struct TextEdit
{
	LspRange range;
	String newText;
}

<*
 `version` is null when the server does not know the document version.
*>
struct OptionalVersionedTextDocumentIdentifier
{
	DocumentUri uri;
	Object* version;
}

struct TextDocumentEdit
{
	OptionalVersionedTextDocumentIdentifier textDocument;
	TextEdit[] edits;
}

struct WorkspaceEdit
{
	TextDocumentEdit[] documentChanges;
}

struct SemanticTokensResult
{
	uint[] data;
}

struct SymbolInformation
{
	String name;
	SymbolKind kind;
	LspLocation location;
	String containerName;
}

struct SelectionRange
{
	LspRange range;
	SelectionRange* parent @JsonOmitEmpty;
}

struct DocumentHighlight
{
	LspRange range;
}

<*
 A declaration in a call or type hierarchy, identified by `uri` and the start of `selection_range`.
*>
struct HierarchyItem
{
	String name;
	SymbolKind kind;
	String detail @JsonOmitEmpty;
	DocumentUri uri;
	LspRange range;
	LspRange selection_range @Json("selectionRange");
}

struct CallHierarchyIncomingCall
{
	HierarchyItem from;
	LspRange[] from_ranges @Json("fromRanges");
}

struct CallHierarchyOutgoingCall
{
	HierarchyItem to;
	LspRange[] from_ranges @Json("fromRanges");
}

struct DocumentSymbolParams
{
	TextDocumentIdentifier text_document @Json("textDocument");
}

struct WorkspaceSymbolParams
{
	String query;
}

struct InlayHint
{
	LspPosition position;
	String label;
	InlayHintKind kind;
	bool paddingLeft;
	bool paddingRight;
}

struct InlayHintParams
{
	TextDocumentIdentifier text_document @Json("textDocument");
	LspRange range;
}

struct FoldingRange
{
	uint startLine;
	uint startCharacter;
	uint endLine;
	uint endCharacter;
	String kind;
}

struct FoldingRangeParams
{
	TextDocumentIdentifier text_document @Json("textDocument");
}

struct Command
{
	String title;
	String command;
	String[] arguments;
}

struct CodeAction
{
	String title;
	String kind;
	LspDiagnostic[] diagnostics;
	bool isPreferred;
	WorkspaceEdit* edit @JsonOmitEmpty;
	Command command @JsonOmitEmpty;
}

struct CodeActionContext
{
	LspDiagnostic[] diagnostics;
	String[] only;
}

struct CodeActionParams
{
	TextDocumentIdentifier text_document @Json("textDocument");
	LspRange range;
	CodeActionContext context;
}

struct ExecuteCommandParams
{
	String command;
	String[] arguments;
}

struct FileEvent
{
	DocumentUri uri;
	int type;
}

struct DidChangeWatchedFilesParams
{
	FileEvent[] changes;
}