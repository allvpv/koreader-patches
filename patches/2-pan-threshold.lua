--[[--
Lower KOReader's drag detection threshold (`PAN_THRESHOLD`) from 35 dp (~5.5 mm)
to 8 dp (~1.3 mm, matching Android's `touchSlop`) so slow edge drags (e.g.
LiveLight) register cleanly before a short hold interval (200 ms) triggers text
selection.

Install: copy into `koreader/patches/2-pan-threshold.lua` and restart KOReader.
--]]--

local Device = require("device")
local GestureDetector = require("device/gesturedetector")

local PAN_THRESHOLD_DP = 8 -- ~1.3 mm (KOReader default: 35 dp / ~5.5 mm; Android: 8 dp)

local orig_init = GestureDetector.init

function GestureDetector:init()
    orig_init(self)
    self.PAN_THRESHOLD = self.screen:scaleByDPI(PAN_THRESHOLD_DP)
end

if Device.input and Device.input.gesture_detector then
    Device.input.gesture_detector.PAN_THRESHOLD = Device.screen:scaleByDPI(PAN_THRESHOLD_DP)
end
