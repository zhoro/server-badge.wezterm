-- server-badge.wezterm: shows which server each WezTerm tab is working on.

local wezterm = require("wezterm")

local M = {}

local named_colors = {
    red = "#ff5555", green = "#50fa7b", yellow = "#ffcb6b", orange = "#ffb86c",
    purple = "#c792ea", cyan = "#8be9fd", pink = "#ff92df", blue = "#82aaff",
}

local options = {
    colors = {},                                     -- { { "^acme", "purple" }, { "%-prod", "#ff0000" } }
    group_colors = { "purple", "cyan", "orange", "yellow", "pink", "blue" },
    test_words = { "dev", "test", "stage", "staging" },
    test_color = "green",
    root_color = "red",
    badge = true,                                    -- left status: server name on a solid color
    tabs = true,                                     -- tab titles
    window_title = true,
    server_icon = wezterm.nerdfonts.md_server,
    local_icon = wezterm.nerdfonts.md_laptop,
    text_on_color = "#212121",                       -- text on top of a server color
    local_color = "#7a7a7a",                         -- local badge
    local_tab_color = "#f8f8f2",
    local_active_tab = { fg = "#ff92df", bg = "#44475a" },
    hover_background = "#44475a",
}

-- wezterm.GLOBAL survives config reloads, so open sessions keep their names
local state = wezterm.GLOBAL

-- ------------------------------------------------------------------------------
-- Hosts
-- ------------------------------------------------------------------------------

--- Short host name for comparison: "MacBook.local" -> "macbook" (IP addresses are kept whole).
local function short_host(host)
    return host:match("^[%d.]+$") or host:lower():match("^[^.]+") or host
end

local local_host = short_host(wezterm.hostname())
local ssh_hosts = wezterm.enumerate_ssh_hosts()

-- "10.0.0.5" -> "acme-web", so that "ssh andy@10.0.0.5" shows the server name too
local address_to_server = {}
for name, ssh in pairs(ssh_hosts) do
    local address = ssh.hostname
    if address and address ~= name then
        -- Several names for one address (e.g. different ports behind NAT): don't guess, keep the address
        address_to_server[address] = address_to_server[address] == nil and name
    end
end

local function split_words(text)
    local words = {}
    for word in (text or ""):gmatch("%S+") do
        table.insert(words, word)
    end
    return words
end

--- Extracts the host and user from a command: ssh -p 2222 -l andy 10.0.0.5
local function parse_ssh(args)
    local program = (args[1] or ""):match("[^/\\]*$"):gsub("%.exe$", "")
    if program ~= "ssh" and program ~= "mosh" then return end

    local user
    local i = 2
    while args[i] do
        local arg = args[i]
        if arg:sub(1, 1) ~= "-" then
            if arg:find("^ssh://") then
                arg = arg:gsub("^ssh://", ""):gsub("[:/].*$", "")
            end
            local login, host = arg:match("^(.+)@(.+)$")
            return host or arg, login or user
        end
        -- Options whose value is the next argument (also after flags: -4p 22)
        local option = arg:match("^%-[46AaCfGgKkMNnqsTtVvXxYy]*([BbcDEeFIiJLlmOoPpQRSWw])$")
        if option == "l" then user = args[i + 1] end
        i = i + (option and 2 or 1)
    end
end

-- A server with shell integration reports its own hostname ("vm-0142"). To show the familiar
-- name ("acme-mail") instead, we remember for each pane which ssh command led to that hostname.
-- If the hostname did not change, the connection failed and the previous name stays.
wezterm.on("user-var-changed", function(_, pane, name, value)
    local id = pane:pane_id()
    if name == "WEZTERM_PROG" and value ~= "" then
        state["server_badge_target_" .. id] = parse_ssh(split_words(value))
    elseif name == "WEZTERM_HOST" then
        local target = state["server_badge_target_" .. id]
        if target and value ~= state["server_badge_host_" .. id] and short_host(value) ~= local_host then
            state["server_badge_name_" .. id .. "_" .. value] = target
        end
        state["server_badge_host_" .. id] = value
        state["server_badge_target_" .. id] = nil
    end
end)

-- ------------------------------------------------------------------------------
-- Public API
-- ------------------------------------------------------------------------------

