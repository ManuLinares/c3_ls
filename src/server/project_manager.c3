module lsp::core;

import std::collections::map;
import std::collections::list;
import std::io;
import uri;
import lsp::core::config;
import analyzer::core::context;
import analyzer::core::source_file;

struct ProjectManager
{
	HashMap{String, LspProject*} projects;
	LspProject default_project;
	LspProject* active_project;
	Allocator allocator;
	<* Owns the stdlib files every project borrows. *>
	AnalyzerContext* shared_files;
}

fn void ProjectManager.init(&self, Allocator allocator)
{
	self.allocator = allocator;
	self.projects.init(allocator);
	self.shared_files = context::create(allocator);
	self.default_project.init(allocator, self.shared_files);
	self.active_project = null;
}

fn void ProjectManager.free(&self)
{
	self.projects.@each(; root, proj)
	{
		proj.free();
		alloc::free(self.allocator, proj);
	};
	self.projects.free();
	self.default_project.free();
	// Last: projects borrow its files.
	if (self.shared_files) context::free(self.shared_files);
	*self = {};
}

<*
 Runs `body` for the default project and then every project with a root.
*>
macro void ProjectManager.@each_project(&self; @body(LspProject* project))
{
	@body(&self.default_project);
	self.projects.@each(; root, proj)
	{
		if (proj) @body(proj);
	};
}

<*
 Checks if a directory contains project.json5, project.json or manifest.json.
*>
fn bool is_project_root_dir(Path dir)
{
	String dir_clean = ((String)dir).trim_right("/\\");
	foreach (name : config::CONFIG_NAMES)
	{
		if (file::exists(string::tformat("%s/%s", dir_clean, name))) return true;
	}
	return false;
}

<*
 Walks up ancestor directories from file_path to find the nearest directory containing
 project.json5, project.json or manifest.json. Returns it in the form of file keys.
*>
fn String? find_enclosing_project_root(String file_path)
{
	if (file_path.len == 0) return NOT_FOUND~;
	Path dir = path::tnew(file_path)!;
	if (!path::is_dir(dir)) dir = dir.parent()!;

	while (dir.len > 0)
	{
		if (is_project_root_dir(dir))
		{
			return uri::normalize_path(tmem, (String)dir);
		}

		Path? parent = dir.parent();
		if (catch parent) break;
		dir = parent;
	}

	return NOT_FOUND~;
}

<*
 Creates the project rooted at `root`, a file key, from its config and registers it.
*>
fn LspProject* ProjectManager.register_project(&self, String root)
{
	LspProject* proj = alloc::new(self.allocator, LspProject);
	proj.init(self.allocator, self.shared_files);
	config::load(proj, { .uri = uri::from_file_path(tmem, root).to_raw_string(tmem) }, self.allocator);
	self.projects.set(root, proj);
	return proj;
}

<*
 Moves the documents the editor opened in the default project under `root` that `proj` builds to it,
 with their text, so their edits keep reaching the editor's copy.
*>
fn void ProjectManager.adopt_open_documents(&self, LspProject* proj, String root)
{
	List{TextDocumentItem} docs;
	docs.tinit();
	List{String} paths;
	paths.tinit();
	self.default_project.files.@each(; path, file)
	{
		if (file.is_open && is_in_dir(path, root) && proj.builds_file(path))
		{
			docs.push({ .uri = file.uri.to_raw_string(tmem), .language_id = "c3", .version = file.version, .text = file.text.copy(tmem) });
			paths.push(path.copy(tmem));
		}
	};
	foreach (path : paths) self.default_project.evict(path);
	foreach (doc : docs) proj.open_file(doc, is_open: true);
}

