-- ABOUTME: Rex configuration mirroring the tmux setup (Ctrl-X prefix, vi-style panes).
-- ABOUTME: Keys are prefix sequences like tmux; resize uses an exclusive key mode.

local P = "ctrl+x>"

-- Press the prefix twice to send it to the program (nvim, emacs-style shells)
rex.bind(P .. "ctrl+x", "pane.send_key", { key = "ctrl+x" })

-- Config
rex.bind(P .. "shift+r", "client.config.reload")

-- Tabs (tmux windows)
rex.bind(P .. "t", "client.tab.new")
rex.bind(P .. "n", "client.tab.next")
rex.bind(P .. "p", "client.tab.previous")
rex.bind(P .. "ctrl+l", "client.tab.next")
rex.bind(P .. "ctrl+h", "client.tab.previous")
rex.bind(P .. "shift+q", "client.tab.close")
rex.bind(P .. ",", "client.tab.rename")
for i = 1, 9 do rex.bind(P .. tostring(i), "client.tab.goto", { index = i }) end

-- Panes
rex.bind(P .. "e", "pane.split", { direction = "right" })
rex.bind(P .. "shift+e", "pane.split", { direction = "down" })
rex.bind(P .. "h", "pane.focus", { direction = "left" })
rex.bind(P .. "k", "pane.focus", { direction = "up" })
rex.bind(P .. "l", "pane.focus", { direction = "right" })
rex.bind(P .. "x", "pane.close")
rex.bind(P .. "shift+w", "pane.close")
rex.bind(P .. "z", "pane.zoom")
rex.bind("alt+left", "pane.focus", { direction = "left" })
rex.bind("alt+right", "pane.focus", { direction = "right" })
rex.bind("alt+up", "pane.focus", { direction = "up" })
rex.bind("alt+down", "pane.focus", { direction = "down" })

-- Sessions (sesh picker in tmux)
rex.bind(P .. "j", "session.switch")
rex.bind(P .. "s", "session.switch")

-- Resize mode: prefix + H/J/K/L enters, hjkl resize, Escape leaves
rex.mode("resize", { exclusive = true })
rex.bind(P .. "shift+h", "client.mode.enter", { name = "resize" })
rex.bind("resize/h", "pane.resize", { direction = "left", amount = 5 })
rex.bind("resize/j", "pane.resize", { direction = "down", amount = 5 })
rex.bind("resize/k", "pane.resize", { direction = "up", amount = 5 })
rex.bind("resize/l", "pane.resize", { direction = "right", amount = 5 })
rex.bind("resize/=", "pane.balance")
rex.bind("resize/enter", "client.mode.exit")

-- Session save/restore with rex-resurrect (prefix C-s / C-r, as in tmux-resurrect).
-- launchd also saves every five minutes and restores once after Rex starts.
local home = os.getenv("HOME")

local function resurrect(command)
  local r, err = rex.exec({ home .. "/.local/bin/rex-resurrect", command }, {
    env = { PATH = home .. "/.local/bin:/opt/homebrew/bin:/usr/bin:/bin" },
    timeout = 120,
  })
  if not r then error(err, 0) end
  if r.code ~= 0 then error("rex-resurrect " .. command .. ": " .. r.stderr, 0) end
  rex.log("rex-resurrect " .. command .. ": " .. r.stdout)
  return rex.json.decode(r.stdout)
end

rex.action{
  name = "resurrect_save",
  title = "Save Sessions (rex-resurrect)",
  category = "Sessions",
  run = function() return resurrect("save") end,
}

rex.action{
  name = "resurrect_restore",
  title = "Restore Sessions (rex-resurrect)",
  category = "Sessions",
  run = function() return resurrect("restore") end,
}

rex.bind(P .. "ctrl+s", "resurrect_save")
rex.bind(P .. "ctrl+r", "resurrect_restore")

-- Floating panes (tmux display-popup). Rex calls them floating layers; a layer
-- closes on its own when its program exits.
local SHELL_FLAVOR = "com.superlogical.terminal.shell"
local TERMINAL = "com.superlogical.terminal"
-- Where popups and floated panes sit, as fractions of the window: x, y, width, height.
local POPUP_BOUNDS = { 0.1, 0.1, 0.8, 0.8 }

