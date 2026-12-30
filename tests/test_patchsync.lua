-- Unit tests for plugins/patchsync.koplugin/main.lua

local tmpdir = "/tmp/test_patchsync_" .. tostring(os.time())
os.execute("rm -rf " .. tmpdir .. " && mkdir -p " .. tmpdir .. "/settings " .. tmpdir .. "/patches " .. tmpdir .. "/plugins")

-- Minimal filesystem helpers matching KOReader's util & lfs
local function file_exists(path)
    local f = io.open(path, "rb")
    if f then f:close(); return true end
    return false
end

local function read_file(path)
    local f = assert(io.open(path, "rb"))
    local s = f:read("*a")
    f:close()
    return s
end

local settings_store = {}
local http_responses = {}
local http_calls = {}
local last_restart_msg = nil
local last_info_msg = nil

package.loaded["datastorage"] = {
    getDataDir = function() return tmpdir end,
    getSettingsDir = function() return tmpdir .. "/settings" end,
    getPatchesDir = function() return tmpdir .. "/patches" end,
}
package.loaded["dispatcher"] = { registerAction = function() end }
package.loaded["ui/widget/confirmbox"] = { new = function(_, o) return o end }
package.loaded["ui/widget/infomessage"] = {
    new = function(_, o) last_info_msg = o.text; return o end,
}
package.loaded["ui/widget/inputdialog"] = { new = function(_, o) return o end }
package.loaded["ui/network/manager"] = { runWhenOnline = function(_, cb) cb() end }
package.loaded["ui/uimanager"] = {
    show = function() end,
    close = function() end,
    forceRePaint = function() end,
    askForRestart = function(_, msg) last_restart_msg = msg end,
}
package.loaded["ui/widget/container/widgetcontainer"] = {
    extend = function(self, o)
        o = o or {}
        setmetatable(o, { __index = self })
        return o
    end,
}
package.loaded["luasettings"] = {
    open = function(_, path)
        settings_store[path] = settings_store[path] or {}
        local data = settings_store[path]
        return {
            readSetting = function(_, k) return data[k] end,
            saveSetting = function(_, k, v) data[k] = v end,
            flush = function() end,
        }
    end,
}
package.loaded["json"] = {
    decode = function(s)
        local lua_str = s:gsub("%[", "{"):gsub("%]", "}"):gsub('"([^"]+)":', '["%1"]=')
        return assert(loadstring("return " .. lua_str))()
    end,
}
package.loaded["libs/libkoreader-lfs"] = {
    rmdir = function(p)
        return os.execute("rmdir '" .. p .. "' 2>/dev/null") == 0
    end,
}
package.loaded["logger"] = { warn = function() end, dbg = function() end }
package.loaded["gettext"] = function(s) return s end
package.loaded["ffi/util"] = {
    template = function(fmt, ...)
        local args = { ... }
        return (fmt:gsub("%%(%d+)", function(n) return tostring(args[tonumber(n)]) end))
    end,
    purgeDir = function(dir)
        return os.execute("rm -rf '" .. dir .. "'") == 0
    end,
}
package.loaded["ffi/sha2"] = {
    sha256 = function()
        local chunks = {}
        return function(chunk)
            if chunk then
                chunks[#chunks + 1] = chunk
            else
                local data = table.concat(chunks)
                local p = tmpdir .. "/.mock_sha_input"
                local fh = assert(io.open(p, "wb"))
                fh:write(data)
                fh:close()
                local pipe = assert(io.popen("sha256sum '" .. p .. "'"))
                local out = pipe:read("*a")
                pipe:close()
                os.remove(p)
                return out:match("^([0-9a-f]+)")
            end
        end
    end,
}
package.loaded["ffi/archiver"] = {
    Reader = (function()
        local R = {}
        function R:new()
            return setmetatable({ err = nil }, { __index = self })
        end
        function R:open(path)
            local fh = io.open(path, "rb")
            if not fh then
                self.err = "open failed"
                return nil
            end
            local raw = fh:read("*a")
            fh:close()
            local fn, lerr = loadstring(raw)
            if not fn then
                self.err = "corrupt archive: " .. tostring(lerr)
                return nil
            end
            self._entries = fn()
            self._by_path = {}
            for _, e in ipairs(self._entries) do
                self._by_path[e.path] = e
            end
            return true
        end
        function R:iterate()
            local i = 0
            return function()
                i = i + 1
                return self._entries[i]
            end
        end
        function R:extractToPath(key, dest)
            local e = self._by_path[key]
            if not e then
                self.err = "missing entry"
                return false
            end
            local fh = io.open(dest, "wb")
            if not fh then
                self.err = "cannot write " .. dest
                return false
            end
            fh:write(e.content or "")
            fh:close()
            return true
        end
        function R:close() end
        return R
    end)(),
}
package.loaded["socket"] = {
    skip = function(_, _, ...) return ... end,
}
package.loaded["socketutil"] = {
    USER_AGENT = "KOReader-test",
    FILE_BLOCK_TIMEOUT = 15,
    FILE_TOTAL_TIMEOUT = 60,
    set_timeout = function() end,
    reset_timeout = function() end,
    table_sink = function(t)
        return function(chunk)
            if chunk then t[#t + 1] = chunk end
            return 1
        end
    end,
}
package.loaded["socket.http"] = {
    request = function(req)
        http_calls[#http_calls + 1] = req.url
        local resp = http_responses[req.url]
        if not resp then
            return 1, 404, {}, "404 Not Found"
        end
        if resp.body then
            req.sink(resp.body)
        end
        req.sink(nil)
        return 1, resp.code or 200, resp.headers or {}, resp.status or "200 OK"
    end,
}
package.loaded["util"] = {
    trim = function(s)
        local from = s:match("^%s*()")
        return from > #s and "" or s:match(".*%S", from)
    end,
    urlEncode = function(url, preserve)
        preserve = preserve or ""
        return (url:gsub("([^%w%-%._~" .. preserve .. "])", function(c)
            return string.format("%%%02X", string.byte(c))
        end))
    end,
    fileExists = file_exists,
    directoryExists = function(p)
        return os.execute("test -d '" .. p .. "'") == 0
    end,
    makePath = function(p)
        return os.execute("mkdir -p '" .. p .. "'") == 0
    end,
    splitFilePathName = function(file)
        if not file or file == "" then return "", "" end
        if not file:find("/", 1, true) then return "", file end
        return file:match("(.*/)(.*)")
    end,
    writeToFile = function(data, filepath)
        local f = io.open(filepath, "wb")
        if not f then return nil end
        f:write(data)
        f:close()
        return true
    end,
    checkLuaSyntax = function(lua_text)
        local ok, err = loadstring(lua_text)
        if ok then return nil end
        return err
    end,
}

-- Seed a manual user patch that patchsync must NEVER touch
local manual_patch = tmpdir .. "/patches/10-knuth-cre.lua"
local f = assert(io.open(manual_patch, "wb"))
f:write("-- user manual patch\n")
f:close()

local PatchSync = assert(loadfile("plugins/patchsync.koplugin/main.lua"))()
local ps = setmetatable({
    ui = { menu = { registerToMainMenu = function() end } },
}, { __index = PatchSync })
ps:init()

-- Verify default config initialized
assert(ps:getRepo() == "allvpv/koreader-patches")
assert(ps:getBranch() == "stable")
assert(#ps:getBranches() == 2)

-- Test 1: Initial sync on stable (also ignores unsafe paths & README.md)
local sha_s1 = "1111111111111111111111111111111111111111"
http_responses = {
    ["https://api.github.com/repos/allvpv/koreader-patches/git/ref/heads/stable"] = {
        body = '{"object":{"sha":"' .. sha_s1 .. '"}}',
    },
    ["https://api.github.com/repos/allvpv/koreader-patches/git/trees/" .. sha_s1 .. "?recursive=1"] = {
        body = '{"truncated":false,"tree":['
            .. '{"path":"README.md","type":"blob","sha":"r1"},'
            .. '{"path":"patches/2-dict-exact-match-first.lua","type":"blob","sha":"d1"},'
            .. '{"path":"patches/../evil.lua","type":"blob","sha":"bad"},'
            .. '{"path":"plugins/patchsync.koplugin/main.lua","type":"blob","sha":"p1"},'
            .. '{"path":"plugins/demo.koplugin/main.lua","type":"blob","sha":"dm1"}'
            .. ']}',
    },
    ["https://raw.githubusercontent.com/allvpv/koreader-patches/" .. sha_s1 .. "/patches/2-dict-exact-match-first.lua"] = {
        body = "return 1\n",
    },
    ["https://raw.githubusercontent.com/allvpv/koreader-patches/" .. sha_s1 .. "/plugins/patchsync.koplugin/main.lua"] = {
        body = "return 'self'\n",
    },
    ["https://raw.githubusercontent.com/allvpv/koreader-patches/" .. sha_s1 .. "/plugins/demo.koplugin/main.lua"] = {
        body = "return 'demo'\n",
    },
}
http_calls = {}
local res, err = ps:runSync()
assert(res and not err, "Test 1 failed: " .. tostring(err))
assert(res.added == 3 and res.updated == 0 and res.removed == 0 and not res.up_to_date)
assert(read_file(tmpdir .. "/patches/2-dict-exact-match-first.lua") == "return 1\n")
assert(read_file(tmpdir .. "/plugins/demo.koplugin/main.lua") == "return 'demo'\n")
assert(not file_exists(tmpdir .. "/README.md"))
assert(not file_exists(tmpdir .. "/evil.lua"))
assert(file_exists(manual_patch))

-- Test 2: Re-sync when unchanged makes ONLY 1 HTTP call (ref check)
http_calls = {}
res, err = ps:runSync()
assert(res and res.up_to_date and #http_calls == 1, "Test 2 failed: calls=" .. tostring(#http_calls))

-- Test 3: User disables a managed patch -> update writes to .disabled, preserving disabled state
os.rename(tmpdir .. "/patches/2-dict-exact-match-first.lua", tmpdir .. "/patches/2-dict-exact-match-first.lua.disabled")
ps.config:saveSetting("branch", "testing")
local sha_t1 = "2222222222222222222222222222222222222222"
http_responses["https://api.github.com/repos/allvpv/koreader-patches/git/ref/heads/testing"] = {
    body = '{"object":{"sha":"' .. sha_t1 .. '"}}',
}
http_responses["https://api.github.com/repos/allvpv/koreader-patches/git/trees/" .. sha_t1 .. "?recursive=1"] = {
    body = '{"truncated":false,"tree":['
        .. '{"path":"patches/2-dict-exact-match-first.lua","type":"blob","sha":"d2"},'
        .. '{"path":"patches/2-screensaver-progress-bar.lua","type":"blob","sha":"s1"},'
        .. '{"path":"plugins/patchsync.koplugin/main.lua","type":"blob","sha":"p1"}'
        .. ']}',
}
http_responses["https://raw.githubusercontent.com/allvpv/koreader-patches/" .. sha_t1 .. "/patches/2-dict-exact-match-first.lua"] = {
    body = "return 2\n",
}
http_responses["https://raw.githubusercontent.com/allvpv/koreader-patches/" .. sha_t1 .. "/patches/2-screensaver-progress-bar.lua"] = {
    body = "return 'bar'\n",
}
http_calls = {}
res, err = ps:runSync()
assert(res and not err, "Test 3 failed: " .. tostring(err))
assert(res.added == 1 and res.updated == 1 and res.removed == 1)
-- Unchanged patchsync/main.lua (sha p1) was NOT re-downloaded: only ref + tree + 2 changed files = 4 calls
assert(#http_calls == 4, "Test 3 expected 4 HTTP calls, got " .. tostring(#http_calls))
-- Disabled patch stayed disabled and received updated content
assert(not file_exists(tmpdir .. "/patches/2-dict-exact-match-first.lua"))
assert(read_file(tmpdir .. "/patches/2-dict-exact-match-first.lua.disabled") == "return 2\n")
-- New testing patch installed
assert(read_file(tmpdir .. "/patches/2-screensaver-progress-bar.lua") == "return 'bar'\n")
-- Removed demo.koplugin cleaned up (including empty dir)
assert(not file_exists(tmpdir .. "/plugins/demo.koplugin/main.lua"))
assert(os.execute("test -d '" .. tmpdir .. "/plugins/demo.koplugin'") ~= 0)
-- Manual patch untouched
assert(file_exists(manual_patch))

-- Test 4: Syntax error aborts cleanly without touching existing files
local sha_bad = "3333333333333333333333333333333333333333"
http_responses["https://api.github.com/repos/allvpv/koreader-patches/git/ref/heads/testing"] = {
    body = '{"object":{"sha":"' .. sha_bad .. '"}}',
}
http_responses["https://api.github.com/repos/allvpv/koreader-patches/git/trees/" .. sha_bad .. "?recursive=1"] = {
    body = '{"truncated":false,"tree":['
        .. '{"path":"patches/2-screensaver-progress-bar.lua","type":"blob","sha":"s_broken"}'
        .. ']}',
}
http_responses["https://raw.githubusercontent.com/allvpv/koreader-patches/" .. sha_bad .. "/patches/2-screensaver-progress-bar.lua"] = {
    body = "function broken( end\n",
}
res, err = ps:runSync()
assert(res == nil and err and err:find("syntax error", 1, true), "Test 4 should reject syntax error")
assert(read_file(tmpdir .. "/patches/2-screensaver-progress-bar.lua") == "return 'bar'\n")

-- Test 5: Switching to branch that omits patchsync.koplugin NEVER deletes patchsync itself
local sha_min = "4444444444444444444444444444444444444444"
http_responses["https://api.github.com/repos/allvpv/koreader-patches/git/ref/heads/stable"] = {
    body = '{"object":{"sha":"' .. sha_min .. '"}}',
}
http_responses["https://api.github.com/repos/allvpv/koreader-patches/git/trees/" .. sha_min .. "?recursive=1"] = {
    body = '{"truncated":false,"tree":['
        .. '{"path":"patches/2-dict-exact-match-first.lua","type":"blob","sha":"d2"}'
        .. ']}',
}
ps.config:saveSetting("branch", "stable")
res, err = ps:runSync()
assert(res and not err, "Test 5 failed: " .. tostring(err))
assert(not file_exists(tmpdir .. "/patches/2-screensaver-progress-bar.lua"), "Testing-only patch removed on rollback")
assert(file_exists(tmpdir .. "/plugins/patchsync.koplugin/main.lua"), "patchsync protected from self-deletion")
assert(file_exists(manual_patch), "Manual patch still untouched")

-- Helper to serialize mock archive payloads and compute their real SHA-256
local function make_mock_archive(entries)
    local parts = { "return {" }
    for _, e in ipairs(entries) do
        parts[#parts + 1] = string.format(
            "{path=%q,mode=%q,content=%q},",
            e.path, e.mode, e.content or ""
        )
    end
    parts[#parts + 1] = "}"
    local payload = table.concat(parts)
    local h = package.loaded["ffi/sha2"].sha256()
    h(payload)
    return payload, h()
end

-- Seed an unmanaged manual plugin that patchsync must NEVER remove
os.execute("mkdir -p '" .. tmpdir .. "/plugins/readest.koplugin'")
local manual_plugin_meta = tmpdir .. "/plugins/readest.koplugin/_meta.lua"
do
    local mf = assert(io.open(manual_plugin_meta, "wb"))
    mf:write("return { name = 'readest' }\n")
    mf:close()
end

-- Test 6: Bundle install via HTTPS 302 redirect + SHA-256 verification + fast-path skip
local zenos_v1_payload, zenos_v1_sha = make_mock_archive({
    { path = "zenos.koplugin/", mode = "directory" },
    { path = "zenos.koplugin/_meta.lua", mode = "file", content = "return { name = 'zenos', version = '4.4.2' }\n" },
    { path = "zenos.koplugin/main.lua", mode = "file", content = "return { v = 1 }\n" },
    { path = "zenos.koplugin/modules/old_only.lua", mode = "file", content = "return 'old'\n" },
})
local sha_b1 = "5555555555555555555555555555555555555555"
ps.config:saveSetting("branch", "testing")
http_responses["https://api.github.com/repos/allvpv/koreader-patches/git/ref/heads/testing"] = {
    body = '{"object":{"sha":"' .. sha_b1 .. '"}}',
}
http_responses["https://api.github.com/repos/allvpv/koreader-patches/git/trees/" .. sha_b1 .. "?recursive=1"] = {
    body = '{"truncated":false,"tree":['
        .. '{"path":"patches/2-dict-exact-match-first.lua","type":"blob","sha":"d2"},'
        .. '{"path":"plugins/bundles.json","type":"blob","sha":"b1"}'
        .. ']}',
}
http_responses["https://raw.githubusercontent.com/allvpv/koreader-patches/" .. sha_b1 .. "/plugins/bundles.json"] = {
    body = '{"zenos.koplugin":{"url":"https://github.com/xZenLabs/zen-os/releases/download/v4.4.2/zenos.koplugin.zip","version":"v4.4.2","sha256":"' .. zenos_v1_sha .. '"}}',
}
http_responses["https://github.com/xZenLabs/zen-os/releases/download/v4.4.2/zenos.koplugin.zip"] = {
    code = 302,
    headers = { location = "https://objects.githubusercontent.com/zenos-v4.4.2.zip" },
    body = "<html>redirect</html>",
}
http_responses["https://objects.githubusercontent.com/zenos-v4.4.2.zip"] = {
    code = 200,
    body = zenos_v1_payload,
}

local status_msgs = {}
http_calls = {}
res, err = ps:runSync(function(m) status_msgs[#status_msgs + 1] = m end)
assert(res and not err, "Test 6 failed: " .. tostring(err))
assert(res.added == 1 and res.updated == 0 and res.removed == 0, "Test 6 expected 1 bundle added")
assert(read_file(tmpdir .. "/plugins/zenos.koplugin/_meta.lua"):find("4.4.2", 1, true))
assert(read_file(tmpdir .. "/plugins/zenos.koplugin/modules/old_only.lua") == "return 'old'\n")
assert(not file_exists(tmpdir .. "/plugins/.patchsync_tmp_zenos.koplugin.zip"), "Temp zip cleaned up")
assert(#status_msgs == 2, "Expected download + extract status updates, got " .. tostring(#status_msgs))

-- Subsequent sync at same commit is a 1-call no-op (does NOT re-download 5 MB bundle)
http_calls = {}
res, err = ps:runSync()
assert(res and res.up_to_date and #http_calls == 1, "Test 6b expected 1-call no-op, got " .. tostring(#http_calls))

-- Test 7: Upgrading from old patchsync (missing schema_version at same commit_sha) STILL installs bundles
os.execute("rm -rf '" .. tmpdir .. "/plugins/zenos.koplugin'")
ps.state:saveSetting("schema_version", nil)
ps.state:saveSetting("bundles", nil)
http_calls = {}
res, err = ps:runSync()
assert(res and not err and res.added == 1, "Test 7 failed: expected bundle install after schema upgrade")
assert(file_exists(tmpdir .. "/plugins/zenos.koplugin/_meta.lua"))

-- Test 8: Bundle upgrade atomically replaces folder and removes stale files from old version
local zenos_v2_payload, zenos_v2_sha = make_mock_archive({
    { path = "zenos.koplugin/", mode = "directory" },
    { path = "zenos.koplugin/_meta.lua", mode = "file", content = "return { name = 'zenos', version = '4.5.0' }\n" },
    { path = "zenos.koplugin/main.lua", mode = "file", content = "return { v = 2 }\n" },
})
local sha_b2 = "6666666666666666666666666666666666666666"
http_responses["https://api.github.com/repos/allvpv/koreader-patches/git/ref/heads/testing"] = {
    body = '{"object":{"sha":"' .. sha_b2 .. '"}}',
}
http_responses["https://api.github.com/repos/allvpv/koreader-patches/git/trees/" .. sha_b2 .. "?recursive=1"] = {
    body = '{"truncated":false,"tree":['
        .. '{"path":"patches/2-dict-exact-match-first.lua","type":"blob","sha":"d2"},'
        .. '{"path":"plugins/bundles.json","type":"blob","sha":"b2"}'
        .. ']}',
}
http_responses["https://raw.githubusercontent.com/allvpv/koreader-patches/" .. sha_b2 .. "/plugins/bundles.json"] = {
    body = '{"zenos.koplugin":{"url":"https://objects.githubusercontent.com/zenos-v4.5.0.zip","version":"v4.5.0","sha256":"' .. zenos_v2_sha .. '"}}',
}
http_responses["https://objects.githubusercontent.com/zenos-v4.5.0.zip"] = {
    code = 200,
    body = zenos_v2_payload,
}
res, err = ps:runSync()
assert(res and not err, "Test 8 failed: " .. tostring(err))
assert(res.added == 0 and res.updated == 1 and res.removed == 0)
assert(read_file(tmpdir .. "/plugins/zenos.koplugin/_meta.lua"):find("4.5.0", 1, true))
assert(not file_exists(tmpdir .. "/plugins/zenos.koplugin/modules/old_only.lua"), "Stale file from v4.4.2 removed on upgrade")

-- Test 9: Safety guards (SHA-256 mismatch, HTTP downgrade redirect, unsafe path, symlink)
local sha_bad_b = "7777777777777777777777777777777777777777"
http_responses["https://api.github.com/repos/allvpv/koreader-patches/git/ref/heads/testing"] = {
    body = '{"object":{"sha":"' .. sha_bad_b .. '"}}',
}
http_responses["https://api.github.com/repos/allvpv/koreader-patches/git/trees/" .. sha_bad_b .. "?recursive=1"] = {
    body = '{"truncated":false,"tree":['
        .. '{"path":"patches/2-dict-exact-match-first.lua","type":"blob","sha":"d2"},'
        .. '{"path":"plugins/bundles.json","type":"blob","sha":"b_bad"}'
        .. ']}',
}
-- 9a. SHA-256 mismatch
http_responses["https://raw.githubusercontent.com/allvpv/koreader-patches/" .. sha_bad_b .. "/plugins/bundles.json"] = {
    body = '{"zenos.koplugin":{"url":"https://objects.githubusercontent.com/zenos-v4.5.0.zip","version":"v4.5.1","sha256":"' .. string.rep("0", 64) .. '"}}',
}
res, err = ps:runSync()
assert(res == nil and err and err:find("SHA-256 mismatch", 1, true), "Test 9a expected SHA-256 mismatch")
assert(read_file(tmpdir .. "/plugins/zenos.koplugin/_meta.lua"):find("4.5.0", 1, true), "Existing v4.5.0 untouched")

-- 9b. HTTPS -> HTTP downgrade refused
http_responses["https://raw.githubusercontent.com/allvpv/koreader-patches/" .. sha_bad_b .. "/plugins/bundles.json"] = {
    body = '{"zenos.koplugin":{"url":"https://github.com/downgrade.zip","version":"v4.5.1","sha256":"' .. zenos_v1_sha .. '"}}',
}
http_responses["https://github.com/downgrade.zip"] = {
    code = 302,
    headers = { location = "http://insecure.example.com/zenos.zip" },
}
res, err = ps:runSync()
assert(res == nil and err and err:find("non-HTTPS redirect", 1, true), "Test 9b expected HTTPS downgrade rejected")

-- 9c. Path traversal inside zip rejected
local evil_zip, evil_sha = make_mock_archive({
    { path = "zenos.koplugin/_meta.lua", mode = "file", content = "return {}\n" },
    { path = "zenos.koplugin/../../pwned.lua", mode = "file", content = "return 1\n" },
})
http_responses["https://raw.githubusercontent.com/allvpv/koreader-patches/" .. sha_bad_b .. "/plugins/bundles.json"] = {
    body = '{"zenos.koplugin":{"url":"https://objects.githubusercontent.com/evil.zip","version":"bad","sha256":"' .. evil_sha .. '"}}',
}
http_responses["https://objects.githubusercontent.com/evil.zip"] = { code = 200, body = evil_zip }
res, err = ps:runSync()
assert(res == nil and err and err:find("Unsafe archive path", 1, true), "Test 9c expected path traversal rejected")
assert(not file_exists(tmpdir .. "/pwned.lua"))

-- 9d. Symlink inside zip rejected
local link_zip, link_sha = make_mock_archive({
    { path = "zenos.koplugin/_meta.lua", mode = "file", content = "return {}\n" },
    { path = "zenos.koplugin/link", mode = "link", content = "" },
})
http_responses["https://raw.githubusercontent.com/allvpv/koreader-patches/" .. sha_bad_b .. "/plugins/bundles.json"] = {
    body = '{"zenos.koplugin":{"url":"https://objects.githubusercontent.com/link.zip","version":"bad","sha256":"' .. link_sha .. '"}}',
}
http_responses["https://objects.githubusercontent.com/link.zip"] = { code = 200, body = link_zip }
res, err = ps:runSync()
assert(res == nil and err and err:find("Unsupported archive entry type", 1, true), "Test 9d expected symlink rejected")

-- Test 10: Switching back to stable (no bundles.json) removes managed ZenOS bundle, keeps manual plugins untouched
ps.config:saveSetting("branch", "stable")
res, err = ps:runSync()
assert(res and not err, "Test 10 failed: " .. tostring(err))
assert(res.removed == 1, "Test 10 expected 1 bundle removed, got " .. tostring(res.removed))
assert(not file_exists(tmpdir .. "/plugins/zenos.koplugin/_meta.lua"), "ZenOS removed when switching back to stable")
assert(os.execute("test -d '" .. tmpdir .. "/plugins/zenos.koplugin'") ~= 0)
assert(file_exists(manual_plugin_meta), "Manual readest.koplugin untouched")
assert(file_exists(manual_patch), "Manual patch untouched")

os.execute("rm -rf " .. tmpdir)
print("test_patchsync: ALL 10 TESTS PASSED!")
