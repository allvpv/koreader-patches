--[[--
Apply personal hidden/advanced KOReader settings (`G_reader_settings`) on startup.
Runs at `late` priority (2-): after `G_reader_settings` is loaded and before
any document opens or `CreDocument.cacheInit()` runs.

Install: copy into `koreader/patches/2-custom-settings.lua` and restart KOReader.
--]]--

local CUSTOM_SETTINGS = {
    -- CREngine on-disk layout cache cap in MB (KOReader default: 64)
    cre_disk_cache_max_size = 1024,
}

if G_reader_settings then
    for key, value in pairs(CUSTOM_SETTINGS) do
        G_reader_settings:saveSetting(key, value)
    end
end
