-- ABOUTME: Plain-Lua tests for github_pr_hover_core; run with `luajit github_pr_hover_core_test.lua` from this directory.
-- ABOUTME: Covers PR URL recognition, check outcome tallies, and the card lines built for each PR state.

package.path = "./?.lua;" .. package.path
local core = require("github_pr_hover_core")

local failures, passed = 0, 0

local function test(name, fn)
	local ok, err = pcall(fn)
	if ok then
		passed = passed + 1
	else
		failures = failures + 1
		print("FAIL " .. name .. "\n  " .. tostring(err))
	end
end

local function eq(actual, expected, label)
	if actual ~= expected then
		error(string.format("%s: expected %s, got %s", label or "value", tostring(expected), tostring(actual)), 2)
	end
end

-- Joins a line's segments as "text[color]" so assertions read like the rendered card.
local function render(line)
	local out = {}
	for i, segment in ipairs(line) do
		out[i] = segment.text .. "[" .. segment.color .. "]"
	end
	return table.concat(out)
end

local prURL = "https://github.com/acme/widgets/pull/4369"

test("parsePullURL recognises a plain PR URL", function()
	local url, owner, repo, number = core.parsePullURL(prURL)
	eq(url, prURL, "url")
	eq(owner, "acme", "owner")
	eq(repo, "widgets", "repo")
	eq(number, "4369", "number")
end)

test("parsePullURL strips PR sub-pages, queries and fragments", function()
	eq(core.parsePullURL(prURL .. "/files"), prURL, "files tab")
	eq(core.parsePullURL(prURL .. "/commits/abc123"), prURL, "commit")
	eq(core.parsePullURL(prURL .. "?w=1"), prURL, "query")
	eq(core.parsePullURL(prURL .. "#issuecomment-1"), prURL, "fragment")
end)

test("parsePullURL accepts http and dotted repo names", function()
	eq(core.parsePullURL("http://github.com/a.b/c_d.e/pull/7"), "http://github.com/a.b/c_d.e/pull/7", "dotted")
end)

test("parsePullURL rejects non-PR GitHub URLs and other hosts", function()
	eq(core.parsePullURL("https://github.com/acme/widgets"), nil, "repo root")
	eq(core.parsePullURL("https://github.com/acme/widgets/issues/12"), nil, "issue")
	eq(core.parsePullURL("https://github.com/acme/widgets/pulls"), nil, "pull list")
	eq(core.parsePullURL("https://gitlab.com/a/b/pull/1"), nil, "other host")
	eq(core.parsePullURL("https://github.com.evil.com/a/b/pull/1"), nil, "lookalike host")
	eq(core.parsePullURL(nil), nil, "nil")
end)

test("checkCounts groups outcomes and treats unknown ones as running", function()
	local counts = core.checkCounts({ SUCCESS = 97, CANCELLED = 2, NEUTRAL = 1, SKIPPED = 7, IN_PROGRESS = 1, FAILURE = 3, QUEUED = 2 })
	eq(counts.passed, 97, "passed")
	eq(counts.failed, 3, "failed")
	eq(counts.skipped, 10, "skipped")
	eq(counts.running, 3, "running")
end)

test("checkCounts handles a PR without checks", function()
	local counts = core.checkCounts(nil)
	eq(counts.passed + counts.failed + counts.running + counts.skipped, 0, "total")
end)

test("cardLines shows a loading line before the fetch finishes", function()
	local lines = core.cardLines(prURL, { loading = true })
	eq(#lines, 2, "line count")
	eq(render(lines[1]), "acme/widgets #4369[muted]", "header")
	eq(render(lines[2]), "Loading…[muted]", "loading")
end)

test("cardLines shows the gh error in red", function()
	local lines = core.cardLines(prURL, { error = "GraphQL: Could not resolve" })
	eq(render(lines[2]), "GraphQL: Could not resolve[red]", "error")
end)

test("cardLines for a merged PR hides the merge state", function()
	local lines = core.cardLines(prURL, {
		pr = {
			title = "feat: export metrics",
			state = "MERGED",
			isDraft = false,
			mergeStateStatus = "UNKNOWN",
			reviewDecision = "APPROVED",
			checks = { SUCCESS = 88, SKIPPED = 7, NEUTRAL = 1 },
		},
	})
	eq(#lines, 4, "line count")
	eq(render(lines[2]), "feat: export metrics[fg]", "title")
	eq(lines[2][1].bold, true, "title bold")
	eq(render(lines[3]), "● Merged[purple]", "state")
	eq(render(lines[4]), "Approved[green]   Checks [muted]✓ 88[green]  – 8[muted]", "review and checks")
end)

test("cardLines for an open PR shows merge state and running checks", function()
	local lines = core.cardLines(prURL, {
		pr = {
			title = "fix: thing",
			state = "OPEN",
			isDraft = false,
			mergeStateStatus = "UNSTABLE",
			reviewDecision = "",
			checks = { SUCCESS = 97, CANCELLED = 2, IN_PROGRESS = 1, FAILURE = 1 },
		},
	})
	eq(render(lines[3]), "● Open[green]   Mergeable, some checks failing[yellow]", "state")
	eq(render(lines[4]), "No review required[muted]   Checks [muted]✓ 97[green]  ✗ 1[red]  … 1[yellow]  – 2[muted]", "review and checks")
end)

test("cardLines for drafts and closed PRs", function()
	local draft = core.cardLines(prURL, { pr = { title = "t", state = "OPEN", isDraft = true, mergeStateStatus = "DRAFT", reviewDecision = "REVIEW_REQUIRED" } })
	eq(render(draft[3]), "● Draft[muted]", "draft")
	eq(render(draft[4]), "Review required[yellow]   Checks [muted]✓ 0[green]", "draft review")
	local closed = core.cardLines(prURL, { pr = { title = "t", state = "CLOSED", isDraft = false, mergeStateStatus = "DIRTY", reviewDecision = "CHANGES_REQUESTED" } })
	eq(render(closed[3]), "● Closed[red]", "closed")
	eq(render(closed[4]), "Changes requested[red]   Checks [muted]✓ 0[green]", "closed review")
end)

test("cardLines falls back to the raw merge state when it is unknown to the card", function()
	local lines = core.cardLines(prURL, { pr = { title = "t", state = "OPEN", isDraft = false, mergeStateStatus = "SOMETHING_NEW" } })
	eq(render(lines[3]), "● Open[green]   SOMETHING_NEW[muted]", "state")
end)

test("isFresh keeps successful and in-flight entries for the cache window and never keeps errors", function()
	eq(core.isFresh({ pr = {}, at = 100 }, 150, 60), true, "fresh")
	eq(core.isFresh({ pr = {}, at = 100 }, 161, 60), false, "stale")
	eq(core.isFresh({ loading = true, at = 100 }, 150, 60), true, "loading")
	eq(core.isFresh({ loading = true, at = 100 }, 161, 60), false, "stuck loading")
	eq(core.isFresh({ error = "x", at = 100 }, 101, 60), false, "error")
	eq(core.isFresh(nil, 100, 60), false, "missing")
end)

print(string.format("%d passed, %d failed", passed, failures))
os.exit(failures == 0 and 0 or 1)
