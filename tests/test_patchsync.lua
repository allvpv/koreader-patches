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
        return 1, resp.code or 200, {}, resp.status or "200 OK"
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

os.execute("rm -rf " .. tmpdir)
print("test_patchsync: ALL 5 TESTS PASSED!")
