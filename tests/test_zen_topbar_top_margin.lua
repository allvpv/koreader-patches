-- Unit tests for patches/2-zen-topbar-top-margin.lua

local function makeSettings(initial)
    local data = {}
    for k, v in pairs(initial or {}) do
        data[k] = v
    end
    return {
        _data = data,
        readSetting = function(self, k, default)
            if self._data[k] ~= nil then
                return self._data[k]
            end
            return default
        end,
        saveSetting = function(self, k, v)
            self._data[k] = v
        end,
        delSetting = function(self, k)
            self._data[k] = nil
        end,
    }
end

-- Mock PW5 scaleBySize (1236/600 = 2.06, ceil)
local function scaleBySize(px)
    return math.ceil(px * 2.06)
end

local function setupMocks(initial_settings)
    local real_Size = {
        padding = {
            tiny = scaleBySize(1),
            small = scaleBySize(2), -- 5 px on PW5
            default = scaleBySize(5),
            large = scaleBySize(10),
        },
        line = {
            medium = scaleBySize(1), -- 3 px on PW5
        },
        span = {
            horizontal_default = scaleBySize(10), -- 21 px on PW5
        },
    }

    local shown_widgets = {}
    local ReaderView = { paintTo = function() end }

    package.loaded["device"] = {
        screen = {
            scaleBySize = function(_, px)
                return scaleBySize(px)
            end,
        },
    }
    package.loaded["ui/size"] = real_Size
    package.loaded["gettext"] = function(s) return s end
    package.loaded["apps/reader/modules/readerview"] = ReaderView
    package.loaded["ui/uimanager"] = {
        show = function(_, widget)
            shown_widgets[#shown_widgets + 1] = widget
        end,
    }
    package.loaded["ui/widget/spinwidget"] = {
        new = function(_, opts)
            return opts
        end,
    }

    -- Clear ZenOS module caches and preloads before loading the patch
    local zen_mods = {
        "modules/reader/patches/reader_top_status_bar",
        "common/reader_status_bar",
        "modules/settings/sections/reader_settings",
    }
    for _, name in ipairs(zen_mods) do
        package.loaded[name] = nil
        package.preload[name] = nil
    end

    G_reader_settings = makeSettings(initial_settings)

    return real_Size, ReaderView, shown_widgets
end

-- Install a synthetic searcher at the end of package.loaders to emulate
-- ZenOS's modules existing on disk (loaded via package.loaders[2..]).
local function withFakeZenModules(modules, fn)
    local searchers = package.loaders or package.searchers
    local idx = #searchers + 1
    searchers[idx] = function(name)
        if modules[name] ~= nil then
            return function()
                return modules[name]()
            end
        end
        return "\n\tno fake zen module '" .. name .. "'"
    end
    local ok, err = pcall(fn)
    table.remove(searchers, idx)
    if not ok then
        error(err, 0)
    end
end

-- ---------------------------------------------------------------------------
-- Test 1: End-to-end top margin rendering, header height reservation, cache
--         invalidation, and Zen Settings SpinWidget integration
-- ---------------------------------------------------------------------------
do
    local real_Size, ReaderView, shown_widgets = setupMocks()
    local captured_top_pad, captured_line_h, captured_h_pad, captured_sig
    local build_count = 0

    local fake_modules = {
        ["modules/reader/patches/reader_top_status_bar"] = function()
            return function()
                -- Mirrors ZenOS's exact structure: local Size captured inside apply()
                -- and shared across buildHeader, repaintHeaderSlots, and paintTo.
                local Size = require("ui/size")
                local RV = require("apps/reader/modules/readerview")
                local last_sig

                local function buildHeader()
                    local top_pad = Size.padding.small
                    local h_pad = Size.span.horizontal_default
                    local sig = tostring(top_pad) .. "|" .. tostring(h_pad)
                    if sig ~= last_sig then
                        build_count = build_count + 1
                        last_sig = sig
                    end
                    captured_top_pad = top_pad
                    captured_h_pad = h_pad
                    captured_sig = sig
                    return 30 + top_pad
                end

                RV.paintTo = function(self)
                    local header_h = buildHeader()
                    captured_line_h = Size.line.medium
                    self._last_header_h = header_h + Size.line.medium
                end
            end
        end,
        ["common/reader_status_bar"] = function()
            return {
                getHeaderHeight = function(cfg)
                    local Size = require("ui/size")
                    local h = 30 + Size.padding.small
                    if cfg and cfg.show_bottom_border then
                        h = h + Size.line.medium
                    end
                    return h
                end,
            }
        end,
        ["modules/settings/sections/reader_settings"] = function()
            return {
                build = function(_ctx)
                    return {
                        {
                            text = "Appearance",
                            sub_item_table = {
                                {
                                    text = "Top status bar",
                                    sub_item_table = {
                                        { text = "Left items" },
                                        { text = "Center items" },
                                        { text = "Right items" },
                                        { text = "Font" },
                                        { text = "Separator" },
                                        { text = "Show bottom border" },
                                    },
                                },
                                { text = "Bottom status bar" },
                            },
                        },
                    }
                end,
            }
        end,
    }

    withFakeZenModules(fake_modules, function()
        -- Load user patch before ZenOS modules are required (normal KOReader boot order)
        dofile("patches/2-zen-topbar-top-margin.lua")

        -- Emulate ZenOS loading its modules
        local apply_topbar = require("modules/reader/patches/reader_top_status_bar")
        local ReaderStatusBar = require("common/reader_status_bar")
        local reader_settings = require("modules/settings/sections/reader_settings")

        apply_topbar()

        -- Default (unset) must preserve ZenOS's exact Size.padding.small (5 px)
        local view = {}
        ReaderView.paintTo(view)
        assert(captured_top_pad == 5, "default top_pad should be 5, got " .. tostring(captured_top_pad))
        assert(captured_line_h == real_Size.line.medium, "Size.line.medium must be untouched")
        assert(captured_h_pad == real_Size.span.horizontal_default, "Size.span.horizontal_default must be untouched")
        assert(ReaderStatusBar.getHeaderHeight({ show_bottom_border = true }) == 30 + 5 + 3)
        assert(view._last_header_h == 30 + 5 + 3)
        assert(build_count == 1)

        -- Second paint with unchanged setting hits header cache
        ReaderView.paintTo(view)
        assert(build_count == 1, "cache should hit when top margin unchanged")

        -- Verify settings menu injection
        local applied_features = {}
        local ctx = {
            save_and_apply = function(feature)
                applied_features[#applied_features + 1] = feature
            end,
        }
        local items = reader_settings.build(ctx)
        local top_sub = items[1].sub_item_table[1].sub_item_table
        assert(#top_sub == 7, "expected 7 items in Top status bar submenu, got " .. #top_sub)
        local margin_item = top_sub[5]
        assert(margin_item._zen_search_text == "Top margin")
        assert(margin_item.text_func() == "Top margin: 2", "got " .. tostring(margin_item.text_func()))
        assert(top_sub[6].text == "Separator", "should insert right before Separator")

        -- Simulate opening SpinWidget and setting Top margin = 12
        local updated_menu = 0
        margin_item.callback({ updateItems = function() updated_menu = updated_menu + 1 end })
        assert(#shown_widgets == 1)
        local spin = shown_widgets[1]
        assert(spin.value == 2 and spin.value_min == 0 and spin.value_max == 50 and spin.default_value == 2)

        spin.value = 12
        spin.callback(spin)
        assert(G_reader_settings:readSetting("zen_topbar_top_margin") == 12)
        assert(applied_features[1] == "reader_top_status_bar")
        assert(updated_menu == 1)
        assert(margin_item.text_func() == "Top margin: 12")

        -- Re-paint: top_pad updates dynamically, invalidating header cache, while global Size stays 5!
        ReaderView.paintTo(view)
        local expected_12 = scaleBySize(12) -- 25 px
        assert(captured_top_pad == expected_12, "expected " .. expected_12 .. ", got " .. tostring(captured_top_pad))
        assert(build_count == 2, "header cache should invalidate on margin change")
        assert(ReaderStatusBar.getHeaderHeight({ show_bottom_border = true }) == 30 + expected_12 + 3)
        assert(view._last_header_h == 30 + expected_12 + 3)
        assert(real_Size.padding.small == 5, "global Size.padding.small must NEVER be mutated!")

        -- Setting Top margin = 0 produces strictly 0 px top padding
        spin.value = 0
        spin.callback(spin)
        ReaderView.paintTo(view)
        assert(captured_top_pad == 0, "margin 0 must yield 0 px, got " .. tostring(captured_top_pad))
        assert(ReaderStatusBar.getHeaderHeight({ show_bottom_border = false }) == 30)
        assert(margin_item.text_func() == "Top margin: 0")

        -- Resetting back to default (2) deletes the setting key and restores Size.padding.small
        spin.value = 2
        spin.callback(spin)
        assert(G_reader_settings:readSetting("zen_topbar_top_margin") == nil)
        ReaderView.paintTo(view)
        assert(captured_top_pad == 5)
        assert(ReaderStatusBar.getHeaderHeight({ show_bottom_border = false }) == 35)
    end)
end

-- ---------------------------------------------------------------------------
-- Test 2: Localized ZenOS labels via i18n wrapper installed after patch load
-- ---------------------------------------------------------------------------
do
    setupMocks({ zen_topbar_top_margin = 10 })
    local fake_modules = {
        ["modules/settings/sections/reader_settings"] = function()
            return {
                build = function()
                    local _ = require("gettext")
                    return {
                        {
                            text = _("Appearance"),
                            sub_item_table = {
                                {
                                    text = _("Top status bar"),
                                    sub_item_table = {
                                        { text = "A" },
                                    },
                                },
                            },
                        },
                    }
                end,
            }
        end,
    }

    withFakeZenModules(fake_modules, function()
        dofile("patches/2-zen-topbar-top-margin.lua")
        -- Simulate ZenOS common/i18n.install() wrapping gettext AFTER our patch ran
        local dict = {
            ["Appearance"] = "Wygląd",
            ["Top status bar"] = "Górny pasek stanu",
            ["Top margin"] = "Top margin",
        }
        package.loaded["gettext"] = function(s) return dict[s] or s end

        local reader_settings = require("modules/settings/sections/reader_settings")
        local items = reader_settings.build({})
        local sub = items[1].sub_item_table[1].sub_item_table
        assert(#sub == 2, "must match localized Appearance & Top status bar labels")
        assert(sub[2].text_func() == "Top margin: 10")
    end)
end

-- ---------------------------------------------------------------------------
-- Test 3: Out-of-bounds / corrupt setting values are safely clamped
-- ---------------------------------------------------------------------------
do
    setupMocks({ zen_topbar_top_margin = 999 })
    local fake_modules = {
        ["common/reader_status_bar"] = function()
            return {
                getHeaderHeight = function()
                    return 30 + require("ui/size").padding.small
                end,
            }
        end,
    }
    withFakeZenModules(fake_modules, function()
        dofile("patches/2-zen-topbar-top-margin.lua")
        local rsb = require("common/reader_status_bar")
        assert(rsb.getHeaderHeight() == 30 + scaleBySize(50), "should clamp above max (50)")
        G_reader_settings:saveSetting("zen_topbar_top_margin", -15)
        assert(rsb.getHeaderHeight() == 30, "should clamp below min (0)")
    end)
end

-- ---------------------------------------------------------------------------
-- Test 4: Safe no-op when ZenOS is NOT installed
-- ---------------------------------------------------------------------------
do
    setupMocks()
    dofile("patches/2-zen-topbar-top-margin.lua")
    -- No ZenOS modules required -> nothing errors, global Size untouched
    assert(require("ui/size").padding.small == 5)
end

print("test_zen_topbar_top_margin: ALL 4 TESTS PASSED!")
