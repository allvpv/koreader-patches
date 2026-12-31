--[[--
Adds an adjustable top margin setting for ZenOS's reader Top status bar.

Where to find it in KOReader:
  Zen Settings -> Reader -> Appearance -> Top status bar -> Top margin

Stores the value (in unscaled KOReader margin units, same scale as Bottom
margin and Page margins; default 2, range 0..50) in G_reader_settings under
"zen_topbar_top_margin" so it survives ZenOS updates untouched.

Safe no-op when ZenOS is not installed or its Top status bar is disabled.
--]]--

local Device = require("device")
local Size = require("ui/size")

local Screen = Device.screen

local SETTING_KEY = "zen_topbar_top_margin"
local DEFAULT_TOP_MARGIN = 2
local MIN_TOP_MARGIN = 0
local MAX_TOP_MARGIN = 50

local function getTopMarginUnscaled()
    local gs = rawget(_G, "G_reader_settings")
    local v = gs and gs:readSetting(SETTING_KEY)
    if type(v) ~= "number" then
        return DEFAULT_TOP_MARGIN
    end
    v = math.floor(v + 0.5)
    if v < MIN_TOP_MARGIN then
        return MIN_TOP_MARGIN
    elseif v > MAX_TOP_MARGIN then
        return MAX_TOP_MARGIN
    end
    return v
end

local function setTopMarginUnscaled(value)
    local gs = rawget(_G, "G_reader_settings")
    if not gs then
        return
    end
    value = math.floor((tonumber(value) or DEFAULT_TOP_MARGIN) + 0.5)
    if value < MIN_TOP_MARGIN then
        value = MIN_TOP_MARGIN
    elseif value > MAX_TOP_MARGIN then
        value = MAX_TOP_MARGIN
    end
    if value == DEFAULT_TOP_MARGIN then
        gs:delSetting(SETTING_KEY)
    else
        gs:saveSetting(SETTING_KEY, value)
    end
end

local function getTopMarginPx()
    local gs = rawget(_G, "G_reader_settings")
    local raw = gs and gs:readSetting(SETTING_KEY)
    if type(raw) ~= "number" then
        return Size.padding.small
    end
    local val = getTopMarginUnscaled()
    if val <= 0 then
        return 0
    end
    return Screen:scaleBySize(val)
end

-- Read-only Size proxy scoped exclusively to ZenOS's reader_top_status_bar
-- closure so global ui/size stays completely untouched for the rest of KOReader.
local padding_proxy = setmetatable({}, {
    __index = function(_, key)
        if key == "small" then
            return getTopMarginPx()
        end
        return Size.padding[key]
    end,
})

local size_proxy = setmetatable({}, {
    __index = function(_, key)
        if key == "padding" then
            return padding_proxy
        end
        return Size[key]
    end,
})

-- Walk function upvalues up to max_depth and replace any reference to real Size
-- with size_proxy. In Lua 5.1 / LuaJIT, sibling closures that capture the same
-- outer `local Size` share one UpVal box, so updating any one of them updates
-- buildHeader, paintBottomBorder, repaintHeaderSlots, and paintTo together.
local function replaceSizeUpvalue(root_fn, max_depth)
    if type(root_fn) ~= "function" then
        return false
    end
    local visited = {}
    local replaced = false

    local function walk(fn, depth)
        if visited[fn] or depth > max_depth then
            return
        end
        visited[fn] = true
        local i = 1
        while true do
            local name, val = debug.getupvalue(fn, i)
            if not name then
                break
            end
            if val == Size then
                debug.setupvalue(fn, i, size_proxy)
                replaced = true
            elseif type(val) == "function" and depth < max_depth then
                walk(val, depth + 1)
            end
            i = i + 1
        end
    end

    walk(root_fn, 0)
    return replaced
end

