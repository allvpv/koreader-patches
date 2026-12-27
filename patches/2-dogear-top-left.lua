--[[--
Move KOReader's bookmark dogear icon from the top-right corner to the top-left
corner (rotated 90° to hug the top-left edge, sized against the left margin).

Install: copy into `koreader/patches/2-dogear-top-left.lua` and restart KOReader.
--]]--

local LeftContainer = require("ui/widget/container/leftcontainer")
local ReaderDogear = require("apps/reader/modules/readerdogear")

local orig_setupDogear = ReaderDogear.setupDogear

function ReaderDogear:setupDogear(new_dogear_size)
    local prev_size = self.dogear_size
    orig_setupDogear(self, new_dogear_size)
    if self.dogear_size ~= prev_size and self[1] then
        self.icon.rotation_angle = 90
        self[1] = LeftContainer:new{
            dimen = self[1].dimen,
            allow_mirroring = false,
            self.vgroup,
        }
    end
end

local orig_onSetPageMargins = ReaderDogear.onSetPageMargins

function ReaderDogear:onSetPageMargins(margins)
    if margins then
        -- KOReader passes margins as { left, top, right, bottom } and sizes the dogear
        -- from max(top, right). Pass left (margins[1]) in the right slot (margins[3])
        -- without mutating the caller's table so it sizes from max(top, left) instead.
        margins = { margins[1], margins[2], margins[1], margins[4] }
    end
    return orig_onSetPageMargins(self, margins)
end
