-- Unit tests for patches/2-knuth-compact-menu.lua
-- Run with: luajit tests/test_knuth_compact_menu.lua

local function makeMocks(with_knuth)
    local shown_dialogs = {}
    local closed_dialogs = {}
    local tick_queue = {}
    local notify_sources = {}
    local show_values_calls = {}
    local orig_more_calls = {}
    local orig_tap_calls = {}

    local function T(fmt, ...)
        local args = { ... }
        return (fmt:gsub("%%(%d+)", function(n)
            return tostring(args[tonumber(n)] or "")
        end))
    end

    local ButtonDialog = {}
    function ButtonDialog:new(o)
        o._type = "ButtonDialog"
        return o
    end

    local UIManager = {}
    function UIManager:show(w)
        table.insert(shown_dialogs, w)
    end
    function UIManager:close(w)
        table.insert(closed_dialogs, w)
    end
    function UIManager:tickAfterNext(fn)
        table.insert(tick_queue, fn)
    end
    local function drainTicks()
        while #tick_queue > 0 do
            local batch = tick_queue
            tick_queue = {}
            for _, fn in ipairs(batch) do
                fn()
            end
        end
    end

    local Notification = {
        SOURCE_BOTTOM_MENU_TOGGLE = "TOGGLE",
        SOURCE_BOTTOM_MENU_MORE = "MORE",
    }
    function Notification:setNotifySource(src)
        table.insert(notify_sources, src)
    end
    function Notification:resetNotifySource()
        table.insert(notify_sources, "RESET")
    end

    local optionsutil = {}
    function optionsutil.showValues(configurable, option, prefix, document)
        table.insert(show_values_calls, {
            configurable = configurable,
            option = option,
            prefix = prefix,
            document = document,
        })
    end

    local ConfigDialog = {}
    function ConfigDialog:onConfigMoreChoose(values, default_value_orig, name, event, args, name_text, more_options_param)
        table.insert(orig_more_calls, {
            values = values,
            default_value_orig = default_value_orig,
            name = name,
            event = event,
            args = args,
            name_text = name_text,
            more_options_param = more_options_param,
        })
    end

    local ToggleSwitch = {}
    function ToggleSwitch:update()
        self._updated = (self._updated or 0) + 1
    end
    function ToggleSwitch:calculatePosition(gev)
        return gev.mock_pos
    end
    function ToggleSwitch:onTapSelect(arg, gev)
        table.insert(orig_tap_calls, { switch = self, arg = arg, gev = gev })
        if gev then
            if self.toggle[gev.mock_pos] ~= "⋮" then
                self.position = gev.mock_pos
                self:update()
            else
                self.position = gev.mock_pos
            end
        end
        if self.callback then
            self.callback(self.position)
        end
        return true
    end

    local function percentPair(val)
        return string.format("−%d\u{202F}%% / +%d\u{202F}%%", val[1], val[2])
    end
    local function numberPair(val)
        return string.format("%d / %d", val[1], val[2])
    end

    local aa_options = {
        { name = "word_spacing", name_text = "Word Spacing", toggle = { "small", "medium", "large" }, values = { {75, 50}, {95, 75}, {100, 90} } },
        { name = "word_expansion", name_text = "Word Expansion", more_options = true, toggle = { "none", "some", "more" }, values = { 0, 5, 15 } },
    }
    if with_knuth then
        local knuth_entries = {
            {
                name = "line_breaking_mode",
                name_text = "Page-level Justification",
                toggle = { "greedy", "page-level" },
                values = { 0, 1 },
                default_value = 1,
                args = { 0, 1 },
                event = "SetLineBreakingMode",
            },
            {
                name = "justification_word_spacing",
                name_text = "Word-space Limits",
                more_options = true,
                more_options_param = {
                    name = "justification_word_spacing",
                    left_min = 0, left_max = 100,
                    right_min = 0, right_max = 200,
                    event = "SetJustificationWordSpacing",
                },
                toggle = { "tight", "balanced", "loose" },
                values = { {25, 35}, {33, 50}, {40, 75} },
                default_value = {25, 35},
                args = { {25, 35}, {33, 50}, {40, 75} },
                event = "SetJustificationWordSpacing",
                show_true_value_func = percentPair,
            },
            {
                name = "justification_letter_spacing",
                name_text = "Letter-space Limits",
                more_options = true,
                more_options_param = {
                    name = "justification_letter_spacing",
                    left_min = 0, left_max = 20,
                    right_min = 0, right_max = 0,
                    event = "SetJustificationLetterSpacing",
                },
                toggle = { "off", "−1% fallback" },
                values = { {0, 0}, {1, 0} },
                default_value = {1, 0},
                args = { {0, 0}, {1, 0} },
                event = "SetJustificationLetterSpacing",
                show_true_value_func = percentPair,
            },
            {
                name = "justification_tracking_smoothness",
                name_text = "Letter-space Smoothness",
                toggle = { "off", "strict", "smooth", "relaxed" },
                values = { 0, 25, 50, 100 },
                default_value = 50,
                args = { 0, 25, 50, 100 },
                event = "SetJustificationTrackingSmoothness",
                show_true_value_func = function(val)
                    if val == 0 then return "off" end
                    return string.format("%.2f\u{202F}%%", val / 100)
                end,
            },
            {
                name = "justification_tolerance",
                name_text = "Fit Tolerance",
                more_options = true,
                more_options_param = {
                    name = "justification_tolerance",
                    left_min = 0, left_max = 10000,
                    right_min = 0, right_max = 10000,
                    event = "SetJustificationTolerance",
                },
                toggle = { "strict", "balanced", "forgiving" },
                values = { {50, 100}, {100, 200}, {200, 500} },
                default_value = {100, 200},
                args = { {50, 100}, {100, 200}, {200, 500} },
                event = "SetJustificationTolerance",
                show_true_value_func = numberPair,
            },
            {
                -- Locked no-op option (should be hidden AND omitted from dialog)
                name = "justification_hyphen_penalty",
                name_text = "Hyphen Penalties",
                more_options = true,
                more_options_param = {
                    left_min = 0, left_max = 0,
                    right_min = 0, right_max = 0,
                },
                toggle = { "zero (free)" },
                values = { {0, 0} },
                default_value = {0, 0},
                args = { {0, 0} },
                event = "SetJustificationHyphenPenalty",
                show_true_value_func = numberPair,
            },
            {
                name = "justification_line_penalty",
                name_text = "Line-quality Penalties",
                more_options = true,
                more_options_param = {
                    name = "justification_line_penalty",
                    left_min = 0, left_max = 10000,
                    right_min = 0, right_max = 100000,
                    event = "SetJustificationLinePenalty",
                },
                toggle = { "relaxed", "balanced", "smooth" },
                values = { {10, 5000}, {10, 10000}, {10, 20000} },
                default_value = {10, 10000},
                args = { {10, 5000}, {10, 10000}, {10, 20000} },
                event = "SetJustificationLinePenalty",
                show_true_value_func = numberPair,
            },
            {
                -- Locked no-op option (should be hidden AND omitted from dialog)
                name = "justification_hyphen_demerits",
                name_text = "Repeated-hyphen Penalties",
                more_options = true,
                more_options_param = {
                    left_min = 0, left_max = 0,
                    right_min = 0, right_max = 0,
                },
                toggle = { "zero (free)" },
                values = { {0, 0} },
                default_value = {0, 0},
                args = { {0, 0} },
                event = "SetJustificationHyphenDemerits",
                show_true_value_func = numberPair,
            },
            {
                name = "justification_line_limits",
                name_text = "Emergency & Ending",
                more_options = true,
                more_options_param = {
                    name = "justification_line_limits",
                    left_min = 0, left_max = 100,
                    right_min = 0, right_max = 100,
                    event = "SetJustificationLineLimits",
                },
                toggle = { "natural", "balanced", "long" },
                values = { {6, 0}, {6, 33}, {8, 50} },
                default_value = {6, 33},
                args = { {6, 0}, {6, 33}, {8, 50} },
                event = "SetJustificationLineLimits",
                show_true_value_func = function(val)
                    return string.format("%d\u{202F}%% / %d\u{202F}%%", val[1], val[2])
                end,
            },
        }
        for _, entry in ipairs(knuth_entries) do
            table.insert(aa_options, entry)
        end
    end

    local CreOptions = {
        prefix = "copt",
        { icon = "appbar.textsize", options = aa_options },
    }

    package.loaded["ui/widget/buttondialog"] = ButtonDialog
    package.loaded["ui/widget/configdialog"] = ConfigDialog
    package.loaded["ui/data/creoptions"] = CreOptions
    package.loaded["ui/widget/notification"] = Notification
    package.loaded["ui/widget/toggleswitch"] = ToggleSwitch
    package.loaded["ui/uimanager"] = UIManager
    package.loaded["ui/data/optionsutil"] = optionsutil
    package.loaded["ffi/util"] = { template = T }
    package.loaded["gettext"] = function(s) return s end

    return {
        CreOptions = CreOptions,
        ConfigDialog = ConfigDialog,
        ToggleSwitch = ToggleSwitch,
        UIManager = UIManager,
        shown_dialogs = shown_dialogs,
        closed_dialogs = closed_dialogs,
        drainTicks = drainTicks,
        notify_sources = notify_sources,
        show_values_calls = show_values_calls,
        orig_more_calls = orig_more_calls,
        orig_tap_calls = orig_tap_calls,
    }
