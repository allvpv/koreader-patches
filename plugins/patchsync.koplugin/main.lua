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
local T = require("ffi/util").template

local DEFAULT_REPO = "allvpv/koreader-patches"
local DEFAULT_BRANCHES = { "stable", "testing" }
local DEFAULT_BRANCH = "stable"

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

function PatchSync:runSync()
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

    local prev_manifest = self.state:readSetting("manifest") or {}
    local prev_repo = self.state:readSetting("last_repo")
    local prev_branch = self.state:readSetting("last_branch")
    local prev_commit = self.state:readSetting("last_commit")

    if prev_repo == repo and prev_branch == branch and prev_commit == commit_sha
            and self:allManifestFilesExist(prev_manifest) then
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

    -- 3. Collect all syncable blobs under patches/ and plugins/*.koplugin/
    local remote_files = {}
    for _, entry in ipairs(tree_data.tree) do
        if entry.type == "blob" and isSafeSyncPath(entry.path) and entry.sha then
            remote_files[entry.path] = entry.sha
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
            return nil, T(_("Failed to write %1"), target)
        end
    end

    -- 6. Remove files previously managed by patchsync that are no longer on this branch
    --    (never auto-delete patchsync itself so the user can always switch branches back)
    local to_remove = {}
    local plugins_root = DataStorage:getDataDir() .. "/plugins"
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

    -- 7. Persist new manifest & sync state
    self.state:saveSetting("manifest", remote_files)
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

    local res, err = self:runSync()
    UIManager:close(progress)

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
