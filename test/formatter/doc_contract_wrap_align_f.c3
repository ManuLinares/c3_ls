module doc_contract_wrap_align;

<*
 Determines the output path.
 @param project : "Pointer to the current project, used to "
                  "find the lib folder."
                  "Falls back to the source folder."
 @param source_path : "Path of the file requesting the "
                      "module."
 @param module_name : ""
                      "Target module name, also the file "
                      "name of the generated bindings."
 @require module_name.len > 0 && source_path.len > 0 && project != null :
 	"Needs a module name."
 @return "Destination path."
*>
fn String output_path(
	void* project,
	String source_path,
	String module_name
) => source_path;
