-- ABOUTME: Hammerspoon entry point with global hotkeys and background watchers.
-- ABOUTME: Cmd+Shift+Z opens Multica quick-add, Option+Tab switches windows and tabs, a menu bar item tracks standing vs sitting, and hovering a GitHub PR link shows its status.

-- Enables the `hs` command-line tool (e.g. `hs -c 'hs.reload()'`).
require("hs.ipc")

local multicaQuickAdd = require("multica_quick_add")
local tabSwitcher = require("tab_switcher")
local standingDesk = require("standing_desk")
local githubPRHover = require("github_pr_hover")

hs.hotkey.bind({ "cmd", "shift" }, "z", multicaQuickAdd.toggle)
hs.hotkey.bind({ "alt" }, "tab", tabSwitcher.toggle)

standingDesk.start()
githubPRHover.start()
