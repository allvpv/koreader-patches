--[[--
Lower KOReader's drag detection threshold (`PAN_THRESHOLD`) from 35 dp (~5.5 mm)
to 14 dp (~2.2 mm) — closer to iOS (~10 dp) / Android (8 dp) touch slop — so
slow edge drags (e.g. LiveLight) register before a short hold interval (200 ms)
triggers text selection.

Install: copy into `koreader/patches/2-pan-threshold.lua` and restart KOReader.
--]]--

local Device = require("device")
local GestureDetector = require("device/gesturedetector")

local PAN_THRESHOLD_DP = 14 -- ~2.2 mm (KOReader default: 35 dp / ~5.5 mm)

local orig_init = GestureDetector.init

function GestureDetector:init()
    orig_init(self)
    self.PAN_THRESHOLD = self.screen:scaleByDPI(PAN_THRESHOLD_DP)
end

if Device.input and Device.input.gesture_detector then
    Device.input.gesture_detector.PAN_THRESHOLD = Device.screen:scaleByDPI(PAN_THRESHOLD_DP)
end