-- The focused pane's directory, from the file:// URL its shell reports.
local function focused_cwd()
  local result = rex.block.call(TERMINAL, "pwd", {})
  local url = result and result.pwd or ""
  local path = url:gsub("^file://[^/]*", "")
  return (path:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
end

-- A popup is a floating layer over the active tab, starting in the focused
-- pane's directory. Quitting the program closes the layer.
local function popup(command)
  local options = { cwd = focused_cwd() }
  if command then options.command = command end
  local _, err = rex.session.new_layer{
    bounds = POPUP_BOUNDS,
    focus = true,
    layout = rex.layout.block{ flavor = SHELL_FLAVOR, options = options },
  }
  if err ~= nil then error(err, 0) end
end

rex.action{
  name = "popup_lazygit",
  title = "Lazygit (floating)",
  category = "Panes",
  run = function() popup({ "lazygit" }) end,
}

rex.action{
  name = "popup_shell",
  title = "Scratch Shell (floating)",
  category = "Panes",
  run = function() popup(nil) end,
}

-- Float the focused pane, or put a floating one back into the tiled layout,
-- beside the last tiled pane.
rex.action{
  name = "toggle_float",
  title = "Float or Dock Pane",
  category = "Panes",
  run = function(ctx)
    local view, err = rex.session.view{}
    if err ~= nil then error(err, 0) end
    for _, window in ipairs(view.windows) do
      local tiled, home
      for _, layer in ipairs(window.layers) do
        if layer.kind == "tiled" then tiled = layer end
        for _, block in ipairs(layer.blocks) do
          if block.block_id == ctx.block_id then home = layer end
        end
      end
      if home and home.kind == "tiled" then
        -- Floating a tab's only pane leaves it without a tiled layout, which Rex
        -- can't draw or dock back into.
        if #home.blocks < 2 then error("can't float the only pane in this tab", 0) end
        local _, e = rex.session.float_block{ block_id = ctx.block_id, bounds = POPUP_BOUNDS }
        if e ~= nil then error(e, 0) end
        return
      elseif home then
        if not tiled or #tiled.blocks == 0 then error("no tiled pane to dock beside", 0) end
        local _, e = rex.session.move_block{
          block_id = ctx.block_id,
          anchor_block_id = tiled.blocks[#tiled.blocks].block_id,
          direction = "horizontal",
          side = "after",
        }
        if e ~= nil then error(e, 0) end
        return
      end
    end
    error("the focused pane isn't in this session", 0)
  end,
}

-- Bring back the most recently minimized floating pane in the focused pane's tab.
-- Rex lists a window's floating layers back to front, so the last one is newest.
rex.action{
  name = "restore_floating",
  title = "Restore Minimized Floating Pane",
  category = "Panes",
  run = function(ctx)
    local view, err = rex.session.view{}
    if err ~= nil then error(err, 0) end
    for _, window in ipairs(view.windows) do
      local here, minimized = false, nil
      for _, layer in ipairs(window.layers) do
        for _, block in ipairs(layer.blocks) do
          if block.block_id == ctx.block_id then here = true end
        end
        if layer.kind == "floating" and layer.state == "minimized" then minimized = layer end
      end
      if here then
        if not minimized then error("no minimized floating pane in this tab", 0) end
        local _, e = rex.session.set_layer_state{
          layer_id = minimized.layer_id,
          state = "normal",
          focus = true,
        }
        if e ~= nil then error(e, 0) end
        return
      end
    end
    error("the focused pane isn't in this session", 0)
  end,
}

-- The focused pane's branch or worktree against the repo's default branch, in diffnav:
-- everything since the branch left it, uncommitted changes included. The default
-- branch is origin/HEAD when the clone knows it, else main. diffnav comes from mise,
-- and this non-interactive shell never activates mise, so its shims go on PATH here.
local DIFF_TO_MAIN = [[
PATH="$HOME/.local/share/mise/shims:$PATH"
git rev-parse --git-dir >/dev/null 2>&1 || { echo "Not a git repository: $PWD"; read -r _; exit 1; }
base=$(git symbolic-ref -q --short refs/remotes/origin/HEAD) || base=main
fork=$(git merge-base "$base" HEAD) || { echo "No common history with $base"; read -r _; exit 1; }
if git diff --quiet "$fork"; then echo "No changes against $base"; read -r _; exit 0; fi
git diff "$fork" | diffnav
]]

rex.action{
  name = "popup_diff_main",
  title = "Diff Against Main (floating)",
  category = "Panes",
  keywords = "diff diffnav branch worktree main review",
  run = function() popup({ "/bin/sh", "-c", DIFF_TO_MAIN }) end,
}

rex.bind(P .. "g", "popup_lazygit")
rex.bind(P .. "d", "popup_diff_main")
rex.bind(P .. "f", "popup_shell")
rex.bind(P .. "shift+f", "toggle_float")
rex.bind(P .. "m", "pane.minimize_floating")
rex.bind(P .. "shift+m", "restore_floating")

-- rex-fzf-url (installed by chezmoi from .chezmoiexternal.toml): fuzzy-pick a URL
-- from the focused pane's scrollback in a floating fzf pane. Enter opens it,
-- Ctrl-Y copies it, Tab selects several. Needs fzf on the login shell's PATH.
-- The popup runs on the session's host, which can be a remote machine with another
-- home directory, so pane_dir names the plugin's folder from that host's home.
dofile(home .. "/.config/rex/plugins/rex-fzf-url/init.lua").setup{ pane_dir = "~/.config/rex/plugins/rex-fzf-url" }
rex.bind(P .. "o", "fzf_url")

-- Hints, like kitty's hints kitten: ~/.config/rex/hints.py
-- labels the URLs, paths, hashes and IPs on the focused pane's screen in a floating
-- pane laid over it. A lowercase label copies the text and opens a URL, an
-- uppercase one types it into the pane, and Tab cycles smart, line and word matches.
-- The bounds of the pane the action starts from, as fractions of its window: a
-- tiled pane's rect, or its floating layer's bounds.
local function pane_bounds(view, block_id)
  local function find(node)
    if type(node) ~= "table" then return nil end
    if node.block_id == block_id and node.rect then return node.rect end
    for _, child in pairs(node) do
      local rect = find(child)
      if rect then return rect end
    end
    return nil
  end
  for _, window in ipairs(view.windows or {}) do
    for _, layer in ipairs(window.layers or {}) do
      local rect = find(layer.layout)
      if rect then
        if layer.kind == "floating" then return window.window_id, layer.bounds end
        return window.window_id, rect
      end
    end
  end
  return nil
end

rex.action{
  name = "hints",
  title = "Hints: Pick Text on Screen",
  category = "Panes",
  keywords = "hints kitty url path hash ip copy open insert",
  run = function(ctx)
    if ctx.block_id == nil then error("no focused pane", 0) end
    local view, err = rex.session.view{}
    if err ~= nil then error(err, 0) end
    local window_id, bounds = pane_bounds(view, ctx.block_id)
    if not window_id then error("the focused pane isn't in this session", 0) end
    local _, e = rex.session.new_layer{
      window_id = window_id,
      bounds = bounds,
      focus = true,
      layout = rex.layout.block{
        flavor = SHELL_FLAVOR,
        -- The pane runs on the session's host, which can be a remote machine with another
        -- home directory, so the script path is resolved there from its own $HOME.
        options = { command = {
          "/bin/sh", "-c", 'exec /usr/bin/python3 "$HOME/.config/rex/hints.py" "$@"', "hints",
          ctx.session_id, ctx.block_id,
        } },
      },
    }
    if e ~= nil then error(e, 0) end
  end,
}

rex.bind(P .. "tab", "hints")

-- rex-worktrunk (installed by chezmoi from .chezmoiexternal.toml): fzf pickers to
-- switch to, create or remove a git worktree of the focused pane's repo, with a
-- Rex session per worktree. Needs wt, fzf and jq, and Remote Control turned on.
-- The picker pane runs on the session's host, which can be a remote machine with another
-- home directory, so the script is found on PATH there as ~/.local/bin/rex-worktrunk.
dofile(home .. "/.config/rex/plugins/rex-worktrunk/init.lua").setup{ base = "@", script = "rex-worktrunk" }
rex.bind(P .. "w", "worktree")
rex.bind(P .. "shift+d", "worktree_remove")