end

-- 1. Stock KOReader (no line_breaking_mode): patch is a complete no-op
do
    local env = makeMocks(false)
    local orig_more = env.ConfigDialog.onConfigMoreChoose
    local orig_update = env.ToggleSwitch.update
    local orig_tap = env.ToggleSwitch.onTapSelect

    dofile("patches/2-knuth-compact-menu.lua")

    assert(env.ConfigDialog.onConfigMoreChoose == orig_more, "expected ConfigDialog untouched on stock KOReader")
    assert(env.ToggleSwitch.update == orig_update, "expected ToggleSwitch.update untouched on stock KOReader")
    assert(env.ToggleSwitch.onTapSelect == orig_tap, "expected ToggleSwitch.onTapSelect untouched on stock KOReader")
end

-- 2. Knuth build: CreOptions mutated cleanly
local env = makeMocks(true)
dofile("patches/2-knuth-compact-menu.lua")

local by_name = {}
for _, opt in ipairs(env.CreOptions[1].options) do
    by_name[opt.name] = opt
end

assert(by_name.line_breaking_mode.name_text == "Justification", "expected renamed label 'Justification'")
assert(by_name.line_breaking_mode.more_options == true, "expected more_options = true")
assert(#by_name.line_breaking_mode.toggle == 2, "expected original toggle list preserved for optionsutil")
assert(by_name.line_breaking_mode.more_options_param and type(by_name.line_breaking_mode.more_options_param.custom_callback) == "function")

local all_knuth_detail_names = {
    "justification_word_spacing",
    "justification_letter_spacing",
    "justification_tracking_smoothness",
    "justification_tolerance",
    "justification_hyphen_penalty",
    "justification_line_penalty",
    "justification_hyphen_demerits",
    "justification_line_limits",
}
for _, name in ipairs(all_knuth_detail_names) do
    assert(by_name[name].show == false, "expected show = false on " .. name)
end
assert(by_name.word_spacing.show == nil, "expected stock word_spacing untouched")
assert(by_name.word_expansion.show == nil, "expected stock word_expansion untouched")

-- Helper: fake ConfigDialog instance
local choose_calls = {}
local default_calls = {}
local config_dialog = setmetatable({
    config_options = env.CreOptions,
    document = { _mock_doc = true },
    configurable = {
        line_breaking_mode = 0,
        justification_word_spacing = { 25, 35 },
        justification_letter_spacing = { 1, 0 },
        justification_tracking_smoothness = 0,
        justification_tolerance = { 100, 200 },
        justification_line_penalty = { 10, 10000 },
        justification_line_limits = { 6, 33 },
    },
    onConfigChoose = function(self, values, name, event, args, position, hide_on_apply)
        table.insert(choose_calls, {
            values = values, name = name, event = event,
            args = args, position = position, hide_on_apply = hide_on_apply,
        })
        env.UIManager:tickAfterNext(function()
            self.configurable[name] = values[position]
        end)
    end,
    onMakeDefault = function(self, name, name_text, values, labels, position)
        table.insert(default_calls, {
            name = name, name_text = name_text,
            values = values, labels = labels, position = position,
        })
    end,
}, { __index = env.ConfigDialog })

local function makeSwitch(name, toggle, position)
    local cells = {}
    for i = 1, #toggle do
        cells[i] = { dim = false }
    end
    return setmetatable({
        name = name,
        toggle = toggle,
        position = position,
        config = config_dialog,
        toggle_content = { cells },
        callback = function(pos)
            if toggle[pos] == "⋮" and name == "line_breaking_mode" then
                local opt = by_name.line_breaking_mode
                config_dialog:onConfigMoreChoose(opt.values, opt.default_value, opt.name, opt.event, pos, opt.name_text, opt.more_options_param)
            end
        end,
    }, { __index = env.ToggleSwitch })
end

-- 3. Option A: greedy mode dims `⋮` and ignores taps on `⋮`
local jb_switch = makeSwitch("line_breaking_mode", { "greedy", "page-level", "⋮" }, 1)
jb_switch:update()
assert(jb_switch.toggle_content[1][3].dim == true, "expected `⋮` dimmed in greedy mode")
assert(jb_switch.toggle_content[1][1].dim == false, "expected `greedy` not dimmed")

local handled = jb_switch:onTapSelect(nil, { mock_pos = 3 })
assert(handled == true, "expected tap on disabled `⋮` consumed")
assert(#env.orig_tap_calls == 0, "expected tap on `⋮` in greedy mode not forwarded")
assert(#env.shown_dialogs == 0, "expected no dialog opened in greedy mode")
assert(jb_switch.position == 1, "expected switch position unchanged when tapping dimmed `⋮`")

-- Belt-and-suspenders guard in onConfigMoreChoose while in greedy mode
config_dialog:onConfigMoreChoose(
    by_name.line_breaking_mode.values, 1, "line_breaking_mode", "SetLineBreakingMode",
    3, "Justification", by_name.line_breaking_mode.more_options_param
)
assert(#env.shown_dialogs == 0, "expected custom_callback guard to skip opening in greedy mode")

-- Unrelated toggle switch (e.g., word_expansion) is never dimmed or blocked
local we_switch = makeSwitch("word_expansion", { "none", "some", "⋮" }, 1)
we_switch:update()
assert(we_switch.toggle_content[1][3].dim == false, "expected unrelated switch `⋮` untouched")
we_switch:onTapSelect(nil, { mock_pos = 3 })
assert(#env.orig_tap_calls == 1, "expected unrelated switch tap forwarded")

-- Unrelated ConfigDialog:onConfigMoreChoose delegates to original
config_dialog:onConfigMoreChoose({ 0, 5, 15 }, 0, "word_expansion", "SetWordExpansion", 3, "Word Expansion", { value_min = 0 })
assert(#env.orig_more_calls == 1 and env.orig_more_calls[1].name == "word_expansion")

-- 4. Switching to page-level un-dims `⋮` immediately and enables tapping `⋮`
jb_switch:onTapSelect(nil, { mock_pos = 2 })
assert(jb_switch.position == 2, "expected switch position = 2 (page-level)")
assert(jb_switch.toggle_content[1][3].dim == false, "expected `⋮` un-dimmed immediately on tap of page-level")
config_dialog.configurable.line_breaking_mode = 1

jb_switch:onTapSelect(nil, { mock_pos = 3 })
assert(#env.shown_dialogs == 1, "expected main Page-level justification dialog opened")
local main_dlg = env.shown_dialogs[1]
assert(main_dlg.title == "Page-level justification")
assert(main_dlg.use_info_style == false)
assert(#main_dlg.buttons == 7, "expected 6 editable options + Close button, got " .. #main_dlg.buttons)

-- Verify exact 6 editable options (no hyphen_penalty / hyphen_demerits) & formatting
assert(main_dlg.buttons[1][1].text == "Word-space Limits: tight (−25\u{202F}% / +35\u{202F}%)")
assert(main_dlg.buttons[2][1].text == "Letter-space Limits: −1% fallback (−1\u{202F}% / +0\u{202F}%)")
assert(main_dlg.buttons[3][1].text == "Letter-space Smoothness: off", "expected no 'off (off)' duplication, got: " .. main_dlg.buttons[3][1].text)
assert(main_dlg.buttons[4][1].text == "Fit Tolerance: balanced (100 / 200)")
assert(main_dlg.buttons[5][1].text == "Line-quality Penalties: balanced (10 / 10000)")
assert(main_dlg.buttons[6][1].text == "Emergency & Ending: balanced (6\u{202F}% / 33\u{202F}%)")
assert(main_dlg.buttons[7][1].text == "Close")

-- Hold on a main dialog row calls optionsutil.showValues
main_dlg.buttons[1][1].hold_callback()
assert(#env.show_values_calls == 1)
assert(env.show_values_calls[1].option.name == "justification_word_spacing")
assert(env.show_values_calls[1].prefix == "copt")
assert(env.show_values_calls[1].document == config_dialog.document)

-- 5. Tapping a row with spinbox opens preset picker with presets + Custom…
main_dlg.buttons[1][1].callback()
assert(#env.shown_dialogs == 2, "expected preset picker opened")
local picker_dlg = env.shown_dialogs[2]
assert(picker_dlg.title == "Word-space Limits")
assert(#picker_dlg.buttons == 4, "expected 3 presets + Custom…")
assert(picker_dlg.buttons[1][1].text == "tight (−25\u{202F}% / +35\u{202F}%)")
assert(picker_dlg.buttons[1][1].checked_func() == true, "expected tight checked")
assert(picker_dlg.buttons[1][1].no_refresh_checkmark == true)
assert(picker_dlg.buttons[2][1].checked_func() == false)
assert(picker_dlg.buttons[4][1].text == "Custom…")
assert(picker_dlg.buttons[4][1].checked_func() == false)

-- Hold on a preset calls onMakeDefault with human-readable toggle labels
picker_dlg.buttons[2][1].hold_callback()
assert(#default_calls == 1)
assert(default_calls[1].name == "justification_word_spacing")
assert(default_calls[1].labels[2] == "balanced")
assert(default_calls[1].position == 2)

-- Tapping a preset closes picker + main, runs onConfigChoose, and reopens main with updated summary
picker_dlg.buttons[2][1].callback()
assert(#choose_calls == 1)
assert(choose_calls[1].name == "justification_word_spacing" and choose_calls[1].position == 2)
assert(choose_calls[1].event == "SetJustificationWordSpacing")
env.drainTicks()
assert(#env.shown_dialogs == 3, "expected refreshed main dialog reopened on tickAfterNext")
local refreshed_main = env.shown_dialogs[3]
assert(refreshed_main.buttons[1][1].text == "Word-space Limits: balanced (−33\u{202F}% / +50\u{202F}%)")
assert(env.notify_sources[1] == "TOGGLE" and env.notify_sources[2] == "RESET")

-- 6. Tapping a row without spinbox (Letter-space Smoothness) has NO Custom… button
refreshed_main.buttons[3][1].callback()
local smooth_picker = env.shown_dialogs[4]
assert(smooth_picker.title == "Letter-space Smoothness")
assert(#smooth_picker.buttons == 4, "expected 4 presets and no Custom… button")
assert(smooth_picker.buttons[1][1].text == "off" and smooth_picker.buttons[1][1].checked_func() == true)
assert(smooth_picker.buttons[3][1].text == "smooth (0.50\u{202F}%)")

-- 7. Custom numeric value formatting & Custom… button delegating to original onConfigMoreChoose
config_dialog.configurable.justification_word_spacing = { 20, 45 }
config_dialog:onConfigMoreChoose(
    by_name.line_breaking_mode.values, 1, "line_breaking_mode", "SetLineBreakingMode",
    3, "Justification", by_name.line_breaking_mode.more_options_param
)
local custom_main = env.shown_dialogs[5]
assert(custom_main.buttons[1][1].text == "Word-space Limits: custom (−20\u{202F}% / +45\u{202F}%)")

custom_main.buttons[1][1].callback()
local custom_picker = env.shown_dialogs[6]
assert(custom_picker.buttons[1][1].checked_func() == false)
assert(custom_picker.buttons[2][1].checked_func() == false)
assert(custom_picker.buttons[3][1].checked_func() == false)
assert(custom_picker.buttons[4][1].text == "Custom… (−20\u{202F}% / +45\u{202F}%)")
assert(custom_picker.buttons[4][1].checked_func() == true)

custom_picker.buttons[4][1].callback()
assert(#env.orig_more_calls == 2, "expected Custom… to delegate to original ConfigDialog:onConfigMoreChoose")
local call = env.orig_more_calls[2]
assert(call.name == "justification_word_spacing")
assert(call.event == "SetJustificationWordSpacing")
assert(call.more_options_param.show_true_value_func == by_name.justification_word_spacing.show_true_value_func)
env.drainTicks()

-- 8. Close button closes the main dialog
custom_main.buttons[7][1].callback()
assert(env.closed_dialogs[#env.closed_dialogs] == custom_main)

print("test_knuth_compact_menu: OK")
