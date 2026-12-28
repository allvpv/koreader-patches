--[[--
User patch: Compact bottom-menu UI for Knuth / page-level justification.

Collapses the 9 Knuth justification rows in the `Aa` bottom config panel down
to a single `Justification  [ greedy | page-level | ⋮ ]` row:
  - Renames "Page-level Justification" to "Justification" so the left label
    column returns to its normal width (fixing truncation on stock rows like
    "Word Spacing" as well).
  - Hides all `justification_*` detail rows from the bottom bar (`show = false`)
    while keeping them registered for Configurable, `.sdr` metadata, defaults,
    and profiles.
  - Dims and disables `⋮` when `greedy` mode is active.
  - Tapping `⋮` in `page-level` mode opens a bottom-anchored sub-panel with a
    `TitleBar` and stacked full-width native `ToggleSwitch` controls for the 6
    editable settings (skipping locked no-op options):
      * 1-tap preset switching with live page updates above the panel
      * subtle right-aligned current value readout on each label line
      * hold label row for help / current & default values
      * hold preset to set as default
      * tap `⋮` on any row for KOReader's built-in `DoubleSpinWidget`

Safe no-op on stock KOReader builds without `line_breaking_mode`.
--]]

local Blitbuffer = require("ffi/blitbuffer")
local BottomContainer = require("ui/widget/container/bottomcontainer")
local ConfigDialog = require("ui/widget/configdialog")
local CreOptions = require("ui/data/creoptions")
local Device = require("device")
local FocusManager = require("ui/widget/focusmanager")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local Notification = require("ui/widget/notification")
local OverlapGroup = require("ui/widget/overlapgroup")
local RightContainer = require("ui/widget/container/rightcontainer")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local TitleBar = require("ui/widget/titlebar")
local ToggleSwitch = require("ui/widget/toggleswitch")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local optionsutil = require("ui/data/optionsutil")
local _ = require("gettext")
local Screen = Device.screen

-- Find `line_breaking_mode` and collect `justification_*` options in CreOptions.
local line_breaking_opt
local knuth_options = {}

local function isEditableOption(opt)
    if opt.values and #opt.values > 1 then
        return true
    end
    local p = opt.more_options_param
    if p then
        if p.left_min and p.left_max and p.left_max > p.left_min then
            return true
        end
        if p.right_min and p.right_max and p.right_max > p.right_min then
            return true
        end
        if p.value_min and p.value_max and p.value_max > p.value_min then
            return true
        end
    end
    return false
end

for _, tab in ipairs(CreOptions) do
    if tab.options then
        for _, opt in ipairs(tab.options) do
            if opt.name == "line_breaking_mode" then
                line_breaking_opt = opt
            elseif type(opt.name) == "string" and opt.name:match("^justification_") then
                opt.show = false
                if isEditableOption(opt) then
                    table.insert(knuth_options, opt)
                end
            end
        end
    end
end

-- No-op on stock KOReader builds without Knuth / page-level justification.
if not line_breaking_opt or #knuth_options == 0 then
    return
end

local function valuesEqual(a, b)
    if a == b then
        return true
    end
    if type(a) ~= "table" or type(b) ~= "table" or #a ~= #b then
        return false
    end
    for i = 1, #a do
        if a[i] ~= b[i] then
            return false
        end
    end
    return true
end

local function findActivePreset(option, current)
    if not option.values then
        return nil
    end
    for i, val in ipairs(option.values) do
        if valuesEqual(val, current) then
            return i
        end
    end
    return nil
end

local function getCurrentValue(option, configurable)
    local current = configurable[option.name]
    if current == nil then
        return option.default_value
    end
    return current
end

local function formatValue(option, value)
    if value == nil then
        return ""
    end
    if option.show_true_value_func then
        return option.show_true_value_func(value)
    end
    if type(value) == "table" then
        return table.concat(value, " / ")
    end
    return tostring(value)
