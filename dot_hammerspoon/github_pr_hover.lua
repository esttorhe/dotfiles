-- ABOUTME: Shows a card with a GitHub PR's status (merged/open/closed, merge state, review, checks) while hovering its link.
-- ABOUTME: Works in the apps listed in APPS (Slack, Multica) by reading the link under the cursor through the accessibility API.

-- Slack and Multica are Electron, so their accessibility trees stay empty until
-- AXManualAccessibility is set; with it set, each link is an AXLink carrying AXURL.
-- Chromium browsers are left out on purpose: building their full accessibility tree
-- makes page loads very slow. Rex is left out because its terminal text exposes no links.
-- The mouse watcher only runs while one of APPS is frontmost, and the link lookup
-- waits until the cursor rests.

local core = require("github_pr_hover_core")
local taskOutput = require("task_output")

local M = {}

local GH_BIN = "/opt/homebrew/bin/gh"
local APPS = {
	["com.tinyspeck.slackmacgap"] = true,
	["ai.multica.desktop"] = true,
}
local DWELL_SECONDS = 0.3
local RETRY_SECONDS = 0.05
local CACHE_SECONDS = 60
local CARD_WIDTH = 420
local PADDING = 12
local GAP = 6
local LINE_SPACING = 4

-- statusCheckRollup mixes CheckRuns (status + conclusion, "" while running) and
-- StatusContexts (state), so the jq folds both into one count per outcome.
local GH_JQ = [[{title, state, isDraft, mergeStateStatus, reviewDecision, checks: ([.statusCheckRollup[]
  | if (.conclusion // "") != "" then .conclusion else (.state // .status) end]
  | group_by(.) | map({key: .[0], value: length}) | from_entries)}]]

local COLORS = {
	bg = { hex = "#1d1d20" },
	border = { hex = "#3a3a3e" },
	fg = { hex = "#f5f5f7" },
	muted = { hex = "#98989d" },
	green = { hex = "#3fb950" },
	yellow = { hex = "#d29922" },
	red = { hex = "#f85149" },
	purple = { hex = "#a371f7" },
}

local cache = {}
-- The PR the card belongs to, and the link frame that keeps it open.
local current = nil
local watchedApp = nil

-- hs.axuielement passes NSURL values as a table with a `url` field.
local function urlString(value)
	if type(value) == "table" then
		return value.url
	end
	if type(value) == "string" then
		return value
	end
end

local function inside(point, rect)
	return rect ~= nil
		and point.x >= rect.x
		and point.x <= rect.x + rect.w
		and point.y >= rect.y
		and point.y <= rect.y + rect.h
end

local function enableAccessibility(app)
	local element = app and hs.axuielement.applicationElement(app)
	if element then
		element:setAttributeValue("AXManualAccessibility", true)
	end
end

-- The hit test returns the link's text node; the AXLink is a few parents up.
local function pullLinkAt(point)
	local element = watchedApp and hs.axuielement.systemElementAtPosition(point)
	if not element or element:pid() ~= watchedApp:pid() then
		return nil
	end

	for _ = 1, 4 do
		if not element then
			return nil
		end
		if element:attributeValue("AXRole") == "AXLink" then
			local prURL = core.parsePullURL(urlString(element:attributeValue("AXURL")))
			if not prURL then
				return nil
			end
			local position, size = element:attributeValue("AXPosition"), element:attributeValue("AXSize")
			return prURL, position and size and { x = position.x, y = position.y, w = size.w, h = size.h }
		end
		element = element:attributeValue("AXParent")
	end
end

-- Lines do not wrap: a long title is cut with "…".
local function styled(segment)
	local font = segment.bold and hs.styledtext.defaultFonts.boldSystem or hs.styledtext.defaultFonts.system
	return hs.styledtext.new(segment.text, {
		font = { name = font.name, size = segment.size },
		color = COLORS[segment.color] or COLORS.fg,
		paragraphStyle = { lineBreak = "truncateTail", paragraphSpacing = LINE_SPACING },
	})
end

local function styledLine(line)
	local text = styled(line[1])
	for i = 2, #line do
		text = text .. styled(line[i])
	end
	return text
end

local function hide()
	current = nil
	if M.card then
		M.card:hide()
	end
end

local function render()
	if not current then
		return
	end
	local lines = core.cardLines(current.url, cache[current.url])
	local text, h = nil, 2 * PADDING + LINE_SPACING * (#lines - 1)
	for i, line in ipairs(lines) do
		local styledText = styledLine(line)
		text = i == 1 and styledText or (text .. styled({ text = "\n", size = 13 }) .. styledText)
		h = h + math.ceil(hs.drawing.getTextDrawingSize(styledText).h)
	end
	local w = CARD_WIDTH

	-- Below the link (Slack's own popover sits above it), or above when there is no room.
	local link = current.frame
	local screen = hs.mouse.getCurrentScreen():frame()
	local x = math.max(screen.x, math.min(link.x, screen.x + screen.w - w))
	local y = link.y + link.h + GAP
	if y + h > screen.y + screen.h then
		y = link.y - h - GAP
	end

	M.card:frame({ x = x, y = y, w = w, h = h })
	M.card[2].text = text
	M.card[2].frame = { x = PADDING, y = PADDING, w = w - 2 * PADDING, h = h - 2 * PADDING }
	M.card:show()
end

local function fetch(prURL)
	if core.isFresh(cache[prURL], os.time(), CACHE_SECONDS) then
		return
	end
	cache[prURL] = { loading = true, at = os.time() }

	local args = { "pr", "view", prURL, "--json", "title,state,isDraft,mergeStateStatus,reviewDecision,statusCheckRollup", "--jq", GH_JQ }
	taskOutput.run(GH_BIN, args, function(exitCode, stdout, stderr)
		local ok, pr = pcall(hs.json.decode, stdout)
		if exitCode == 0 and ok and type(pr) == "table" then
			cache[prURL] = { pr = pr, at = os.time() }
		else
			local message = (stderr or ""):gsub("^%s+", ""):gsub("%s+$", "")
			cache[prURL] = { error = message ~= "" and message or "gh pr view failed", at = os.time() }
		end
		if current and current.url == prURL then
			render()
		end
	end)
end

-- Chromium answers an accessibility hit test from its cache and refreshes the cache in
-- the background, so the first lookup at a new point often returns only a container.
local function check(retried)
	local point = hs.mouse.absolutePosition()
	if current and (inside(point, current.frame) or inside(point, M.card:frame())) then
		return
	end

	local prURL, frame = pullLinkAt(point)
	if not prURL or not frame then
		hide()
		if not retried then
			M.retry = hs.timer.doAfter(RETRY_SECONDS, function()
				check(true)
			end)
		end
		return
	end
	current = { url = prURL, frame = frame }
	fetch(prURL)
	render()
end

-- Runs on every mouse event while a watched app is frontmost, so it only compares
-- rectangles and restarts the dwell timer; the accessibility lookup happens in check().
local function onMouse(event)
	local point = hs.mouse.absolutePosition()
	if event:getType() == hs.eventtap.event.types.scrollWheel then
		hide()
	elseif current and not inside(point, current.frame) and not inside(point, M.card:frame()) then
		hide()
	end
	if M.retry then
		M.retry:stop()
	end
	M.dwell:start()
	return false
end

local function watch(app)
	watchedApp = app
	if app then
		enableAccessibility(app)
		M.tap:start()
	else
		M.tap:stop()
		M.dwell:stop()
		if M.retry then
			M.retry:stop()
		end
		hide()
	end
end

local function buildCard()
	M.card = hs.canvas
		.new({ x = 0, y = 0, w = CARD_WIDTH, h = 100 })
		:level(hs.canvas.windowLevels.popUpMenu)
		:behavior({ "canJoinAllSpaces", "transient" })
		:clickActivating(false)
		:mouseCallback(function(_, message)
			if message == "mouseUp" and current then
				hs.urlevent.openURL(current.url)
				hide()
			end
		end)
	M.card:appendElements({
		type = "rectangle",
		action = "strokeAndFill",
		fillColor = COLORS.bg,
		strokeColor = COLORS.border,
		strokeWidth = 1,
		roundedRectRadii = { xRadius = 10, yRadius = 10 },
		trackMouseUp = true,
	}, {
		type = "text",
		text = "",
	})
end

function M.start()
	buildCard()
	M.dwell = hs.timer.delayed.new(DWELL_SECONDS, function()
		check(false)
	end)
	M.tap = hs.eventtap.new({ hs.eventtap.event.types.mouseMoved, hs.eventtap.event.types.scrollWheel }, onMouse)
	M.watcher = hs.application.watcher.new(function(_, event, app)
		if event == hs.application.watcher.activated then
			watch(app and APPS[app:bundleID()] and app or nil)
		elseif event == hs.application.watcher.terminated and watchedApp and app and app:pid() == watchedApp:pid() then
			watch(nil)
		end
	end)
	M.watcher:start()

	local front = hs.application.frontmostApplication()
	if front and APPS[front:bundleID()] then
		watch(front)
	end
end

return M
