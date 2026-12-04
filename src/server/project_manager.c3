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
	foreach (name : config::PROJECT_CONFIG_NAMES)
	{
		if (file::exists(string::tformat("%s/%s", dir_clean, name))) return true;
	}
	return file::exists(string::tformat("%s/%s", dir_clean, config::MANIFEST_CONFIG_NAME));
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

fn void ProjectManager.add_workspace_folder(&self, WorkspaceFolder wf)
{
	Uri? u = uri::parse(tmem, wf.uri);
	if (catch u) return;

	String root_str = u.path;
	Path? root_p = path::tnew(root_str);
	if (catch root_p) return;

	if (is_project_root_dir(root_p))
	{
		if (!self.projects.has_key(root_str))
		{
			LspProject* proj = alloc::new(self.allocator, LspProject);
			proj.init(self.allocator, self.shared_files);
			config::load(proj, wf, self.allocator);
			self.projects.set(root_str, proj);
			log::info("Registered project root: %s", root_str);
		}
		return;
	}

	// Fallback when root folder has no project file: configure default_project
	config::load(&self.default_project, wf, self.allocator);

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
					LspProject* sub_proj_inst = alloc::new(self.allocator, LspProject);
					sub_proj_inst.init(self.allocator, self.shared_files);

					Uri sub_u = uri::from_file_path(tmem, sub_str);
					WorkspaceFolder sub_wf = {
						.uri = sub_u.to_raw_string(tmem),
						.name = (String)entry
					};
					config::load(sub_proj_inst, sub_wf, self.allocator);
					self.projects.set(sub_str, sub_proj_inst);
					log::info("Discovered subproject root: %s", sub_str);
				}
			}
		}
	}
}

<*
 Rebuilds the project rooted at `root` from its rewritten config, keeping the editor's open documents.
 A config that fails to load leaves the previous one in place.
*>
fn void ProjectManager.reload_config(&self, String root)
{
	String key = uri::normalize_path(tmem, root).trim_right("/");
	LspProject* proj;
	self.projects.@each(; proj_root, p)
	{
		if (uri::normalize_path(tmem, proj_root).trim_right("/") == key) proj = p;
	};
	if (!proj && uri::normalize_path(tmem, self.default_project.config.root_path).trim_right("/") == key) proj = &self.default_project;
	if (!proj) return;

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
	foreach (doc : open_docs) proj.open_file(doc, is_open: true);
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
 Processes every project. A default project without a root waits for a file outside all projects.
*>
fn void ProjectManager.initial_process_all(&self)
{
	if (self.default_project.config.root_path.len > 0) self.default_project.initial_process();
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

	// 1. Longest prefix match against known project roots
	String best_root = "";
	LspProject* best_proj = null;
	self.projects.@each(; root, proj)
	{
		if (is_in_dir(file_path, root))
		{
			if (root.len > best_root.len)
			{
				best_root = root;
				best_proj = proj;
			}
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
		if (try LspProject* existing = self.projects.get(enclosing_root))
		{
			self.active_project = existing;
			return existing;
		}

		LspProject* new_proj = alloc::new(self.allocator, LspProject);
		new_proj.init(self.allocator, self.shared_files);

		Uri root_u = uri::from_file_path(tmem, enclosing_root);
		WorkspaceFolder wf = {
			.uri = root_u.to_raw_string(tmem),
			.name = "",
		};

		config::load(new_proj, wf, self.allocator);
		new_proj.initial_process();

		self.projects.set(enclosing_root, new_proj);
		log::info("Dynamically attached project root: %s", enclosing_root);

		self.active_project = new_proj;
		return new_proj;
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