-- Resolve a module through package.loaders[2..] (bypassing package.preload),
-- matching ZenOS's own common/on_require.lua pattern.
local function loadRealModule(name)
    local searchers = package.loaders or package.searchers
    local errors = {}
    for i = 2, #searchers do
        local loader, extra = searchers[i](name)
        if type(loader) == "function" then
            return loader(name, extra)
        elseif type(loader) == "string" then
            errors[#errors + 1] = loader
        end
    end
    error(("module '%s' not found:%s"):format(name, table.concat(errors)), 2)
end

local function hookModule(name, patch_fn)
    if package.loaded[name] ~= nil then
        package.loaded[name] = patch_fn(package.loaded[name])
        return
    end
    local prev_preload = package.preload[name]
    package.preload[name] = function(mod_name)
        package.preload[name] = prev_preload
        local mod
        if type(prev_preload) == "function" then
            mod = prev_preload(mod_name)
        else
            mod = loadRealModule(mod_name)
        end
        return patch_fn(mod)
    end
end

-- 1. Patch ZenOS's reader_top_status_bar renderer so buildHeader() uses our
--    configurable top margin (and automatically invalidates its header cache).
hookModule("modules/reader/patches/reader_top_status_bar", function(orig_apply)
    if type(orig_apply) ~= "function" then
        return orig_apply
    end
    return function(...)
        local result = orig_apply(...)
        local ok_rv, ReaderView = pcall(require, "apps/reader/modules/readerview")
        if ok_rv and type(ReaderView) == "table" and type(ReaderView.paintTo) == "function" then
            replaceSizeUpvalue(ReaderView.paintTo, 3)
        end
        return result
    end
end)

-- 2. Patch ZenOS's ReaderStatusBar.getHeaderHeight so page top-margin
--    reservation (CreDocument.setPageMargins) and toggle dirty-rects match the
--    rendered header height down to the pixel.
hookModule("common/reader_status_bar", function(ReaderStatusBar)
    if type(ReaderStatusBar) ~= "table" or ReaderStatusBar._zen_topbar_margin_patched then
        return ReaderStatusBar
    end
    local orig_getHeaderHeight = ReaderStatusBar.getHeaderHeight
    if type(orig_getHeaderHeight) == "function" then
        ReaderStatusBar._zen_topbar_margin_patched = true
        ReaderStatusBar.getHeaderHeight = function(cfg, has_pin)
            local h = orig_getHeaderHeight(cfg, has_pin)
            if type(h) ~= "number" then
                return h
            end
            return math.max(0, h - Size.padding.small + getTopMarginPx())
        end
    end
    return ReaderStatusBar
end)

-- 3. Inject "Top margin: <N>" into Zen Settings -> Reader -> Appearance ->
--    Top status bar.
local function findSubItemByText(list, target_text)
    if type(list) ~= "table" then
        return nil
    end
    for _, item in ipairs(list) do
        if type(item) == "table" and item.text == target_text then
            return item
        end
    end
    return nil
end

local function makeTopMarginMenuItem(ctx, _)
    return {
        _zen_search_text = _("Top margin"),
        text_func = function()
            return string.format("%s: %d", _("Top margin"), getTopMarginUnscaled())
        end,
        keep_menu_open = true,
        callback = function(touchmenu_instance)
            local SpinWidget = require("ui/widget/spinwidget")
            local UIManager = require("ui/uimanager")
            UIManager:show(SpinWidget:new{
                title_text = _("Top bar top margin"),
                info_text = _("Space between the top edge of the screen and the reader top status bar."),
                value = getTopMarginUnscaled(),
                value_min = MIN_TOP_MARGIN,
                value_max = MAX_TOP_MARGIN,
                value_step = 1,
                value_hold_step = 5,
                default_value = DEFAULT_TOP_MARGIN,
                callback = function(spin)
                    setTopMarginUnscaled(spin.value)
                    if ctx and type(ctx.save_and_apply) == "function" then
                        ctx.save_and_apply("reader_top_status_bar")
                    end
                    if touchmenu_instance and type(touchmenu_instance.updateItems) == "function" then
                        touchmenu_instance:updateItems()
                    end
                end,
            })
        end,
    }
end

hookModule("modules/settings/sections/reader_settings", function(reader_settings)
    if type(reader_settings) ~= "table" or reader_settings._zen_topbar_margin_patched then
        return reader_settings
    end
    local orig_build = reader_settings.build
    if type(orig_build) == "function" then
        reader_settings._zen_topbar_margin_patched = true
        reader_settings.build = function(ctx, ...)
            local _ = require("gettext")
            local items = orig_build(ctx, ...)
            local appearance = findSubItemByText(items, _("Appearance"))
            local top_bar = appearance and findSubItemByText(appearance.sub_item_table, _("Top status bar"))
            if top_bar and type(top_bar.sub_item_table) == "table" then
                -- Insert right after Font (index 5) so it sits beside Font & Separator.
                local insert_at = math.min(5, #top_bar.sub_item_table + 1)
                table.insert(top_bar.sub_item_table, insert_at, makeTopMarginMenuItem(ctx, _))
            end
            return items
        end
    end
    return reader_settings
end)