fn void ProjectManager.add_workspace_folder(&self, WorkspaceFolder wf)
{
	Uri? u = uri::parse(tmem, wf.uri);
	if (catch u) return;

	// Keyed like the roots found on disk: without the trailing '/' of a folder uri, except a filesystem root.
	String root_str = u.path;
	if (root_str.len > 1 && root_str.ends_with("/") && !root_str.ends_with(":/")) root_str = root_str[:^1];
	Path? root_p = path::tnew(root_str);
	if (catch root_p) return;

	if (is_project_root_dir(root_p))
	{
		if (!self.projects.has_key(root_str))
		{
			self.register_project(root_str);
			log::info("Registered project root: %s", root_str);
		}
		return;
	}

	// Shallow scan of immediate subdirectories (depth 1) for project roots
	if (try entries = path::ls(tmem, root_p, no_dirs: false, mask: "", recursive: false))
	{
		foreach (entry : entries)
		{
			Path? sub_p = root_p.tappend((String)entry);
			if (catch sub_p) continue;
			if (!path::is_dir(sub_p)) continue;

			if (is_project_root_dir(sub_p))
			{
				String sub_str = uri::normalize_path(tmem, (String)sub_p);
				if (!self.projects.has_key(sub_str))
				{
					self.register_project(sub_str);
					log::info("Discovered subproject root: %s", sub_str);
				}
			}
		}
	}
}

<*
 Rebuilds the project rooted at `root` from its rewritten config, keeping the editor's open documents,
 or creates it from a new config. A config that fails to load leaves the previous one in place.
*>
fn void ProjectManager.reload_config(&self, String root)
{
	String key = uri::normalize_path(tmem, root);
	LspProject* proj = self.projects.get(key) ?? null;
	if (!proj)
	{
		// A config created in a folder that was no project yet.
		if (!is_project_root_dir(path::tnew(root) ?? (Path)"")) return;
		proj = self.register_project(key);
		log::info("Registered project root: %s", key);
		self.adopt_open_documents(proj, key);
		proj.initial_process();
		return;
	}

	log::info("Reloading project config in %s", root);
	config::load(proj, { .uri = uri::from_file_path(tmem, root).to_raw_string(tmem) }, self.allocator);

	List{TextDocumentItem} open_docs;
	open_docs.tinit();
	proj.files.@each(; path, file)
	{
		if (file.is_open) open_docs.push({ .uri = file.uri.to_raw_string(tmem), .language_id = "c3", .version = file.version, .text = file.text.copy(tmem) });
	};

	bool was_initialized = proj.is_initialized;
	ProjectConfig conf = proj.config;
	proj.config = {};
	proj.free();
	proj.init(self.allocator, self.shared_files);
	proj.config = conf;
	// Documents the new config no longer builds become free files; free ones it builds join it.
	foreach (doc : open_docs)
	{
		if (proj.builds_file(uri::parse(tmem, doc.uri).path ?? ""))
		{
			proj.open_file(doc, is_open: true);
		}
		else
		{
			self.default_project.initial_process();
			self.default_project.open_file(doc, is_open: true);
		}
	}
	self.adopt_open_documents(proj, key);
	if (was_initialized) proj.initial_process();
}

fn bool is_queued_path(FileInput* input, any path) @local => input.path == *anycast(path, String)!!;

<*
 After the editor closes the shared stdlib file `key`, makes every project that loaded it as a library
 borrow the shared copy again, re-parsing that copy first when the file on disk changed, as by a save.
*>
fn void ProjectManager.reshare_file(&self, String key)
{
	SourceFile*? shared = self.shared_files.files.get(key);
	if (catch shared) return;
	String? disk = (String)file::load_temp(key);
	if (catch disk) return;

	List{LspProject*} borrowers;
	borrowers.tinit();
	self.@each_project(; LspProject* proj)
	{
		if (try lsp_file = proj.files.get(key))
		{
			bool own_source;
			foreach (&group : proj.source_groups) own_source = own_source || proj.file_matches_patterns(key, group.patterns);
			if (!own_source)
			{
				lsp_file.set_text(proj.allocator, "");
				lsp_file.is_library = true;
				lsp_file.is_open = false;
				proj.process_queue.remove_using_test(&is_queued_path, &key);
				if (try sf = proj.workspace.ctx.files.get(key)) source_file::free(proj.workspace.ctx, sf);
				proj.workspace.clear_diagnostics_for_path(key);
				borrowers.push(proj);
			}
		}
	};

	// No project borrows the old copy any more.
	if (shared.content != disk) context::parse_and_register(self.shared_files, disk, key);
	shared = self.shared_files.files.get(key)!!;
	foreach (proj : borrowers) context::register_borrowed(proj.workspace.ctx, shared);
}

