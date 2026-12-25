--[[--
Minimal edge-to-edge reading progress bar below the book cover on KOReader's
sleep screen: dark-gray unread track, light-gray/white fill, super thin,
no borders or chapter ticks, never overlaps the cover artwork.

Install: copy into `koreader/patches/2-screensaver-progress-bar.lua` and restart KOReader.
--]]--

local Blitbuffer = require("ffi/blitbuffer")
local BookList = require("ui/widget/booklist")
local Device = require("device")
local ProgressWidget = require("ui/widget/progresswidget")
local Screensaver = require("ui/screensaver")
local ScreenSaverWidget = require("ui/widget/screensaverwidget")
local VerticalGroup = require("ui/widget/verticalgroup")
local Screen = Device.screen

-- Appearance (easy to tweak):
local BAR_HEIGHT = Screen:scaleBySize(3)            -- ~6 px (~0.5 mm) on 300 DPI PW5 (try 2 for ~4 px)
local BG_COLOR = Blitbuffer.COLOR_GRAY_2            -- very dark gray unread track (COLOR_GRAY_1 darker, COLOR_GRAY_3 lighter)
local FILL_COLOR = Blitbuffer.COLOR_GRAY_D          -- light-gray reading progress (or COLOR_WHITE for max contrast)

local function getReadingPercent()
    local ui = Screensaver.ui
    if ui and ui.document and ui.view and ui.view.footer then
        return ui.view.footer.percent_finished
    end
    local lastfile = G_reader_settings:readSetting("lastfile")
    if lastfile and BookList.hasBookBeenOpened(lastfile) then
        local book_info = BookList.getBookInfo(lastfile)
        return book_info and book_info.percent_finished
    end
end

local function shrinkCoverHeight(widget, target_h)
    if not widget then return end
    if widget.height then
        widget.height = target_h
    end
    if widget.dimen and widget.dimen.h then
        widget.dimen.h = target_h
    end
    if widget[1] then
        shrinkCoverHeight(widget[1], target_h)
    end
end

local orig_init = ScreenSaverWidget.init

function ScreenSaverWidget:init()
    if Screensaver.screensaver_type == "cover" and self.widget then
        local percent = getReadingPercent()
        if percent then
            percent = math.max(0, math.min(1, percent))
            local screen_w, screen_h = Screen:getWidth(), Screen:getHeight()

            shrinkCoverHeight(self.widget, screen_h - BAR_HEIGHT)

            self.widget = VerticalGroup:new{
                align = "left",
                self.widget,
                ProgressWidget:new{
                    width = screen_w,
                    height = BAR_HEIGHT,
                    percentage = percent,
                    margin_h = 0,
                    margin_v = 0,
                    bordersize = 0,
                    radius = 0,
                    bgcolor = BG_COLOR,
                    fillcolor = FILL_COLOR,
                },
            }
        end
    end

    return orig_init(self)
end