end

local orig_onConfigMoreChoose = ConfigDialog.onConfigMoreChoose

local KnuthSettingsDialog = FocusManager:extend{
    name = "KnuthSettingsDialog",
    config_dialog = nil,
}

function KnuthSettingsDialog:init()
    self.layout = {}
    self.switches = {}
    self.value_widgets = {}
    self.options_by_name = {}
    self.configurable = self.config_dialog.configurable
    self.config_options = self.config_dialog.config_options

    local screen_w = Screen:getWidth()
    local screen_h = Screen:getHeight()
    local border_size = Size.border.default
    local panel_width = screen_w - 2 * border_size
    local h_padding = Size.padding.fullscreen
    local content_width = panel_width - 2 * h_padding
    local toggle_height = Screen:scaleBySize(30)
    local label_toggle_gap = Screen:scaleBySize(3)
    local row_gap = Screen:scaleBySize(11)
    local name_face = Font:getFace("cfont", 18)
    local value_face = Font:getFace("cfont", 15)

    local title_bar = TitleBar:new{
        width = panel_width,
        align = "left",
        title = _("Page-level justification"),
        title_h_padding = h_padding,
        with_bottom_line = true,
        close_callback = function()
            self:onClose()
        end,
        show_parent = self,
    }

    local rows = VerticalGroup:new{
        align = "left",
    }

    for idx, opt in ipairs(knuth_options) do
        self.options_by_name[opt.name] = opt
        local current = getCurrentValue(opt, self.configurable)
        local active_idx = findActivePreset(opt, current)

        local name_widget = TextWidget:new{
            text = opt.name_text,
            face = name_face,
            bold = false,
            fgcolor = Blitbuffer.COLOR_BLACK,
            max_width = math.floor(content_width * 0.65),
        }
        local value_widget = TextWidget:new{
            text = formatValue(opt, current),
            face = value_face,
            bold = false,
            fgcolor = Blitbuffer.COLOR_DARK_GRAY,
            max_width = math.floor(content_width * 0.35),
        }
        self.value_widgets[opt.name] = value_widget

        local label_h = math.max(name_widget:getSize().h, value_widget:getSize().h)
        local label_dimen = Geom:new{ w = content_width, h = label_h }
        local label_row = InputContainer:new{
            dimen = label_dimen,
            OverlapGroup:new{
                dimen = label_dimen:copy(),
                LeftContainer:new{
                    dimen = label_dimen:copy(),
                    name_widget,
                },
                RightContainer:new{
                    dimen = label_dimen:copy(),
                    value_widget,
                },
            },
        }
        label_row.ges_events = {
            HoldOptionLabel = {
                GestureRange:new{
                    ges = "hold",
                    range = function()
                        return label_row.dimen
                    end,
                },
            },
        }
        label_row.onHoldOptionLabel = function()
            optionsutil.showValues(
                self.configurable,
                opt,
                self.config_options and self.config_options.prefix or "copt",
                self.config_dialog.document
            )
            return true
        end

        local toggle = {}
        if opt.toggle then
            for i = 1, #opt.toggle do
                toggle[i] = opt.toggle[i]
            end
        end
        if opt.more_options and opt.more_options_param then
            table.insert(toggle, "⋮")
        end

        local switch = ToggleSwitch:new{
            width = content_width,
            height = toggle_height,
            font_face = "cfont",
            font_size = 16,
            name = opt.name,
            name_text = opt.name_text,
            toggle = toggle,
            alternate = opt.alternate,
            values = opt.values,
            args = opt.args,
            event = opt.event,
            hide_on_apply = opt.hide_on_apply,
            config = self,
            enabled = true,
            row_count = 1,
            callback = function(pos)
                if toggle[pos] == "⋮" then
                    self:openCustomSpinWidget(opt)
                end
            end,
        }
        switch:setPosition(active_idx)
        self.switches[opt.name] = switch
        table.insert(self.layout, { switch })

        table.insert(rows, label_row)
        table.insert(rows, VerticalSpan:new{ width = label_toggle_gap })
        table.insert(rows, switch)
        if idx < #knuth_options then
            table.insert(rows, VerticalSpan:new{ width = row_gap })
        end
    end

    local body = FrameContainer:new{
        bordersize = 0,
        padding_left = h_padding,
        padding_right = h_padding,
        padding_top = Size.padding.default,
        padding_bottom = Size.padding.large,
        rows,
    }

    self.dialog_frame = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = border_size,
        padding = 0,
        VerticalGroup:new{
            align = "center",
            title_bar,
            body,
        },
    }

    self[1] = BottomContainer:new{
        dimen = Screen:getSize(),
        self.dialog_frame,
    }

    if Device:isTouchDevice() then
        local screen_range = Geom:new{ x = 0, y = 0, w = screen_w, h = screen_h }
        self.ges_events.TapCloseMenu = {
            GestureRange:new{
                ges = "tap",
                range = screen_range,
            },
        }
        self.ges_events.SwipeCloseMenu = {
            GestureRange:new{
                ges = "swipe",
                range = screen_range,
            },
        }
    end
    if Device:hasKeys() and Device.input and Device.input.group and Device.input.group.Back then
        self.key_events.Close = { { Device.input.group.Back } }
    end
