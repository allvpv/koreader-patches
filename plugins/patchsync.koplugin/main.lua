--[[--
Patch sync plugin for KOReader.
Syncs `patches/*.lua` and `plugins/*.koplugin/**` from a configurable GitHub
repository and branch (e.g. `stable` / `testing`), with syntax validation,
SHA-based incremental downloads, and safe manifest-only cleanup.

Config file: `koreader/settings/patchsync.lua`
State file:  `koreader/settings/patchsync_state.lua`
--]]--

local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local JSON = require("json")
local LuaSettings = require("luasettings")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local http = require("socket.http")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local socket = require("socket")
local socketutil = require("socketutil")
local util = require("util")
local _ = require("gettext")
local ffiUtil = require("ffi/util")
local T = ffiUtil.template

local DEFAULT_REPO = "allvpv/koreader-patches"
local DEFAULT_BRANCHES = { "stable", "testing" }
local DEFAULT_BRANCH = "stable"
local BUNDLES_MANIFEST_PATH = "plugins/bundles.json"
local SYNC_SCHEMA_VERSION = 2
local BUNDLE_DOWNLOAD_TOTAL_TIMEOUT = 180
local MAX_REDIRECTS = 5

local PatchSync = WidgetContainer:extend{
    name = "patchsync",
}

local function trim(s)
    return s and util.trim(s) or ""
end

local function isSafeSyncPath(path)
    if type(path) ~= "string" or path == "" then
        return false
    end
    if path:sub(1, 1) == "/" or path:find("..", 1, true) or path:find("\\", 1, true) then
        return false
    end
    if path:match("^patches/[^/]+%.lua$") then
        return true
    end
    if path:match("^plugins/[^/]+%.koplugin/.+$") then
        return true
    end
    return false
end

local function isSafePluginDirName(name)
    return type(name) == "string"
        and name:match("^[%w._%-]+%.koplugin$") ~= nil
        and not name:find("..", 1, true)
        and name ~= "patchsync.koplugin"
end

