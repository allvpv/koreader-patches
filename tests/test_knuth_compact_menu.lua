-- Unit tests for patches/2-knuth-compact-menu.lua
-- Run with: luajit tests/test_knuth_compact_menu.lua

local function makeMocks(with_knuth)
    local shown_dialogs = {}
    local closed_dialogs = {}
    local dirty_calls = {}
    local tick_queue = {}
    local notify_sources = {}
    local show_values_calls = {}
    local orig_more_calls = {}
    local orig_tap_calls = {}
    local created_switches = {}

    local function makeContainer(kind)
        local M = {}
        function M:extend(o)
            o = o or {}
            return setmetatable(o, { __index = self })
        end
        function M:new(o)
            o = o or {}
            o._type = kind
            setmetatable(o, { __index = self })
            if not o.ges_events then o.ges_events = {} end
            if not o.key_events then o.key_events = {} end
            if o.init then o:init() end
            return o
        end
        return M
    end

    local Geom = {}
    function Geom:new(o)
        o = o or { x = 0, y = 0, w = 0, h = 0 }
        o.x = o.x or 0
        o.y = o.y or 0
        o.w = o.w or 0
        o.h = o.h or 0
        return setmetatable(o, { __index = self })
    end
    function Geom:copy()
        return Geom:new{ x = self.x, y = self.y, w = self.w, h = self.h }
    end
    function Geom:combine(other)
        return Geom:new{
            x = math.min(self.x, other.x),
            y = math.min(self.y, other.y),
            w = math.max(self.w, other.w),
            h = math.max(self.h, other.h),
        }
    end
    function Geom:intersectWith(other)
        return self.x >= other.x and self.x <= other.x + other.w
            and self.y >= other.y and self.y <= other.y + other.h
    end
    function Geom:notIntersectWith(other)
        return not self:intersectWith(other)
    end

    local TextWidget = {}
    function TextWidget:new(o)
        o = o or {}
        o._type = "TextWidget"
        return setmetatable(o, { __index = self })
    end
    function TextWidget:getSize()
        return Geom:new{ w = #(self.text or "") * 10, h = 24 }
    end
    function TextWidget:setText(t)
        self.text = t
    end

    local TitleBar = makeContainer("TitleBar")
    local FrameContainer = makeContainer("FrameContainer")
    local BottomContainer = makeContainer("BottomContainer")
    local InputContainer = makeContainer("InputContainer")
    local FocusManager = makeContainer("FocusManager")
    local LeftContainer = makeContainer("LeftContainer")
    local RightContainer = makeContainer("RightContainer")
    local OverlapGroup = makeContainer("OverlapGroup")
    local VerticalGroup = makeContainer("VerticalGroup")
    local VerticalSpan = makeContainer("VerticalSpan")
    local GestureRange = makeContainer("GestureRange")

    local UIManager = {}
    function UIManager:show(w)
        table.insert(shown_dialogs, w)
        if w.dialog_frame and not w.dialog_frame.dimen then
            w.dialog_frame.dimen = Geom:new{ x = 0, y = 800, w = 1236, h = 848 }
        end
        if w.onShow then w:onShow() end
    end
    function UIManager:close(w)
        table.insert(closed_dialogs, w)
        if w.onCloseWidget then w:onCloseWidget() end
    end
    function UIManager:setDirty(w, region)
        local rtype, dimen
        if type(region) == "function" then
            rtype, dimen = region()
        else
            rtype = region
        end
        table.insert(dirty_calls, { widget = w, rtype = rtype, dimen = dimen })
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
            target = self,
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
    function ToggleSwitch:new(o)
        o = o or {}
        o._type = "ToggleSwitch"
        local cells = {}
        for i = 1, #(o.toggle or {}) do
            cells[i] = { dim = false }
        end
        o.toggle_content = { cells }
        setmetatable(o, { __index = self })
        table.insert(created_switches, o)
        return o
    end
    function ToggleSwitch:setPosition(pos)
        self.position = pos
        self:update()
    end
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
        if self.toggle[self.position] ~= "⋮" and self.config and self.config.onConfigChoose then
            self.config:onConfigChoose(self.values, self.name, self.event, self.args, self.position, self.hide_on_apply)
        end
        return true
    end
    function ToggleSwitch:onHoldSelect(_, gev)
        local pos = self:calculatePosition(gev)
        if self.toggle[pos] == "⋮" or not self.config or not self.config.onMakeDefault then
            return true
        end
        self.config:onMakeDefault(self.name, self.name_text, self.values or self.args, self.toggle, pos)
        return true
    end

    local Device = {
        isTouchDevice = function() return true end,
        hasKeys = function() return true end,
        input = { group = { Back = { "Back" } } },
        screen = {
            getWidth = function() return 1236 end,
            getHeight = function() return 1648 end,
            getSize = function() return Geom:new{ x = 0, y = 0, w = 1236, h = 1648 } end,
            scaleBySize = function(_, n) return n * 2 end,
        },
    }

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
                -- Locked no-op option (should be hidden AND omitted from sub-panel)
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
                -- Locked no-op option (should be hidden AND omitted from sub-panel)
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

    package.loaded["ffi/blitbuffer"] = { COLOR_WHITE = "white", COLOR_BLACK = "black", COLOR_DARK_GRAY = "darkgray" }
    package.loaded["ui/widget/container/bottomcontainer"] = BottomContainer
    package.loaded["ui/widget/configdialog"] = ConfigDialog
    package.loaded["ui/data/creoptions"] = CreOptions
    package.loaded["device"] = Device
    package.loaded["ui/widget/focusmanager"] = FocusManager
    package.loaded["ui/font"] = { getFace = function(_, f, s) return { face = f, size = s } end }
    package.loaded["ui/widget/container/framecontainer"] = FrameContainer
    package.loaded["ui/geometry"] = Geom
    package.loaded["ui/gesturerange"] = GestureRange
    package.loaded["ui/widget/container/inputcontainer"] = InputContainer
    package.loaded["ui/widget/container/leftcontainer"] = LeftContainer
    package.loaded["ui/widget/notification"] = Notification
    package.loaded["ui/widget/overlapgroup"] = OverlapGroup
    package.loaded["ui/widget/container/rightcontainer"] = RightContainer
    package.loaded["ui/size"] = {
        border = { default = 2 },
        padding = { default = 10, large = 20, fullscreen = 30 },
    }
    package.loaded["ui/widget/textwidget"] = TextWidget
    package.loaded["ui/widget/titlebar"] = TitleBar
    package.loaded["ui/widget/toggleswitch"] = ToggleSwitch
    package.loaded["ui/uimanager"] = UIManager
    package.loaded["ui/widget/verticalgroup"] = VerticalGroup
    package.loaded["ui/widget/verticalspan"] = VerticalSpan
    package.loaded["ui/data/optionsutil"] = optionsutil
    package.loaded["gettext"] = function(s) return s end

    return {
        CreOptions = CreOptions,
        ConfigDialog = ConfigDialog,
        ToggleSwitch = ToggleSwitch,
        UIManager = UIManager,
        Geom = Geom,
        shown_dialogs = shown_dialogs,
        closed_dialogs = closed_dialogs,
        dirty_calls = dirty_calls,
        drainTicks = drainTicks,
        notify_sources = notify_sources,
        show_values_calls = show_values_calls,
        orig_more_calls = orig_more_calls,
        orig_tap_calls = orig_tap_calls,
        created_switches = created_switches,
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

for _, name in ipairs({
    "justification_word_spacing",
    "justification_letter_spacing",
    "justification_tracking_smoothness",
    "justification_tolerance",
    "justification_hyphen_penalty",
    "justification_line_penalty",
    "justification_hyphen_demerits",
    "justification_line_limits",
}) do
    assert(by_name[name].show == false, "expected show = false on " .. name)
end
assert(by_name.word_spacing.show == nil and by_name.word_expansion.show == nil)

-- Fake ConfigDialog instance
local choice_calls = {}
local event_calls = {}
local default_calls = {}
local parent_updates = 0
local config_dialog = setmetatable({
    config_options = env.CreOptions,
    document = { _mock_doc = true },
    dialog_frame = { dimen = env.Geom:new{ x = 0, y = 1100, w = 1236, h = 548 } },
    configurable = {
        line_breaking_mode = 0,
        justification_word_spacing = { 25, 35 },
        justification_letter_spacing = { 1, 0 },
        justification_tracking_smoothness = 0,
        justification_tolerance = { 100, 200 },
        justification_line_penalty = { 10, 10000 },
        justification_line_limits = { 6, 33 },
    },
    onConfigChoice = function(self, name, value)
        table.insert(choice_calls, { name = name, value = value })
        self.configurable[name] = value
    end,
    onConfigEvent = function(_, event, arg)
        table.insert(event_calls, { event = event, arg = arg })
    end,
    onMakeDefault = function(_, name, name_text, values, labels, position)
        table.insert(default_calls, {
            name = name, name_text = name_text,
            values = values, labels = labels, position = position,
        })
    end,
    update = function()
        parent_updates = parent_updates + 1
    end,
}, { __index = env.ConfigDialog })

local function makeBottomBarSwitch(name, toggle, position)
    local sw = env.ToggleSwitch:new{
        name = name,
        toggle = toggle,
        config = config_dialog,
        callback = function(pos)
            if toggle[pos] == "⋮" and name == "line_breaking_mode" then
                local opt = by_name.line_breaking_mode
                config_dialog:onConfigMoreChoose(opt.values, opt.default_value, opt.name, opt.event, pos, opt.name_text, opt.more_options_param)
            end
        end,
    }
    sw:setPosition(position)
    return sw
end

-- 3. Option A: greedy mode dims `⋮` and ignores taps on `⋮`
local jb_switch = makeBottomBarSwitch("line_breaking_mode", { "greedy", "page-level", "⋮" }, 1)
assert(jb_switch.toggle_content[1][3].dim == true, "expected `⋮` dimmed in greedy mode")
assert(jb_switch.toggle_content[1][1].dim == false, "expected `greedy` not dimmed")

local handled = jb_switch:onTapSelect(nil, { mock_pos = 3 })
assert(handled == true, "expected tap on disabled `⋮` consumed")
assert(#env.orig_tap_calls == 0, "expected tap on `⋮` in greedy mode not forwarded")
assert(#env.shown_dialogs == 0, "expected no sub-panel opened in greedy mode")
assert(jb_switch.position == 1, "expected switch position unchanged")

-- Unrelated toggle switch (e.g., word_expansion) is never dimmed or blocked
local we_switch = makeBottomBarSwitch("word_expansion", { "none", "some", "⋮" }, 1)
assert(we_switch.toggle_content[1][3].dim == false)
we_switch:onTapSelect(nil, { mock_pos = 3 })
assert(#env.orig_tap_calls == 1)

-- Unrelated ConfigDialog:onConfigMoreChoose delegates to original
config_dialog:onConfigMoreChoose({ 0, 5, 15 }, 0, "word_expansion", "SetWordExpansion", 3, "Word Expansion", { value_min = 0 })
assert(#env.orig_more_calls == 1 and env.orig_more_calls[1].name == "word_expansion")

-- 4. Switching to page-level un-dims `⋮` and opens bottom-anchored Option 1 sub-panel
jb_switch:onTapSelect(nil, { mock_pos = 2 })
assert(jb_switch.position == 2)
assert(jb_switch.toggle_content[1][3].dim == false, "expected `⋮` un-dimmed immediately on tap of page-level")
config_dialog.configurable.line_breaking_mode = 1

local switches_before = #env.created_switches
jb_switch:onTapSelect(nil, { mock_pos = 3 })
assert(#env.shown_dialogs == 1, "expected KnuthSettingsDialog opened")
assert(config_dialog.skip_paint == true, "expected underlying ConfigDialog hidden while sub-panel is open")

local sub = env.shown_dialogs[1]
assert(sub.name == "KnuthSettingsDialog")
assert(sub[1]._type == "BottomContainer", "expected bottom-anchored panel")
assert(#sub.layout == 6, "expected 6 editable stacked ToggleSwitch rows, got " .. #sub.layout)

-- Verify TitleBar & exact 6 editable ToggleSwitches (no hyphen_penalty / hyphen_demerits)
local title_bar = sub.dialog_frame[1][1]
assert(title_bar._type == "TitleBar")
assert(title_bar.title == "Page-level justification")
assert(title_bar.with_bottom_line == true)

local expected_names = {
    "justification_word_spacing",
    "justification_letter_spacing",
    "justification_tracking_smoothness",
    "justification_tolerance",
    "justification_line_penalty",
    "justification_line_limits",
}
for i, expected in ipairs(expected_names) do
    local sw = sub.layout[i][1]
    assert(sw.name == expected, "row " .. i .. " expected " .. expected .. ", got " .. tostring(sw.name))
    assert(sw.width == 1236 - 4 - 60, "expected full content width for ToggleSwitch")
end

-- Verify toggle labels & `⋮` presence (5 numeric rows have `⋮`, tracking smoothness does not)
assert(#sub.layout[1][1].toggle == 4 and sub.layout[1][1].toggle[4] == "⋮")
assert(sub.layout[1][1].position == 1, "expected Word-space Limits initial preset = 1 (tight)")
assert(#sub.layout[2][1].toggle == 3 and sub.layout[2][1].toggle[3] == "⋮")
assert(sub.layout[2][1].position == 2, "expected Letter-space Limits initial preset = 2 (−1% fallback)")
assert(#sub.layout[3][1].toggle == 4 and sub.layout[3][1].toggle[4] == "relaxed")
assert(sub.layout[3][1].position == 1, "expected Smoothness initial preset = 1 (off)")

-- Verify initial right-aligned value readouts
assert(sub.value_widgets.justification_word_spacing.text == "−25\u{202F}% / +35\u{202F}%")
assert(sub.value_widgets.justification_tracking_smoothness.text == "off")
assert(sub.value_widgets.justification_tolerance.text == "100 / 200")
assert(sub.value_widgets.justification_line_penalty.text == "10 / 10000")
assert(sub.value_widgets.justification_line_limits.text == "6\u{202F}% / 33\u{202F}%")

-- 5. 1-tap preset selection updates configurable, fires event, updates value readout live, keeps ConfigDialog hidden
sub.layout[1][1]:onTapSelect(nil, { mock_pos = 3 }) -- loose ({40, 75})
env.drainTicks()
assert(#choice_calls == 1 and choice_calls[1].name == "justification_word_spacing")
assert(choice_calls[1].value[1] == 40 and choice_calls[1].value[2] == 75)
assert(#event_calls == 1 and event_calls[1].event == "SetJustificationWordSpacing")
assert(sub.value_widgets.justification_word_spacing.text == "−40\u{202F}% / +75\u{202F}%", "expected live value label update")
assert(config_dialog.skip_paint == true, "expected ConfigDialog to stay hidden while tweaking presets")

-- 6. Hold on preset calls config_dialog:onMakeDefault
sub.layout[1][1]:onHoldSelect(nil, { mock_pos = 2 }) -- balanced
assert(#default_calls == 1)
assert(default_calls[1].name == "justification_word_spacing")
assert(default_calls[1].labels[2] == "balanced")
assert(default_calls[1].position == 2)

-- 7. Hold on label row calls optionsutil.showValues
local body_rows = sub.dialog_frame[1][2][1]
local first_label_row = body_rows[1]
first_label_row:onHoldOptionLabel()
assert(#env.show_values_calls == 1)
assert(env.show_values_calls[1].option.name == "justification_word_spacing")
assert(env.show_values_calls[1].prefix == "copt")
assert(env.show_values_calls[1].document == config_dialog.document)

-- 8. Tap outside closes sub-panel and restores ConfigDialog; tap inside does not close
sub:onTapCloseMenu(nil, { pos = env.Geom:new{ x = 500, y = 1000 } }) -- inside [800..1648]
assert(#env.closed_dialogs == 0, "expected tap inside panel not to close")

sub:onTapCloseMenu(nil, { pos = env.Geom:new{ x = 500, y = 200 } }) -- above panel
assert(#env.closed_dialogs == 1 and env.closed_dialogs[1] == sub)
assert(config_dialog.skip_paint == nil, "expected ConfigDialog restored on close")
assert(parent_updates == 1, "expected ConfigDialog:update() called on close")

-- 9. Custom numeric value leaves no preset highlighted, shows numeric readout,
--    and `⋮` runs orig_onConfigMoreChoose on KnuthSettingsDialog itself so closing
--    DoubleSpinWidget returns to Page-level justification (not the Aa bar).
config_dialog.configurable.justification_word_spacing = { 20, 45 }
jb_switch:onTapSelect(nil, { mock_pos = 3 })
local sub2 = env.shown_dialogs[2]
assert(sub2.layout[1][1].position == nil, "expected no preset highlighted for custom value")
assert(sub2.value_widgets.justification_word_spacing.text == "−20\u{202F}% / +45\u{202F}%")

-- Tap `⋮` on Word-space Limits row inside sub-panel
local closed_before = #env.closed_dialogs
sub2.layout[1][1]:onTapSelect(nil, { mock_pos = 4 })
assert(#env.closed_dialogs == closed_before, "expected KnuthSettingsDialog NOT closed when opening DoubleSpinWidget")
assert(sub2.layout[1][1].position == nil, "expected switch.position restored (not stuck on 4 = `⋮`)")
assert(config_dialog.skip_paint == true, "expected Aa ConfigDialog to remain hidden")
assert(#env.orig_more_calls == 2, "expected orig_onConfigMoreChoose called for DoubleSpinWidget")
local spin_call = env.orig_more_calls[2]
assert(spin_call.target == sub2, "expected orig_onConfigMoreChoose to target KnuthSettingsDialog")
assert(spin_call.name == "justification_word_spacing")
assert(spin_call.event == "SetJustificationWordSpacing")
assert(spin_call.more_options_param.show_true_value_func == by_name.justification_word_spacing.show_true_value_func)
env.drainTicks()
assert(env.notify_sources[#env.notify_sources - 1] == "MORE" and env.notify_sources[#env.notify_sources] == "RESET")

-- Simulate DoubleSpinWidget Apply (back to balanced preset {33, 50}) & Close
spin_call.target.skip_paint = true
spin_call.target:onConfigChoice("justification_word_spacing", { 33, 50 })
spin_call.target:onConfigEvent("SetJustificationWordSpacing", { 33, 50 })
spin_call.target:update()
spin_call.target.skip_paint = nil
assert(sub2.layout[1][1].position == 2, "expected preset highlight updated after DoubleSpinWidget Apply")
assert(sub2.value_widgets.justification_word_spacing.text == "−33\u{202F}% / +50\u{202F}%")
assert(config_dialog.skip_paint == true, "expected Aa bar still hidden until Page-level justification closes")

-- Closing Page-level justification finally restores Aa bar
sub2:onClose()
assert(config_dialog.skip_paint == nil, "expected Aa bar restored when Page-level justification closes")

print("test_knuth_compact_menu: OK")
