-- Unit tests for patches/2-cr3-cache-size.lua

local store = {}
_G.G_reader_settings = {
    readSetting = function(_, k) return store[k] end,
    saveSetting = function(_, k, v) store[k] = v end,
}

-- 1. Unset (defaults to 64 MB) -> bumped to 256 MB
store = {}
assert(loadfile("patches/2-cr3-cache-size.lua"))()
assert(store.cre_disk_cache_max_size == 256)

-- 2. Lower value (e.g. 128 MB) -> bumped to 256 MB
store = { cre_disk_cache_max_size = 128 }
assert(loadfile("patches/2-cr3-cache-size.lua"))()
assert(store.cre_disk_cache_max_size == 256)

-- 3. Higher custom value (e.g. 512 MB) -> preserved
store = { cre_disk_cache_max_size = 512 }
assert(loadfile("patches/2-cr3-cache-size.lua"))()
assert(store.cre_disk_cache_max_size == 512)

print("test_cr3_cache_size: OK")
