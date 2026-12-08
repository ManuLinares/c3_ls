module doc_contract_wrap;

<*
 Determines the output path.
 @param project : "Pointer to the current project, used to "
 	"find the lib folder."
 	"Falls back to the source folder."
 @param source_path : "Path of the file requesting the "
 	"module."
 @param module_name : ""
 	"Target module name, also the file name of the "
 	"generated bindings."
 @require module_name.len > 0 && source_path.len > 0 && project != null :
 	"Needs a module name."
 @return "Destination path."
*>
fn String output_path(
	void* project,
	String source_path,
	String module_name
) => source_path;

<*
 @param a : `A raw description that is long enough to pass the sixty column limit.`
 @param b : "Quoted start that is long enough to pass the limit, " `then raw.`
 @param c : `Raw start, ` "then a quoted literal that is long enough to pass the limit."
 @require a.len > 0 || b == "a literal compared in the expression, long enough"
 @require c != "" : "Escapes \"quoted words\" stay whole "
 	"\\ and \t tabs and \x41 hex escapes."
 @param d :
 	"Averyveryveryveryveryveryveryveryveryverylongwordthatcannotbecut "
 	"at all."
*>
fn void edge_cases(
	String a,
	String b,
	String c,
	String d
) {}