<*
 Processes every project with a root. The default project waits for a file outside all projects.
*>
fn void ProjectManager.initial_process_all(&self)
{
	self.projects.@each(; root, proj)
	{
		proj.initial_process();
	};
}

fn LspProject* ProjectManager.get_or_create_project_for_path(&self, String file_path)
{
	if (file_path.len == 0)
	{
		self.active_project = &self.default_project;
		return &self.default_project;
	}

	// 1. The project with the longest root that builds the file
	String best_root = "";
	LspProject* best_proj = null;
	self.projects.@each(; root, proj)
	{
		if (is_in_dir(file_path, root) && root.len > best_root.len && proj.builds_file(file_path))
		{
			best_root = root;
			best_proj = proj;
		}
	};
	if (best_proj)
	{
		self.active_project = best_proj;
		return best_proj;
	}

	// 2. A project that already loaded the file, as its stdlib or a dependency, keeps it: the one
	// the editor opened it in, so its edits reach one copy; else the active one, as after a
	// go-to-definition from it; else any.
	self.projects.@each(; root, proj)
	{
		if (try file = proj.files.get(file_path))
		{
			if (!best_proj && file.is_open) best_proj = proj;
		}
	};
	if (!best_proj && self.active_project && self.active_project != &self.default_project && self.active_project.files.has_key(file_path))
	{
		best_proj = self.active_project;
	}
	self.projects.@each(; root, proj)
	{
		if (!best_proj && proj.files.has_key(file_path)) best_proj = proj;
	};
	if (best_proj)
	{
		self.active_project = best_proj;
		return best_proj;
	}

	// 3. Walk up to locate enclosing project.json5 / project.json / manifest.json
	if (try enclosing_root = find_enclosing_project_root(file_path))
	{
		if (!self.projects.has_key(enclosing_root))
		{
			LspProject* new_proj = self.register_project(enclosing_root);
			self.adopt_open_documents(new_proj, enclosing_root);
			new_proj.initial_process();
			log::info("Dynamically attached project root: %s", enclosing_root);
		}
		LspProject* proj = self.projects.get(enclosing_root)!!;
		if (proj.builds_file(file_path))
		{
			self.active_project = proj;
			return proj;
		}
	}

	self.default_project.initial_process();
	self.active_project = &self.default_project;
	return &self.default_project;
}

fn LspProject* ProjectManager.get_or_create_project_for_uri(&self, Uri file_uri)
{
	return self.get_or_create_project_for_path(file_uri.path);
}

fn LspProject* ProjectManager.get_active_project(&self)
{
	return self.active_project ? self.active_project : &self.default_project;
}

fn void ProjectManager.update_all(&self)
{
	if (self.default_project.process_queue.len() > 0)
	{
		self.default_project.update();
	}
	self.projects.@each(; root, proj)
	{
		if (proj && proj.process_queue.len() > 0)
		{
			proj.update();
		}
	};
}

<*
 Analyzes one stale file of any project again. Returns whether there was one.
*>
fn bool ProjectManager.analyze_next_stale(&self)
{
	bool analyzed;
	self.@each_project(; LspProject* proj)
	{
		if (!analyzed) analyzed = proj.analyze_next_stale();
	};
	return analyzed;
}

fn void ProjectManager.analyze_all_stale(&self)
{
	self.@each_project(; LspProject* proj)
	{
		proj.analyze_all_stale();
	};
}