end

function KnuthSettingsDialog:updateValueLabel(name)
    local widget = self.value_widgets[name]
    local opt = self.options_by_name[name]
    if widget and opt then
        local current = getCurrentValue(opt, self.configurable)
        widget:setText(formatValue(opt, current))
    end
end

function KnuthSettingsDialog:update()
    for _, opt in ipairs(knuth_options) do
        local current = getCurrentValue(opt, self.configurable)
        local switch = self.switches[opt.name]
        if switch then
            switch:setPosition(findActivePreset(opt, current))
        end
        local widget = self.value_widgets[opt.name]
        if widget then
            widget:setText(formatValue(opt, current))
        end
    end
end

function KnuthSettingsDialog:onConfigChoice(option_name, option_value)
    return self.config_dialog:onConfigChoice(option_name, option_value)
end

function KnuthSettingsDialog:onConfigEvent(option_event, option_arg, when_applied_callback)
    return self.config_dialog:onConfigEvent(option_event, option_arg, when_applied_callback)
end

function KnuthSettingsDialog:findOptionByName(name)
    if self.config_dialog.findOptionByName then
        return self.config_dialog:findOptionByName(name)
    end
    return self.options_by_name[name]
end

function KnuthSettingsDialog:onConfigChoose(values, name, event, args, position)
    UIManager:tickAfterNext(function()
        if values then
            self:onConfigChoice(name, values[position])
        end
        if event then
            args = args or {}
            self:onConfigEvent(event, args[position])
        end
        self:updateValueLabel(name)
        UIManager:setDirty(self, function()
            return "ui", self.dialog_frame.dimen
        end)
    end)
end

function KnuthSettingsDialog:onMakeDefault(name, name_text, values, labels, position)
    self.config_dialog:onMakeDefault(name, name_text, values, labels, position)
end

function KnuthSettingsDialog:openCustomSpinWidget(opt)
    local switch = self.switches[opt.name]
    if switch then
        switch.position = findActivePreset(opt, getCurrentValue(opt, self.configurable))
    end
    if opt.show_true_value_func and not opt.more_options_param.show_true_value_func then
        opt.more_options_param.show_true_value_func = opt.show_true_value_func
    end
    Notification:setNotifySource(Notification.SOURCE_BOTTOM_MENU_MORE)
    orig_onConfigMoreChoose(
        self,
        opt.values,
        opt.default_value,
        opt.name,
        opt.event,
        nil,
        opt.name_text,
        opt.more_options_param
    )
    UIManager:tickAfterNext(function()
        Notification:resetNotifySource()
    end)
