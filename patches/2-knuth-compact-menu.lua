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
  - Tapping `⋮` in `page-level` mode opens a `ButtonDialog` listing the editable
    page-level justification settings (skipping locked no-op options), with
    preset pickers, hold-for-help, hold-to-set-default, and `Custom…` numeric
    spinboxes via KOReader's built-in `ConfigDialog:onConfigMoreChoose`.

Safe no-op on stock KOReader builds without `line_breaking_mode`.
--]]

local ButtonDialog = require("ui/widget/buttondialog")
local ConfigDialog = require("ui/widget/configdialog")
local CreOptions = require("ui/data/creoptions")
local Notification = require("ui/widget/notification")
local ToggleSwitch = require("ui/widget/toggleswitch")
local UIManager = require("ui/uimanager")
local optionsutil = require("ui/data/optionsutil")
local T = require("ffi/util").template
local _ = require("gettext")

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

local function formatValue(option, value)
    if value == nil then
        return nil
    end
    if option.show_true_value_func then
        return option.show_true_value_func(value)
    end
    if type(value) == "table" then
        return table.concat(value, " / ")
    end
    return tostring(value)
end

local function formatPresetText(option, idx)
    local label = option.toggle[idx]
    local formatted = option.values and formatValue(option, option.values[idx])
    if formatted and formatted ~= "" and formatted ~= label then
        return T("%1 (%2)", label, formatted)
    end
    return label
end

local function getCurrentValue(option, configurable)
    local current = configurable[option.name]
    if current == nil then
        return option.default_value
    end
    return current
end

local function formatRowSummary(option, configurable)
    local current = getCurrentValue(option, configurable)
    local active_idx = findActivePreset(option, current)
    local value_text
    if active_idx then
        value_text = formatPresetText(option, active_idx)
    else
        local formatted = formatValue(option, current)
        value_text = formatted and T(_("custom (%1)"), formatted) or _("custom")
    end
    return T("%1: %2", option.name_text, value_text)
end

local orig_onConfigMoreChoose = ConfigDialog.onConfigMoreChoose
local openKnuthDialog

local function openPresetPicker(config_dialog, main_dialog, option)
    local current = getCurrentValue(option, config_dialog.configurable)
    local active_idx = findActivePreset(option, current)
    local buttons = {}
    local picker_dialog

    if option.toggle then
        for i = 1, #option.toggle do
            table.insert(buttons, {
                {
                    text = formatPresetText(option, i),
                    align = "left",
                    checked_func = function()
                        return i == active_idx
                    end,
                    no_refresh_checkmark = true,
                    callback = function()
                        UIManager:close(picker_dialog)
                        UIManager:close(main_dialog)
                        Notification:setNotifySource(Notification.SOURCE_BOTTOM_MENU_TOGGLE)
                        config_dialog:onConfigChoose(
                            option.values,
                            option.name,
                            option.event,
                            option.args,
                            i,
                            option.hide_on_apply
                        )
                        UIManager:tickAfterNext(function()
                            Notification:resetNotifySource()
                            openKnuthDialog(config_dialog)
                        end)
                    end,
                    hold_callback = function()
                        config_dialog:onMakeDefault(
                            option.name,
                            option.name_text,
                            option.values or option.args,
                            option.toggle,
                            i
                        )
                    end,
                },
            })
        end
    end

    if option.more_options_param then
        local custom_text = _("Custom…")
        if active_idx == nil then
            local formatted = formatValue(option, current)
            if formatted and formatted ~= "" then
                custom_text = T(_("Custom… (%1)"), formatted)
            end
        end
        table.insert(buttons, {
            {
                text = custom_text,
                align = "left",
                checked_func = function()
                    return active_idx == nil
                end,
                no_refresh_checkmark = true,
                callback = function()
                    UIManager:close(picker_dialog)
                    UIManager:close(main_dialog)
                    if option.show_true_value_func and not option.more_options_param.show_true_value_func then
                        option.more_options_param.show_true_value_func = option.show_true_value_func
                    end
                    Notification:setNotifySource(Notification.SOURCE_BOTTOM_MENU_MORE)
                    orig_onConfigMoreChoose(
                        config_dialog,
                        option.values,
                        option.default_value,
                        option.name,
                        option.event,
                        nil,
                        option.name_text,
                        option.more_options_param
                    )
                    UIManager:tickAfterNext(function()
                        Notification:resetNotifySource()
                    end)
                end,
            },
        })
    end

    picker_dialog = ButtonDialog:new{
        title = option.name_text,
        title_align = "center",
        use_info_style = false,
        width_factor = 0.8,
        buttons = buttons,
    }
    UIManager:show(picker_dialog)
end

openKnuthDialog = function(config_dialog)
    if not config_dialog or not config_dialog.configurable or config_dialog.configurable.line_breaking_mode ~= 1 then
        return
    end
    local buttons = {}
    local main_dialog

    for _, opt in ipairs(knuth_options) do
        table.insert(buttons, {
            {
                text = formatRowSummary(opt, config_dialog.configurable),
                align = "left",
                callback = function()
                    openPresetPicker(config_dialog, main_dialog, opt)
                end,
                hold_callback = function()
                    optionsutil.showValues(
                        config_dialog.configurable,
                        opt,
                        config_dialog.config_options and config_dialog.config_options.prefix or "copt",
                        config_dialog.document
                    )
                end,
            },
        })
    end

    table.insert(buttons, {
        {
            text = _("Close"),
            callback = function()
                UIManager:close(main_dialog)
            end,
        },
    })

    main_dialog = ButtonDialog:new{
        title = _("Page-level justification"),
        title_align = "center",
        use_info_style = false,
        buttons = buttons,
    }
    UIManager:show(main_dialog)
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
