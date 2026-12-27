-- Unit tests for patches/2-pan-threshold.lua
-- Run with: luajit tests/test_pan_threshold.lua

local function makeScreen(dpi)
    return {
        scaleByDPI = function(_, dp)
            return math.floor(dp * dpi / 160 + 0.5)
        end,
    }
end

local screen = makeScreen(300)

local GestureDetector = {}
function GestureDetector:init()
    self.TWO_FINGER_TAP_REGION = self.screen:scaleByDPI(20)
    self.DOUBLE_TAP_DISTANCE = self.screen:scaleByDPI(50)
    self.PAN_THRESHOLD = self.screen:scaleByDPI(35)
end

local gd_instance = setmetatable({ screen = screen }, { __index = GestureDetector })
gd_instance:init()
assert(gd_instance.PAN_THRESHOLD == 66, "sanity: stock 35 dp at 300 DPI should be 66 px")

local Device = {
    screen = screen,
    input = {
        gesture_detector = gd_instance,
    },
}

package.loaded["device"] = Device
package.loaded["device/gesturedetector"] = GestureDetector

dofile("patches/2-pan-threshold.lua")

-- 1. Existing GestureDetector instance gets updated immediately on load
assert(gd_instance.PAN_THRESHOLD == 26, "expected 14 dp at 300 DPI = 26 px, got " .. tostring(gd_instance.PAN_THRESHOLD))

-- 2. Re-running init() (e.g., after Device:setScreenDPI) preserves the patched threshold
--    while keeping other GestureDetector distances intact
gd_instance.screen = makeScreen(160)
gd_instance:init()
assert(gd_instance.PAN_THRESHOLD == 14, "expected 14 dp at 160 DPI = 14 px, got " .. tostring(gd_instance.PAN_THRESHOLD))
assert(gd_instance.DOUBLE_TAP_DISTANCE == 50, "expected other thresholds untouched")

print("test_pan_threshold: OK")
