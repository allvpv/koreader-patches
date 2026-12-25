--[[--
Increase CREngine's on-disk book layout cache (`cache/cr3cache/`) cap from
the default 64 MB to at least 256 MB so large books don't evict other cached books.

Runs at `late` priority (2-): `G_reader_settings` is loaded, and no book has
initialized `CreDocument.cacheInit()` yet.

Install: copy into `koreader/patches/2-cr3-cache-size.lua` and restart KOReader.
--]]--

local MIN_CACHE_MB = 256

if G_reader_settings then
    local current = G_reader_settings:readSetting("cre_disk_cache_max_size") or 64
    if current < MIN_CACHE_MB then
        G_reader_settings:saveSetting("cre_disk_cache_max_size", MIN_CACHE_MB)
    end
end
