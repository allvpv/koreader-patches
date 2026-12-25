-- Unit tests for patches/2-screensaver-progress-bar.lua

local mock_screensaver = { screensaver_type = "cover", ui = nil }
local mock_lastfile = nil
local mock_book_info = {}
local last_init_widget = nil

_G.G_reader_settings = {
    readSetting = function(_, k)
        if k == "lastfile" then return mock_lastfile end
    end,
}

package.loaded["ffi/blitbuffer"] = {
    COLOR_BLACK = 0x00,
    COLOR_GRAY_9 = 0x99,
    COLOR_GRAY_D = 0xDD,
    COLOR_WHITE = 0xFF,
}
package.loaded["device"] = {
    screen = {
        getWidth = function() return 1236 end,
        getHeight = function() return 1648 end,
        scaleBySize = function(_, n) return n * 2 end, -- 300 DPI PW5 -> 6px
    },
}
package.loaded["ui/geometry"] = { new = function(_, o) return o end }
package.loaded["ui/widget/linewidget"] = { new = function(_, o) o._kind = "line"; return o end }
package.loaded["ui/widget/progresswidget"] = { new = function(_, o) o._kind = "progress"; return o end }
package.loaded["ui/widget/verticalgroup"] = { new = function(_, o) o._kind = "vgroup"; return o end }
package.loaded["ui/widget/booklist"] = {
    hasBookBeenOpened = function(f) return mock_book_info[f] ~= nil end,
    getBookInfo = function(f) return mock_book_info[f] end,
}
package.loaded["ui/screensaver"] = mock_screensaver

local ScreenSaverWidget = {}
function ScreenSaverWidget:init()
    last_init_widget = self.widget
end
package.loaded["ui/widget/screensaverwidget"] = ScreenSaverWidget

assert(loadfile("patches/2-screensaver-progress-bar.lua"))()

-- 1. Open book cover shrinks to 1641, adds 1px line + 6px bar (total 1648)
mock_screensaver.screensaver_type = "cover"
mock_screensaver.ui = { document = {}, view = { footer = { percent_finished = 0.42 } } }
local cover = { width = 1236, height = 1648, image = "cover_bb" }
local sw = setmetatable({ widget = cover }, { __index = ScreenSaverWidget })
sw:init()
assert(last_init_widget._kind == "vgroup" and cover.height == 1641)
assert(last_init_widget[2]._kind == "line" and last_init_widget[2].dimen.w == 1236 and last_init_widget[2].dimen.h == 1)
assert(last_init_widget[3]._kind == "progress" and last_init_widget[3].width == 1236 and last_init_widget[3].height == 6)
assert(last_init_widget[3].percentage == 0.42 and last_init_widget[3].bgcolor == 0x00 and last_init_widget[3].fillcolor == 0xDD)

-- 2. Sleeping from FileManager falls back to lastfile BookList info
mock_screensaver.ui = { document = nil }
mock_lastfile = "/books/tolstoy.epub"
mock_book_info[mock_lastfile] = { percent_finished = 0.75 }
cover = { width = 1236, height = 1648, image = "cover_bb" }
sw = setmetatable({ widget = cover }, { __index = ScreenSaverWidget })
sw:init()
assert(last_init_widget._kind == "vgroup" and cover.height == 1641 and last_init_widget[3].percentage == 0.75)

-- 3. Cover wrapped in OverlapGroup shrinks both outer dimen and inner cover
local inner_cover = { width = 1236, height = 1648 }
local overlap = { dimen = { w = 1236, h = 1648 }, inner_cover, { _kind = "msg" } }
sw = setmetatable({ widget = overlap }, { __index = ScreenSaverWidget })
sw:init()
assert(last_init_widget._kind == "vgroup" and overlap.dimen.h == 1641 and inner_cover.height == 1641)

-- 4. Non-cover screensaver untouched
mock_screensaver.screensaver_type = "random_image"
cover = { width = 1236, height = 1648 }
sw = setmetatable({ widget = cover }, { __index = ScreenSaverWidget })
sw:init()
assert(last_init_widget == cover and cover.height == 1648)

-- 5. Missing percent untouched
mock_screensaver.screensaver_type = "cover"
mock_screensaver.ui = { document = nil }
mock_lastfile = nil
cover = { width = 1236, height = 1648 }
sw = setmetatable({ widget = cover }, { __index = ScreenSaverWidget })
sw:init()
assert(last_init_widget == cover and cover.height == 1648)

-- 6. Clamping out-of-range percentage
mock_screensaver.ui = { document = {}, view = { footer = { percent_finished = 1.2 } } }
cover = { width = 1236, height = 1648 }
sw = setmetatable({ widget = cover }, { __index = ScreenSaverWidget })
sw:init()
assert(last_init_widget[3].percentage == 1)

print("test_screensaver_progress_bar: OK")