end

function KnuthSettingsDialog:onShow()
    local parent_dimen = self.config_dialog.dialog_frame and self.config_dialog.dialog_frame.dimen
    UIManager:setDirty("all", function()
        local dimen = self.dialog_frame.dimen
        if parent_dimen and dimen and dimen.combine then
            dimen = dimen:combine(parent_dimen)
        end
        return "ui", dimen
    end)
end

function KnuthSettingsDialog:onCloseWidget()
    self.config_dialog.skip_paint = nil
    if self.config_dialog.update then
        self.config_dialog:update()
    end
    local parent_dimen = self.config_dialog.dialog_frame and self.config_dialog.dialog_frame.dimen
    UIManager:setDirty("all", function()
        local dimen = self.dialog_frame.dimen
        if parent_dimen and dimen and dimen.combine then
            dimen = dimen:combine(parent_dimen)
        end
        return "ui", dimen
    end)
end

function KnuthSettingsDialog:onClose()
    UIManager:close(self)
    return true
end

function KnuthSettingsDialog:onTapCloseMenu(_, ges_ev)
    if ges_ev.pos:notIntersectWith(self.dialog_frame.dimen) then
        self:onClose()
    end
    return true
end

function KnuthSettingsDialog:onSwipeCloseMenu(_, ges_ev)
    if ges_ev.direction == "south" and ges_ev.pos:intersectWith(self.dialog_frame.dimen) then
        self:onClose()
        return true
    end
end

local function openKnuthDialog(config_dialog)
    if not config_dialog or not config_dialog.configurable or config_dialog.configurable.line_breaking_mode ~= 1 then
        return
    end
    config_dialog.skip_paint = true
    UIManager:show(KnuthSettingsDialog:new{
        config_dialog = config_dialog,
    })
end

-- Update `line_breaking_mode` in CreOptions: shorter label + `⋮` button.
line_breaking_opt.name_text = _("Justification")
line_breaking_opt.more_options = true
line_breaking_opt.more_options_param = {
    custom_callback = openKnuthDialog,
}

-- Dispatch `more_options_param.custom_callback` from ConfigDialog:onConfigMoreChoose.
function ConfigDialog:onConfigMoreChoose(values, default_value_orig, name, event, args, name_text, more_options_param)
    if more_options_param and more_options_param.custom_callback then
        more_options_param.custom_callback(self)
        return
    end
    return orig_onConfigMoreChoose(self, values, default_value_orig, name, event, args, name_text, more_options_param)
end

-- Dim and disable the `⋮` cell on the `Justification` toggle while in `greedy` mode.
local function isLineBreakingMoreSwitch(switch)
    return switch.name == "line_breaking_mode"
        and switch.toggle
        and switch.toggle[3] == "⋮"
end

local function isPageLevelActive(switch)
    if switch.config and switch.config.configurable then
        return switch.config.configurable.line_breaking_mode == 1
    end
    return switch.position == 2
end

local orig_toggle_update = ToggleSwitch.update
function ToggleSwitch:update()
    orig_toggle_update(self)
    if isLineBreakingMoreSwitch(self) then
        local more_cell = self.toggle_content and self.toggle_content[1] and self.toggle_content[1][3]
        if more_cell then
            local is_page_level
            if self.position == 1 or self.position == 2 then
                is_page_level = (self.position == 2)
            else
                is_page_level = isPageLevelActive(self)
            end
            more_cell.dim = not is_page_level
        end
    end
end

local orig_toggle_onTapSelect = ToggleSwitch.onTapSelect
function ToggleSwitch:onTapSelect(arg, gev)
    if isLineBreakingMoreSwitch(self) and gev then
        local pos = self:calculatePosition(gev)
        if self.toggle[pos] == "⋮" and not isPageLevelActive(self) then
            return true
        end
    end
    return orig_toggle_onTapSelect(self, arg, gev)
end
