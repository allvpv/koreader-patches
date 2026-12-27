-- Unit tests for patches/2-dogear-top-left.lua
-- Run with: luajit tests/test_dogear_top_left.lua

local LeftContainer = {}
function LeftContainer:new(o)
    o._type = "LeftContainer"
    return o
end

local freed_count = 0
local ReaderDogear = {}
function ReaderDogear:setupDogear(new_dogear_size)
    if not new_dogear_size then
        new_dogear_size = self.dogear_max_size
    end
    if new_dogear_size ~= self.dogear_size then
        self.dogear_size = new_dogear_size
        if self[1] and self[1].free then
            self[1]:free()
        end
        self.icon = { icon = "dogear.alpha", rotation_angle = 0, width = new_dogear_size, height = new_dogear_size }
        self.vgroup = { kind = "vgroup", self.icon }
        self[1] = {
            _type = "RightContainer",
            dimen = { w = 1236, h = (self.dogear_y_offset or 0) + new_dogear_size },
            self.vgroup,
        }
    end
end

function ReaderDogear:onSetPageMargins(margins)
    if not self.ui.rolling then return end
    local margin_top, margin_right = margins[2], margins[3]
    local margin = math.max(margin_top, margin_right)
    local new_size = math.min(self.dogear_max_size, math.max(self.dogear_min_size, margin))
    self:setupDogear(new_size)
end

package.loaded["ui/widget/container/leftcontainer"] = LeftContainer
package.loaded["apps/reader/modules/readerdogear"] = ReaderDogear

dofile("patches/2-dogear-top-left.lua")

-- 1. Initial setupDogear() moves dogear into LeftContainer (no mirroring) and rotates icon 90°
local dogear = setmetatable({
    dogear_min_size = 31,
    dogear_max_size = 39,
    dogear_y_offset = 10,
    ui = { rolling = true },
}, { __index = ReaderDogear })

dogear:setupDogear()
assert(dogear.dogear_size == 39, "expected default max size 39")
assert(dogear.icon.rotation_angle == 90, "expected rotation_angle = 90")
assert(dogear[1]._type == "LeftContainer", "expected LeftContainer")
assert(dogear[1].allow_mirroring == false, "expected allow_mirroring = false")
assert(dogear[1][1] == dogear.vgroup, "expected vgroup preserved inside LeftContainer")
assert(dogear[1].dimen.w == 1236 and dogear[1].dimen.h == 49, "expected dimen preserved")

-- 2. Calling setupDogear with the same size is a no-op (keeps container instance)
local first_container = dogear[1]
first_container.free = function() freed_count = freed_count + 1 end
dogear:setupDogear(39)
assert(dogear[1] == first_container, "expected container untouched when size unchanged")
assert(freed_count == 0, "expected no free on unchanged size")

-- 3. onSetPageMargins sizes against left margin (margins[1]), not right margin (margins[3]),
--    and does not mutate caller's margins table
local caller_margins = { 35, 20, 80, 20 } -- left=35, top=20, right=80 (should ignore right=80)
dogear:onSetPageMargins(caller_margins)
assert(dogear.dogear_size == 35, "expected dogear sized from left margin (35), got " .. tostring(dogear.dogear_size))
assert(dogear.icon.rotation_angle == 90, "expected rotation_angle = 90 after resize")
assert(dogear[1]._type == "LeftContainer", "expected LeftContainer after resize")
assert(freed_count == 1, "expected previous container freed on resize")
assert(caller_margins[3] == 80, "expected caller margins table not mutated")

-- 4. PDF mode (ui.rolling = false, margins = nil) passes through cleanly without error
local pdf_dogear = setmetatable({
    dogear_min_size = 31,
    dogear_max_size = 39,
    ui = { rolling = false },
}, { __index = ReaderDogear })
pdf_dogear:setupDogear()
pdf_dogear:onSetPageMargins(nil)
assert(pdf_dogear.dogear_size == 39 and pdf_dogear[1]._type == "LeftContainer")

print("test_dogear_top_left: OK")
