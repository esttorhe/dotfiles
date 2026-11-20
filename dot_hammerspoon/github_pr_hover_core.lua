-- ABOUTME: Pure logic for the GitHub PR hover card, kept free of hs.* so it runs under plain Lua.
-- ABOUTME: Recognises PR URLs, tallies check outcomes, and builds the card's lines as colored text segments.

local M = {}

local PR_PATTERN = "^(https?://github%.com/([%w%-%._]+)/([%w%-%._]+)/pull/(%d+))"

local CHECK_GROUPS = {
	SUCCESS = "passed",
	FAILURE = "failed",
	ERROR = "failed",
	TIMED_OUT = "failed",
	ACTION_REQUIRED = "failed",
	STARTUP_FAILURE = "failed",
	CANCELLED = "skipped",
	SKIPPED = "skipped",
	NEUTRAL = "skipped",
	STALE = "skipped",
}

local MERGE_STATES = {
	CLEAN = { "Ready to merge", "green" },
	HAS_HOOKS = { "Ready to merge", "green" },
	UNSTABLE = { "Mergeable, some checks failing", "yellow" },
	BLOCKED = { "Blocked", "yellow" },
	BEHIND = { "Behind base branch", "yellow" },
	DIRTY = { "Merge conflicts", "red" },
	DRAFT = { "Draft", "muted" },
	UNKNOWN = { "Merge state pending", "muted" },
}

local REVIEWS = {
	APPROVED = { "Approved", "green" },
	CHANGES_REQUESTED = { "Changes requested", "red" },
	REVIEW_REQUIRED = { "Review required", "yellow" },
}

local function segment(text, color, size, bold)
	return { text = text, color = color, size = size or 13, bold = bold or false }
end

-- Returns the canonical PR URL plus owner, repo and number, or nil when `url` is not a PR.
-- Sub-pages (/files, /commits/…), queries and fragments all map to the same PR.
function M.parsePullURL(url)
	if type(url) ~= "string" then
		return nil
	end
	local prURL, owner, repo, number = url:match(PR_PATTERN)
	if not prURL then
		return nil
	end
	local rest = url:sub(#prURL + 1)
	if rest ~= "" and not rest:match("^[/?#]") then
		return nil
	end
	return prURL, owner, repo, number
end

-- Folds gh's per-outcome counts into passed/failed/running/skipped; unknown outcomes count as running.
function M.checkCounts(checks)
	local counts = { passed = 0, failed = 0, running = 0, skipped = 0 }
	for outcome, n in pairs(checks or {}) do
		local group = CHECK_GROUPS[outcome] or "running"
		counts[group] = counts[group] + n
	end
	return counts
end

-- Entries stay fresh for `ttlSeconds` from when they were stored. That covers in-flight fetches
-- too, so a hover does not start a second one while letting a hung fetch be retried later.
-- Errors are never fresh, so the next hover retries.
function M.isFresh(entry, now, ttlSeconds)
	if not entry or entry.error then
		return false
	end
	return now - entry.at < ttlSeconds
end

local function stateLine(pr)
	local line
	if pr.state == "MERGED" then
		line = { segment("● Merged", "purple", 13, true) }
	elseif pr.state == "CLOSED" then
		line = { segment("● Closed", "red", 13, true) }
	elseif pr.isDraft then
		line = { segment("● Draft", "muted", 13, true) }
	else
		line = { segment("● Open", "green", 13, true) }
		local merge = MERGE_STATES[pr.mergeStateStatus] or { tostring(pr.mergeStateStatus), "muted" }
		table.insert(line, segment("   " .. merge[1], merge[2]))
	end
	return line
end

local function reviewLine(pr)
	local review = REVIEWS[pr.reviewDecision] or { "No review required", "muted" }
	local counts = M.checkCounts(pr.checks)
	local line = {
		segment(review[1], review[2]),
		segment("   Checks ", "muted"),
		segment("✓ " .. counts.passed, "green"),
	}
	if counts.failed > 0 then
		table.insert(line, segment("  ✗ " .. counts.failed, "red"))
	end
	if counts.running > 0 then
		table.insert(line, segment("  … " .. counts.running, "yellow"))
	end
	if counts.skipped > 0 then
		table.insert(line, segment("  – " .. counts.skipped, "muted"))
	end
	return line
end

-- Returns the card as a list of lines, each a list of { text, color, size, bold } segments.
-- `entry` is a cache entry: { loading = true }, { error = "…" } or { pr = <gh pr view result> }.
function M.cardLines(prURL, entry)
	local _, owner, repo, number = M.parsePullURL(prURL)
	local lines = { { segment(owner .. "/" .. repo .. " #" .. number, "muted", 11) } }

	if not entry or entry.loading then
		table.insert(lines, { segment("Loading…", "muted") })
		return lines
	end
	if entry.error then
		table.insert(lines, { segment(entry.error, "red") })
		return lines
	end

	local pr = entry.pr
	table.insert(lines, { segment(pr.title, "fg", 14, true) })
	table.insert(lines, stateLine(pr))
	table.insert(lines, reviewLine(pr))
	return lines
end

return M