local function isSafeArchiveRelPath(rel, plugin_dir)
    if type(rel) ~= "string" or rel == "" then
        return false
    end
    if rel:sub(1, 1) == "/" or rel:find("\\", 1, true) then
        return false
    end
    if rel == ".." or rel:match("^%.%./") or rel:match("/%.%./") or rel:match("/%.%.$") then
        return false
    end
    if rel == plugin_dir or rel == (plugin_dir .. "/") then
        return true
    end
    return rel:sub(1, #plugin_dir + 1) == (plugin_dir .. "/")
end

local function resolveLocalPath(rel_path)
    if rel_path:match("^patches/") then
        local filename = rel_path:sub(#"patches/" + 1)
        return DataStorage:getPatchesDir() .. "/" .. filename
    end
    return DataStorage:getDataDir() .. "/" .. rel_path
end

local function removeEmptyParentDirs(filepath, stop_dir)
    local dir = util.splitFilePathName(filepath)
    while dir and #dir > #stop_dir do
        local clean = dir:gsub("/+$", "")
        local clean_stop = stop_dir:gsub("/+$", "")
        if clean == clean_stop or clean:sub(1, #clean_stop) ~= clean_stop then
            break
        end
        if not lfs.rmdir(clean) then
            break
        end
        dir = util.splitFilePathName(clean)
    end
end

local function httpGet(url, extra_headers)
    local sink = {}
    local headers = {
        ["User-Agent"] = socketutil.USER_AGENT or "KOReader-patchsync",
    }
    if extra_headers then
        for k, v in pairs(extra_headers) do
            headers[k] = v
        end
    end
    socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT)
    local code, resp_headers, status = socket.skip(1, http.request{
        url = url,
        method = "GET",
        headers = headers,
        sink = socketutil.table_sink(sink),
    })
    socketutil:reset_timeout()
    if code ~= 200 then
        return nil, string.format("HTTP %s (%s)", tostring(code), tostring(status or "network error"))
    end
    return table.concat(sink), nil, resp_headers
end

local function httpDownloadToFile(url, dest_path)
    if type(url) ~= "string" or not url:match("^https://") then
        return nil, "Only https:// URLs are allowed for plugin bundles"
    end
    local current_url = url
    for _hop = 1, MAX_REDIRECTS do
        local fh, open_err = io.open(dest_path, "wb")
        if not fh then
            return nil, "Cannot open temp file: " .. tostring(open_err)
        end
        local closed = false
        local start_ts = os.time()
        local function sink(chunk)
            if not chunk then
                if not closed then
                    fh:close()
                    closed = true
                end
                return 1
            end
            if os.time() - start_ts > BUNDLE_DOWNLOAD_TOTAL_TIMEOUT then
                if not closed then
                    fh:close()
                    closed = true
                end
                return nil, socketutil.SINK_TIMEOUT_CODE or "sink timeout"
            end
            return fh:write(chunk)
        end

        socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, BUNDLE_DOWNLOAD_TOTAL_TIMEOUT)
        local code, resp_headers, status = socket.skip(1, http.request{
            url = current_url,
            method = "GET",
            redirect = false,
            headers = {
                ["User-Agent"] = socketutil.USER_AGENT or "KOReader-patchsync",
                ["Accept-Encoding"] = "identity",
            },
            sink = sink,
        })
        socketutil:reset_timeout()
        if not closed then
            fh:close()
            closed = true
        end

        if (code == 301 or code == 302 or code == 303 or code == 307 or code == 308)
                and resp_headers and resp_headers.location then
            os.remove(dest_path)
            local loc = resp_headers.location
            if not loc:match("^https://") then
                return nil, "Refused non-HTTPS redirect: " .. tostring(loc)
            end
            current_url = loc
        elseif code == 200 then
            return true
        else
            os.remove(dest_path)
            return nil, string.format("HTTP %s (%s)", tostring(code), tostring(status or "network error"))
        end
    end
    os.remove(dest_path)
    return nil, "Too many redirects"
end

local function computeFileSha256(filepath)
    local sha2 = require("ffi/sha2")
    local fh, err = io.open(filepath, "rb")
    if not fh then
        return nil, "Cannot read downloaded archive: " .. tostring(err)
    end
    local append = sha2.sha256()
    while true do
        local chunk = fh:read(64 * 1024)
        if not chunk then
            break
        end
        append(chunk)
    end
    fh:close()
    local digest = append()
    if type(digest) ~= "string" then
        return nil, "Failed to compute SHA-256"
    end
    return digest:lower()
end

local function checkFileLuaSyntax(filepath)
    local fh, err = io.open(filepath, "rb")
    if not fh then
        return "cannot read " .. filepath .. ": " .. tostring(err)
    end
    local content = fh:read("*a")
    fh:close()
    return util.checkLuaSyntax(content)
end

local function extractBundleArchive(zip_path, plugin_dir, stage_root)
    local Archiver = require("ffi/archiver")
    if util.directoryExists(stage_root) then
        ffiUtil.purgeDir(stage_root)
    end
    util.makePath(stage_root)

    local reader = Archiver.Reader:new()
    if not reader:open(zip_path) then
        return nil, "Cannot open archive: " .. tostring(reader.err or "unknown error")
    end

    local extracted_files = 0
    for entry in reader:iterate() do
        local rel = type(entry.path) == "string" and entry.path:gsub("^%./+", "") or ""
        if rel ~= "" then
            if not isSafeArchiveRelPath(rel, plugin_dir) then
                reader:close()
                return nil, "Unsafe archive path: " .. tostring(entry.path)
            end
            if entry.mode ~= "file" and entry.mode ~= "directory" then
                reader:close()
                return nil, "Unsupported archive entry type (" .. tostring(entry.mode) .. "): " .. tostring(entry.path)
            end
            local dest = stage_root .. "/" .. rel
            if entry.mode == "directory" then
                util.makePath(dest)
            else
                local parent = util.splitFilePathName(dest)
                if parent and parent ~= "" and not util.directoryExists(parent) then
                    util.makePath(parent)
                end
                if not reader:extractToPath(entry.path, dest) then
                    local extract_err = reader.err or ("failed to extract " .. entry.path)
                    reader:close()
                    return nil, extract_err
                end
                extracted_files = extracted_files + 1
            end
        end
    end
    local read_err = reader.err
    reader:close()

    if read_err then
        return nil, "Archive read error: " .. tostring(read_err)
    end
    if extracted_files == 0 then
        return nil, "Archive contained no files"
    end

    local staged_plugin = stage_root .. "/" .. plugin_dir
    local meta_path = staged_plugin .. "/_meta.lua"
    if not util.fileExists(meta_path) then
        return nil, "Archive is missing " .. plugin_dir .. "/_meta.lua"
    end
    local meta_err = checkFileLuaSyntax(meta_path)
    if meta_err then
        return nil, "Lua syntax error in " .. plugin_dir .. "/_meta.lua:\n" .. meta_err
    end
    local main_path = staged_plugin .. "/main.lua"
    if util.fileExists(main_path) then
        local main_err = checkFileLuaSyntax(main_path)
        if main_err then
            return nil, "Lua syntax error in " .. plugin_dir .. "/main.lua:\n" .. main_err
        end
    end

    return true
end

local function installStagedBundle(stage_root, plugin_dir, plugins_root)
    local staged = stage_root .. "/" .. plugin_dir
    local target = plugins_root .. "/" .. plugin_dir
    local backup = plugins_root .. "/.patchsync_old_" .. plugin_dir

    if util.directoryExists(backup) then
        ffiUtil.purgeDir(backup)
    end

    local had_old = util.directoryExists(target)
    if had_old then
        local ok_bk, bk_err = os.rename(target, backup)
        if not ok_bk then
            return nil, "Could not replace existing " .. plugin_dir .. ": " .. tostring(bk_err)
        end
    end

    local ok_mv, mv_err = os.rename(staged, target)
    if not ok_mv then
        if had_old then
            os.rename(backup, target)
        end
        return nil, "Could not install " .. plugin_dir .. ": " .. tostring(mv_err)
    end

    if had_old then
        ffiUtil.purgeDir(backup)
    end
    ffiUtil.purgeDir(stage_root)
    return true
end

function PatchSync:init()
    self.config_path = DataStorage:getSettingsDir() .. "/patchsync.lua"
    self.state_path = DataStorage:getSettingsDir() .. "/patchsync_state.lua"
    self:loadConfig()
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
end

function PatchSync:loadConfig()
    self.config = LuaSettings:open(self.config_path)
    local dirty = false

    local repo = trim(self.config:readSetting("repo"))
    if repo == "" then
        self.config:saveSetting("repo", DEFAULT_REPO)
        dirty = true
    end

    local branches = self.config:readSetting("branches")
    if type(branches) ~= "table" or #branches == 0 then
        branches = { DEFAULT_BRANCHES[1], DEFAULT_BRANCHES[2] }
        self.config:saveSetting("branches", branches)
        dirty = true
    end

    local branch = trim(self.config:readSetting("branch"))
    if branch == "" then
        self.config:saveSetting("branch", branches[1] or DEFAULT_BRANCH)
        dirty = true
    end

    if dirty then
        self.config:flush()
    end

    self.state = LuaSettings:open(self.state_path)
end

function PatchSync:getRepo()
    return trim(self.config:readSetting("repo") or DEFAULT_REPO)
end

function PatchSync:getBranches()
    local branches = self.config:readSetting("branches")
    if type(branches) ~= "table" or #branches == 0 then
        return { DEFAULT_BRANCHES[1], DEFAULT_BRANCHES[2] }
    end
    return branches
end

function PatchSync:getBranch()
    return trim(self.config:readSetting("branch") or DEFAULT_BRANCH)
end

function PatchSync:onDispatcherRegisterActions()
    Dispatcher:registerAction("patchsync_pull", {
        category = "none",
        event = "PatchSyncPull",
        title = _("Patch sync: pull now"),
        general = true,
    })
end

function PatchSync:onPatchSyncPull()
    NetworkMgr:runWhenOnline(function()
        self:pullNow()
    end)
    return true
end

function PatchSync:allManifestFilesExist(manifest)
    for rel_path in pairs(manifest) do
        local target = resolveLocalPath(rel_path)
        local exists = util.fileExists(target)
            or (rel_path:match("^patches/") and util.fileExists(target .. ".disabled"))
        if not exists then
            return false
        end
    end
    return true
end

function PatchSync:allBundlesExist(bundles)
    local plugins_root = DataStorage:getDataDir() .. "/plugins"
    for plugin_dir in pairs(bundles) do
        local meta = plugins_root .. "/" .. plugin_dir .. "/_meta.lua"
        if not util.fileExists(meta) then
            return false
        end
    end
    return true
end

function PatchSync:runSync(on_status)
    -- Reload config from disk in case the user hand-edited settings/patchsync.lua
    self:loadConfig()

    local repo = self:getRepo()
    local branch = self:getBranch()
    if not repo:match("^[%w._%-]+/[%w._%-]+$") then
        return nil, T(_("Invalid repo format: %1 (expected owner/repo)."), repo)
    end
    if branch == "" then
        return nil, _("Branch name is empty.")
    end

    local api_headers = { ["Accept"] = "application/vnd.github+json" }

    -- 1. Resolve branch head commit SHA (uncached, single fast call)
    local ref_url = string.format(
        "https://api.github.com/repos/%s/git/ref/heads/%s",
        repo, util.urlEncode(branch, "/")
    )
    local ref_body, err = httpGet(ref_url, api_headers)
    if not ref_body then
        return nil, T(_("Could not fetch branch '%1' from %2:\n%3"), branch, repo, err)
    end
    local ok, ref_data = pcall(JSON.decode, ref_body)
    local commit_sha = ok and ref_data and ref_data.object and ref_data.object.sha
    if not commit_sha then
        return nil, T(_("Unexpected GitHub response for branch '%1'."), branch)
    end

    local prev_schema = self.state:readSetting("schema_version")
    local prev_manifest = self.state:readSetting("manifest") or {}
    local prev_bundles = self.state:readSetting("bundles") or {}
    local prev_repo = self.state:readSetting("last_repo")
    local prev_branch = self.state:readSetting("last_branch")
    local prev_commit = self.state:readSetting("last_commit")

    if prev_schema == SYNC_SCHEMA_VERSION
            and prev_repo == repo and prev_branch == branch and prev_commit == commit_sha
            and self:allManifestFilesExist(prev_manifest)
            and self:allBundlesExist(prev_bundles) then
        return {
            up_to_date = true,
            branch = branch,
            short_sha = commit_sha:sub(1, 7),
            added = 0, updated = 0, removed = 0,
        }
    end

    -- 2. Fetch entire recursive file tree at this exact commit SHA (1 API call)
    local tree_url = string.format(
        "https://api.github.com/repos/%s/git/trees/%s?recursive=1",
        repo, commit_sha
    )
    local tree_body, tree_err = httpGet(tree_url, api_headers)
    if not tree_body then
        return nil, T(_("Could not fetch repository tree:\n%1"), tree_err)
    end
    local ok_tree, tree_data = pcall(JSON.decode, tree_body)
    if not ok_tree or type(tree_data) ~= "table" or type(tree_data.tree) ~= "table" then
        return nil, _("Could not parse repository tree JSON.")
    end
    if tree_data.truncated then
        return nil, _("Repository tree was truncated by GitHub API; aborting for safety.")
    end

    -- 3. Collect all syncable blobs under patches/ and plugins/*.koplugin/, plus optional bundles.json
    local remote_files = {}
    local remote_plugin_dirs = {}
    local has_bundles_manifest = false
    for _, entry in ipairs(tree_data.tree) do
        if entry.type == "blob" and entry.sha then
            if isSafeSyncPath(entry.path) then
                remote_files[entry.path] = entry.sha
                local pdir = entry.path:match("^plugins/([^/]+%.koplugin)/")
                if pdir then
                    remote_plugin_dirs[pdir] = true
                end
            elseif entry.path == BUNDLES_MANIFEST_PATH then
                has_bundles_manifest = true
            end
        end
    end

    -- 3b. Parse optional plugins/bundles.json (external release-zip plugins)
    local remote_bundles = {}
    if has_bundles_manifest then
        local bundles_url = string.format(
            "https://raw.githubusercontent.com/%s/%s/%s",
            repo, commit_sha, BUNDLES_MANIFEST_PATH
        )
        local bundles_body, b_err = httpGet(bundles_url)
        if not bundles_body then
            return nil, T(_("Failed to download %1:\n%2"), BUNDLES_MANIFEST_PATH, b_err)
        end
        local ok_b, parsed = pcall(JSON.decode, bundles_body)
        if not ok_b or type(parsed) ~= "table" then
            return nil, T(_("Invalid JSON in %1."), BUNDLES_MANIFEST_PATH)
        end
        for plugin_dir, spec in pairs(parsed) do
            if not isSafePluginDirName(plugin_dir) then
                return nil, T(_("Invalid bundle plugin name in %1: %2"), BUNDLES_MANIFEST_PATH, tostring(plugin_dir))
            end
            if remote_plugin_dirs[plugin_dir] then
                return nil, T(_("Plugin %1 is listed in both plugins/ and %2."), plugin_dir, BUNDLES_MANIFEST_PATH)
            end
            if type(spec) ~= "table" or type(spec.url) ~= "string" or not spec.url:match("^https://") then
                return nil, T(_("Invalid https:// URL for bundle %1."), plugin_dir)
            end
            local sha256 = type(spec.sha256) == "string" and spec.sha256:lower() or ""
            if not sha256:match("^[0-9a-f]+$") or #sha256 ~= 64 then
                return nil, T(_("Invalid SHA-256 for bundle %1."), plugin_dir)
            end
            remote_bundles[plugin_dir] = {
                url = spec.url,
                sha256 = sha256,
                version = type(spec.version) == "string" and spec.version or "",
            }
        end
    end

    -- 4. Download only new or changed files (or missing on disk) from the exact commit SHA
    local downloads = {}
    local to_add, to_update = {}, {}
    for rel_path, blob_sha in pairs(remote_files) do
        local target = resolveLocalPath(rel_path)
        local is_patch = rel_path:match("^patches/") ~= nil
        local disabled_path = is_patch and (target .. ".disabled") or nil
        local on_disk = util.fileExists(target) or (disabled_path and util.fileExists(disabled_path))
        local prev_sha = prev_manifest[rel_path]

        if prev_sha ~= blob_sha or not on_disk then
            local raw_url = string.format(
                "https://raw.githubusercontent.com/%s/%s/%s",
                repo, commit_sha, util.urlEncode(rel_path, "/")
            )
            local content, dl_err = httpGet(raw_url)
            if not content then
                return nil, T(_("Failed to download %1:\n%2"), rel_path, dl_err)
            end
            if rel_path:match("%.lua$") then
                local syntax_err = util.checkLuaSyntax(content)
                if syntax_err then
                    return nil, T(_("Lua syntax error in %1; sync aborted:\n%2"), rel_path, syntax_err)
                end
            end
            downloads[rel_path] = content
            if prev_sha == nil then
                to_add[#to_add + 1] = rel_path
            else
                to_update[#to_update + 1] = rel_path
            end
        end
    end

    -- 4b. Download, verify SHA-256, and stage changed/missing release-zip bundles
    local plugins_root = DataStorage:getDataDir() .. "/plugins"
    util.makePath(plugins_root)
    local staged_bundles = {}
    local function cleanupStagedBundles()
        for _, item in ipairs(staged_bundles) do
            if util.directoryExists(item.stage_root) then
                ffiUtil.purgeDir(item.stage_root)
            end
        end
    end

    for plugin_dir, spec in pairs(remote_bundles) do
        local prev_spec = prev_bundles[plugin_dir]
        local on_disk = util.fileExists(plugins_root .. "/" .. plugin_dir .. "/_meta.lua")
        if not prev_spec or prev_spec.sha256 ~= spec.sha256 or not on_disk then
            local label = spec.version ~= "" and (plugin_dir .. " (" .. spec.version .. ")") or plugin_dir
            if on_status then
                on_status(T(_("Downloading %1…"), label))
            end
            local tmp_zip = plugins_root .. "/.patchsync_tmp_" .. plugin_dir .. ".zip"
            local stage_root = plugins_root .. "/.patchsync_stage_" .. plugin_dir
            local ok_dl, dl_err = httpDownloadToFile(spec.url, tmp_zip)
            if not ok_dl then
                cleanupStagedBundles()
                return nil, T(_("Failed to download %1:\n%2"), label, dl_err)
            end
            local actual_sha, sha_err = computeFileSha256(tmp_zip)
            if not actual_sha then
                os.remove(tmp_zip)
                cleanupStagedBundles()
                return nil, T(_("Could not verify SHA-256 for %1:\n%2"), label, sha_err)
            end
            if actual_sha ~= spec.sha256 then
                os.remove(tmp_zip)
                cleanupStagedBundles()
                return nil, T(_("SHA-256 mismatch for %1; sync aborted."), label)
            end
            if on_status then
                on_status(T(_("Extracting %1…"), label))
            end
            local ok_ex, ex_err = extractBundleArchive(tmp_zip, plugin_dir, stage_root)
            os.remove(tmp_zip)
            if not ok_ex then
                if util.directoryExists(stage_root) then
                    ffiUtil.purgeDir(stage_root)
                end
                cleanupStagedBundles()
                return nil, T(_("Failed to extract %1:\n%2"), label, ex_err)
            end
            staged_bundles[#staged_bundles + 1] = {
                plugin_dir = plugin_dir,
                stage_root = stage_root,
                is_new = (prev_spec == nil),
            }
        end
    end

    -- 5. Write validated downloads to disk (preserving .disabled state for patches)
    for rel_path, content in pairs(downloads) do
        local target = resolveLocalPath(rel_path)
        if rel_path:match("^patches/") and util.fileExists(target .. ".disabled")
                and not util.fileExists(target) then
            target = target .. ".disabled"
        end
        local parent = util.splitFilePathName(target)
        if parent and not util.directoryExists(parent) then
            util.makePath(parent)
        end
        local ok_write = util.writeToFile(content, target, true)
        if not ok_write then
            cleanupStagedBundles()
            return nil, T(_("Failed to write %1"), target)
        end
    end

    -- 5b. Atomically install staged release-zip bundles
    for _, item in ipairs(staged_bundles) do
        local ok_inst, inst_err = installStagedBundle(item.stage_root, item.plugin_dir, plugins_root)
        if not ok_inst then
            cleanupStagedBundles()
            return nil, inst_err
        end
        if item.is_new then
            to_add[#to_add + 1] = "plugins/" .. item.plugin_dir
        else
            to_update[#to_update + 1] = "plugins/" .. item.plugin_dir
        end
    end

    -- 6. Remove files previously managed by patchsync that are no longer on this branch
    --    (never auto-delete patchsync itself so the user can always switch branches back)
    local to_remove = {}
    for rel_path in pairs(prev_manifest) do
        if remote_files[rel_path] == nil and not rel_path:match("^plugins/patchsync%.koplugin/") then
            local target = resolveLocalPath(rel_path)
            local removed_any = false
            if util.fileExists(target) then
                os.remove(target)
                removed_any = true
            end
            if rel_path:match("^patches/") and util.fileExists(target .. ".disabled") then
                os.remove(target .. ".disabled")
                removed_any = true
            end
            if rel_path:match("^plugins/") then
                removeEmptyParentDirs(target, plugins_root)
            end
            if removed_any then
                to_remove[#to_remove + 1] = rel_path
            end
        end
    end

    -- 6b. Remove release-zip bundles previously managed by patchsync that are no longer on this branch
    for plugin_dir in pairs(prev_bundles) do
        if remote_bundles[plugin_dir] == nil and isSafePluginDirName(plugin_dir) then
            local target = plugins_root .. "/" .. plugin_dir
            if util.directoryExists(target) then
                ffiUtil.purgeDir(target)
                to_remove[#to_remove + 1] = "plugins/" .. plugin_dir
            end
        end
    end

    -- 7. Persist new manifest & sync state
    self.state:saveSetting("schema_version", SYNC_SCHEMA_VERSION)
    self.state:saveSetting("manifest", remote_files)
    self.state:saveSetting("bundles", remote_bundles)
    self.state:saveSetting("last_repo", repo)
    self.state:saveSetting("last_branch", branch)
    self.state:saveSetting("last_commit", commit_sha)
    self.state:flush()

    return {
        up_to_date = (#to_add == 0 and #to_update == 0 and #to_remove == 0),
        branch = branch,
        short_sha = commit_sha:sub(1, 7),
        added = #to_add,
        updated = #to_update,
        removed = #to_remove,
    }
end

function PatchSync:pullNow()
    local progress = InfoMessage:new{
        text = T(_("Syncing patches & plugins (%1)…"), self:getBranch()),
    }
    UIManager:show(progress)
    UIManager:forceRePaint()

    local function on_status(msg)
        if progress then
            UIManager:close(progress)
        end
        progress = InfoMessage:new{ text = msg }
        UIManager:show(progress)
        UIManager:forceRePaint()
    end

    local res, err = self:runSync(on_status)
    if progress then
        UIManager:close(progress)
    end

    if not res then
        logger.warn("PatchSync failed:", err)
        UIManager:show(InfoMessage:new{
            text = err,
        })
        return
    end

    if res.up_to_date then
        UIManager:show(InfoMessage:new{
            text = T(_("Already up to date (%1 @ %2)."), res.branch, res.short_sha),
            timeout = 3,
        })
        return
    end

    local msg = T(
        _("Synced %1 @ %2:\n• Added: %3\n• Updated: %4\n• Removed: %5\n\nRestart KOReader to apply changes?"),
        res.branch, res.short_sha, res.added, res.updated, res.removed
    )
    UIManager:askForRestart(msg)
end

function PatchSync:editRepo(touchmenu_instance)
    local dlg
    dlg = InputDialog:new{
        title = _("GitHub repository (owner/repo)"),
        input = self:getRepo(),
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        UIManager:close(dlg)
                    end,
                },
                {
                    text = _("Save"),
                    is_enter_default = true,
                    callback = function()
                        local val = trim(dlg:getInputText())
                        if val:match("^[%w._%-]+/[%w._%-]+$") then
                            self.config:saveSetting("repo", val)
                            self.config:flush()
                            UIManager:close(dlg)
                            if touchmenu_instance then touchmenu_instance:updateItems() end
                        else
                            UIManager:show(InfoMessage:new{
                                text = _("Please enter a repository as owner/repo."),
                                timeout = 3,
                            })
                        end
                    end,
                },
            },
        },
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

function PatchSync:editBranches(touchmenu_instance)
    local dlg
    dlg = InputDialog:new{
        title = _("Branches (comma-separated)"),
        input = table.concat(self:getBranches(), ", "),
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        UIManager:close(dlg)
                    end,
                },
                {
                    text = _("Save"),
                    is_enter_default = true,
                    callback = function()
                        local list = {}
                        for item in dlg:getInputText():gmatch("[^,]+") do
                            local b = trim(item)
                            if b ~= "" then
                                list[#list + 1] = b
                            end
                        end
                        if #list == 0 then
                            UIManager:show(InfoMessage:new{
                                text = _("Enter at least one branch name."),
                                timeout = 3,
                            })
                            return
                        end
                        self.config:saveSetting("branches", list)
                        local current = self:getBranch()
                        local found = false
                        for _, b in ipairs(list) do
                            if b == current then found = true; break end
                        end
                        if not found then
                            self.config:saveSetting("branch", list[1])
                        end
                        self.config:flush()
                        UIManager:close(dlg)
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end,
                },
            },
        },
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

function PatchSync:showStatus()
    self:loadConfig()
    local manifest = self.state:readSetting("manifest") or {}
    local n_patches, n_plugins = 0, 0
    local plugin_names = {}
    for rel_path in pairs(manifest) do
        if rel_path:match("^patches/") then
            n_patches = n_patches + 1
        else
            local pname = rel_path:match("^plugins/([^/]+)/")
            if pname and not plugin_names[pname] then
                plugin_names[pname] = true
                n_plugins = n_plugins + 1
            end
        end
    end
    local last_commit = self.state:readSetting("last_commit")
    local last_branch = self.state:readSetting("last_branch")
    local synced_str = last_commit and string.format("%s @ %s", tostring(last_branch), last_commit:sub(1, 7))
        or _("never")
    UIManager:show(InfoMessage:new{
        text = T(
            _("Repo: %1\nActive branch: %2\nLast synced: %3\nManaged: %4 patches, %5 plugins\n\nConfig: settings/patchsync.lua"),
            self:getRepo(), self:getBranch(), synced_str, n_patches, n_plugins
        ),
    })
end

function PatchSync:buildBranchSubMenu()
    local items = {}
    for _, b in ipairs(self:getBranches()) do
        items[#items + 1] = {
            text = b,
            radio = true,
            checked_func = function()
                return self:getBranch() == b
            end,
            callback = function(touchmenu_instance)
                local changed = (self:getBranch() ~= b)
                self.config:saveSetting("branch", b)
                self.config:flush()
                if touchmenu_instance then touchmenu_instance:updateItems() end
                if changed then
                    UIManager:show(ConfirmBox:new{
                        text = T(_("Switched to '%1'. Pull now?"), b),
                        ok_text = _("Pull now"),
                        ok_callback = function()
                            NetworkMgr:runWhenOnline(function()
                                self:pullNow()
                            end)
                        end,
                    })
                end
            end,
        }
    end
    return items
end

function PatchSync:addToMainMenu(menu_items)
    menu_items.patchsync = {
        text = _("Patch sync"),
        sorting_hint = "more_tools",
        sub_item_table = {
            {
                text_func = function()
                    return T(_("Pull now (%1)"), self:getBranch())
                end,
                keep_menu_open = true,
                callback = function()
                    NetworkMgr:runWhenOnline(function()
                        self:pullNow()
                    end)
                end,
            },
            {
                text_func = function()
                    return T(_("Branch: %1"), self:getBranch())
                end,
                sub_item_table_func = function()
                    return self:buildBranchSubMenu()
                end,
            },
            {
                text = _("Settings"),
                sub_item_table = {
                    {
                        text_func = function()
                            return T(_("Repository: %1"), self:getRepo())
                        end,
                        keep_menu_open = true,
                        callback = function(touchmenu_instance)
                            self:editRepo(touchmenu_instance)
                        end,
                    },
                    {
                        text_func = function()
                            return T(_("Branches: %1"), table.concat(self:getBranches(), ", "))
                        end,
                        keep_menu_open = true,
                        callback = function(touchmenu_instance)
                            self:editBranches(touchmenu_instance)
                        end,
                    },
                },
            },
            {
                text = _("Sync status"),
                keep_menu_open = true,
                callback = function()
                    self:showStatus()
                end,
            },
        },
    }
end

return PatchSync
