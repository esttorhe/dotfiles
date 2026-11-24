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

rex.bind(P .. "g", "popup_lazygit")
rex.bind(P .. "f", "popup_shell")
rex.bind(P .. "shift+f", "toggle_float")
rex.bind(P .. "m", "pane.minimize_floating")
rex.bind(P .. "shift+m", "restore_floating")

-- rex-fzf-url (installed by chezmoi from .chezmoiexternal.toml): fuzzy-pick a URL
-- from the focused pane's scrollback in a floating fzf pane. Enter opens it,
-- Ctrl-Y copies it, Tab selects several. Needs fzf on the login shell's PATH.
dofile(home .. "/.config/rex/plugins/rex-fzf-url/init.lua").setup{}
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
rex.bind(P .. "d", "worktree_remove")

-- Agent plan pane, opened by ~/.local/bin/agent-plan once per Rex tab; it shows the plan of every
-- Claude session in the tab, including workers in its floating panes. alt+cmd+p brings the active
-- tab's pane to the front, or minimizes it when it is already in front.
-- Based on Noah Skelton's agent-plan installer.
local agent_plan_columns = 52

-- Floating panes are sized as fractions of the window, so the width is recomputed each time
-- the pane is shown. The column count comes from a tiled pane: a floating pane no app has
-- drawn yet reports the default 80 columns.
local function agent_plan_window_columns(window)
  local function leaf(node)
    if type(node) ~= "table" then
      return nil
    end
    if node.block_id and node.rect then
      return node
    end
    for _, child in pairs(node) do
      local found = leaf(child)
      if found then
        return found
      end
    end
    return nil
  end
  for _, layer in ipairs(window.layers or {}) do
    if layer.kind == "tiled" then
      local node = leaf(layer.layout)
      if node and node.rect[3] > 0 then
        local size = rex.block.call("com.superlogical.terminal", "size", { block_id = node.block_id })
        if size and size.owner and size.columns then
          return size.columns / node.rect[3]
        end
      end
    end
  end
  return nil
end

rex.action{
  name = "toggle_agent_plan",
  title = "Toggle Agent Plan Pane",
  keywords = "plan notes checklist floating",
  run = function(ctx)
    local view, err = rex.session.view{}
    if err ~= nil then
      error(err, 0)
    end
    local window, target
    for _, w in ipairs(view.windows or {}) do
      if w.window_id == view.active_window_id then
        window = w
      end
    end
    if not window then
      error("no active window", 0)
    end
    for _, layer in ipairs(window.layers or {}) do
      for _, block in ipairs(layer.blocks or {}) do
        if layer.kind == "floating" and block.label == "plan  ⌥⌘P" then
          target = layer
        end
      end
    end
    if not target then
      error("no plan pane in this tab yet: send a prompt to a Claude session here", 0)
    end

    local width = 0.40
    local columns = agent_plan_window_columns(window)
    if columns then
      width = math.min(agent_plan_columns / columns, 0.96)
    end
    local bounds = { 0.98 - width, 0.04, width, 0.92 }
    local top
    for _, layer in ipairs(window.layers or {}) do
      if layer.kind == "floating" and layer.state ~= "minimized" then
        top = layer.layer_id
      end
    end
    if target.state ~= "minimized" and target.layer_id == top then
      rex.session.set_layer_state{ layer_id = target.layer_id, state = "minimized" }
      return
    end
    rex.session.resize_layer{ layer_id = target.layer_id, bounds = { bounds[1], target.bounds[2], bounds[3], target.bounds[4] } }
    rex.session.set_layer_state{ layer_id = target.layer_id, state = "normal", focus = true }
  end,
}

rex.bind("alt+cmd+p", "toggle_agent_plan")