--- Color of a server by its name: your rules, then test servers, then the color of its group.
--- The group is the first part of the name, so acme-web and acme-db always share a color.
function M.color(name)
    local function resolve(color) return named_colors[color] or color end

    for _, rule in ipairs(options.colors) do
        if name:find(rule[1]) then return resolve(rule[2]) end
    end
    for word in name:lower():gmatch("%a+") do
        for _, test_word in ipairs(options.test_words) do
            if word == test_word then return resolve(options.test_color) end
        end
    end
    local group = name:find("^[%d.]+$") and name or name:lower():match("^[^._-]+") or name
    local hash = 0
    for i = 1, #group do
        hash = (hash * 33 + group:byte(i)) % 65521
    end
    return resolve(options.group_colors[hash % #options.group_colors + 1])
end

-- On Windows every process query scans all processes in the system, and detect() runs for each tab
-- on each tab bar update. Asking once a second per pane is enough; titles and user vars stay live.
local processes = {}

--- Name of the foreground process and, for ssh, its arguments.
local function foreground_process(pane)
    local id, now = pane:pane_id(), os.time()
    local cached = processes[id]
    if not cached or cached.time ~= now then
        local name = pane:get_foreground_process_name() -- not available in the multiplexer
        local info = name and name:find("ssh") and pane:get_foreground_process_info()
        cached = { time = now, name = name, args = info and info.argv or {} }
        processes[id] = cached
    end
    return cached.name, cached.args
end

--- Detects the server a pane is working on. Accepts a Pane or the PaneInformation passed to
--- title handlers. Returns { name, label, color, is_root }, or nil for the local machine.
function M.detect(pane)
    if type(pane.pane_id) == "number" then
        pane = wezterm.mux.get_pane(pane.pane_id)
        if not pane then return nil end
    end

    local vars = pane:get_user_vars() or {} -- sent by shell integration (wezterm.sh)
    local title_user, title_host = (pane:get_title() or ""):match("^([%w._-]+)@([%w._-]+):")
    local process, process_args = foreground_process(pane)

    -- 1) a running ssh, 2) an ssh command reported by shell integration, 3) a WezTerm SSH domain
    local host, user = parse_ssh(process_args)
    if not host then
        host, user = parse_ssh(split_words(vars.WEZTERM_PROG))
    end
    host = host
        or state["server_badge_name_" .. pane:pane_id() .. "_" .. (vars.WEZTERM_HOST or "")] -- hop between servers
        or pane:get_domain_name():match("^SSH%u*:(.+)")

    -- 4) process unknown (multiplexer, WSL): the name reported by the shell itself
    if not host and (not process or process:find("wsl")) then
        local at_prompt = vars.WEZTERM_PROG == ""
        local reported = at_prompt and vars.WEZTERM_HOST or title_host or vars.WEZTERM_HOST
        if reported and short_host(reported) ~= local_host then host = reported end
    end
    if not host then return nil end

    local name = address_to_server[host] or host
    user = user or ssh_hosts[name] and ssh_hosts[name].user
    if title_user == "root" or user == "root" then
        return {
            name = name, label = "root@" .. name, is_root = true,
            color = named_colors[options.root_color] or options.root_color,
        }
    end
    return { name = name, label = name, is_root = false, color = M.color(name) }
end

-- ------------------------------------------------------------------------------
-- Tabs, badge and window title
-- ------------------------------------------------------------------------------

local function pane_title(info)
    return (info.title
        :gsub("^[%w._-]+@[%w._-]+:%s*", "") -- "andy@host: ~/src" -> "~/src"
        :gsub("^.*[/\\]([^/\\]+)$", "%1")   -- "C:\\...\\cmd.exe"  -> "cmd.exe"
        :gsub("%.exe$", ""))
end

local function format_tab(tab, _, _, _, hover, max_width)
    local server = M.detect(tab.active_pane)
    local title = tab.tab_title ~= "" and tab.tab_title or pane_title(tab.active_pane)
    if server and not (tab.is_active and options.badge) then
        -- With the badge on, it already names the active tab's server
        title = options.server_icon .. " " .. server.label .. (tab.tab_title ~= "" and " " .. tab.tab_title or "")
    end
    title = wezterm.truncate_right((tab.tab_index + 1) .. " " .. title, max_width - 2)

    local fg, bg = server and server.color or options.local_tab_color, "transparent"
    if tab.is_active and server then
        fg, bg = options.text_on_color, server.color
    elseif tab.is_active then
        fg, bg = options.local_active_tab.fg, options.local_active_tab.bg
    elseif hover then
        bg = options.hover_background
    end
    return {
        { Background = { Color = bg } },
        { Foreground = { Color = fg } },
        { Attribute = { Intensity = tab.is_active and "Bold" or "Normal" } },
        { Text = " " .. title .. " " },
    }
end

local function format_window(tab, pane)
    local server = M.detect(pane)
    return (server and server.label or local_host) .. " — " .. (tab.tab_title ~= "" and tab.tab_title or pane_title(pane))
end

local function update_badge(window, pane)
    local server = M.detect(pane)
    local icon = server and options.server_icon or options.local_icon
    window:set_left_status(wezterm.format({
        { Background = { Color = server and server.color or "transparent" } },
        { Foreground = { Color = server and options.text_on_color or options.local_color } },
        { Attribute = { Intensity = server and "Bold" or "Normal" } },
        { Text = " " .. icon .. " " .. (server and server.label or local_host) .. " " },
        "ResetAttributes",
        { Text = " " },
    }))
end

--- Registers the handlers. `config` is accepted by convention and left unchanged.
function M.apply_to_config(_, user_options)
    for key, value in pairs(user_options or {}) do
        if options[key] == nil then
            wezterm.log_error("server-badge: unknown option '" .. tostring(key) .. "'")
        else
            options[key] = value
        end
    end

    if options.tabs then wezterm.on("format-tab-title", format_tab) end
    if options.window_title then wezterm.on("format-window-title", format_window) end
    if options.badge then wezterm.on("update-status", update_badge) end
end

return M
