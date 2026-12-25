-- Unit tests for patches/2-custom-settings.lua

local store = {}
_G.G_reader_settings = {
    readSetting = function(_, k) return store[k] end,
    saveSetting = function(_, k, v) store[k] = v end,
}

assert(loadfile("patches/2-custom-settings.lua"))()
assert(store.cre_disk_cache_max_size == 1024)

print("test_custom_settings: OK")
