-- server-badge.wezterm: shows which server each WezTerm tab is working on.

local wezterm = require("wezterm")
local act = wezterm.action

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
    tunnels = true,                                  -- mark ssh tunnels: ports in the badge, an icon in tabs
    server_icon = wezterm.nerdfonts.md_server,
    local_icon = wezterm.nerdfonts.md_laptop,
    tunnel_icon = wezterm.nerdfonts.md_swap_horizontal,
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

--- Listening port of a tunnel: 8080:web:80, 127.0.0.1:8080:web:80, [::1]:8080:web:80, 1080.
--- Returns nil for Unix sockets.
local function tunnel_port(spec)
    spec = spec:gsub("%b[]", "*") -- an IPv6 address has colons of its own
    return spec:match("^(%d+)$") or spec:match("^(%d+):")
        or spec:match("^[^:]*:(%d+)$") or spec:match("^[^:]*:(%d+):")
end

--- Parses a command: ssh -p 2222 -l andy 10.0.0.5
--- Returns the host, the user (if given) and details for opening the same session again:
---   program   "ssh" or "mosh"
---   port      the value of -p
---   plain     true if the command sets nothing except the host, user and port
---   command   the command without tunnels (their ports are taken) and without the remote command
---   tunnels   { { type = "L", port = "8080" } }; types as in ssh: L local, R remote, D dynamic (SOCKS)
---   no_shell  true for ssh -N, which only keeps the tunnels open
local function parse_ssh(args)
    local program = (args[1] or ""):match("[^/\\]*$"):gsub("%.exe$", "")
    if program ~= "ssh" and program ~= "mosh" then return end

    local host, user
    local session = { program = program, plain = program == "ssh", command = { args[1] }, tunnels = {} }
    local function keep(...)
        for _, arg in ipairs({ ... }) do table.insert(session.command, arg) end
    end
    local function add_tunnel(kind, spec)
        local port = kind ~= "W" and spec and tunnel_port(spec) -- -W is a pipe for ProxyCommand
        if port then table.insert(session.tunnels, { type = kind, port = port }) end
    end

    local i = 2
    while args[i] do
        local arg, value = args[i], nil
        if arg:sub(1, 1) ~= "-" or (host and arg == "--") then
            if host then break end -- options may follow the host; anything else is the remote command
            keep(arg)
            if arg:find("^ssh://") then
                session.plain = false
                arg = arg:gsub("^ssh://", ""):gsub("[:/].*$", "")
            end
            local login, address = arg:match("^(.+)@(.+)$")
            host, user = address or arg, login or user
        else
            -- Flags, then possibly an option whose value is the next argument: -4p 22
            local flags, option = arg:match("^%-([46AaCfGgKkMNnqsTtVvXxYy]*)([BbcDEeFIiJLlmOoPpQRSWw]?)$")
            local glued
            if not flags then -- a tunnel may be glued to its option: -NL8080:web:80
                flags, option, glued = arg:match("^%-([46AaCfGgKkMNnqsTtVvXxYy]*)([DLRW])(.+)$")
            end
            if flags then
                if option ~= "" and not glued then value = args[i + 1] end
                if option:find("[DLRW]") then add_tunnel(option, glued or value) end
                if option == "l" then
                    user = user or value
                elseif option == "p" then
                    session.port = value
                end
                if flags:find("N") then session.no_shell = true end
                flags = flags:gsub("[fNnT]", "") -- background and no-shell modes
                local kept_option = option:gsub("[DLRW]", "")
                if flags ~= "" or not ("lp"):find(kept_option, 1, true) then session.plain = false end
                if flags .. kept_option ~= "" then keep("-" .. flags .. kept_option) end
                if kept_option ~= "" then keep(value) end
            else -- another value glued to its option (-p2222) or a mosh option
                session.plain = false
                keep(arg)
            end
        end
        i = i + (value and 2 or 1)
    end
    if host then return host, user, session end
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
--- title handlers. Returns { name, label, color, is_root, tunnels, no_shell }, or nil for the local
--- machine.
function M.detect(pane)
    if type(pane.pane_id) == "number" then
        pane = wezterm.mux.get_pane(pane.pane_id)
        if not pane then return nil end
    end

    local vars = pane:get_user_vars() or {} -- sent by shell integration (wezterm.sh)
    local title_user, title_host = (pane:get_title() or ""):match("^([%w._-]+)@([%w._-]+):")
    local process, process_args = foreground_process(pane)

    -- 1) a running ssh, 2) an ssh command reported by shell integration, 3) a WezTerm SSH domain
    local host, user, session = parse_ssh(process_args)
    if not host then
        host, user, session = parse_ssh(split_words(vars.WEZTERM_PROG))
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
    local is_root = title_user == "root" or user == "root"
    return {
        name = name,
        label = is_root and "root@" .. name or name,
        is_root = is_root,
        color = is_root and (named_colors[options.root_color] or options.root_color) or M.color(name),
        tunnels = session and session.tunnels or {},
        no_shell = session ~= nil and session.no_shell == true,
    }
end

-- ------------------------------------------------------------------------------
-- Actions
-- ------------------------------------------------------------------------------

--- The WezTerm domain of a host from ~/.ssh/config. Its tabs share one connection, so the second
--- and later ones open without logging in again.
local function ssh_domain(name)
    local domain = "SSH:" .. name
    if wezterm.mux.get_domain(domain) then return { DomainName = domain } end
end

--- True if an ssh command leads to the same place as the entry `name` in ~/.ssh/config.
local function matches_config(name, host, user, session)
    local ssh = ssh_hosts[name]
    if not ssh or not session.plain then return false end
    if host == name then -- what the command leaves out comes from the config
        return (user or ssh.user) == ssh.user and (session.port or ssh.port) == ssh.port
    end
    return user == ssh.user and (session.port or "22") == (ssh.port or "22")
end

--- Rebuilds a command reported by the shell from its host, user and port. Whatever runs in the pane,
--- a remote server included, can report any text, so its options (-o ProxyCommand=...) are never run.
local function safe_command(host, user, session)
    if not host:find("^%w[%w._:-]*$") or (user and not user:find("^[%w_][%w._-]*$")) then return end
    local command = { session.program }
    if session.program == "ssh" and session.port and session.port:find("^%d+$") then
        table.insert(command, "-p")
        table.insert(command, session.port)
    end
    table.insert(command, user and user .. "@" .. host or host)
    return command
end

--- SpawnCommand for one more session where the pane is working: the same server, or the same domain
--- if that is the local machine.
local function same_server(pane)
    local function here(args) return { domain = "CurrentPaneDomain", args = args } end

    local server = M.detect(pane)
    local domain = pane:get_domain_name()
    if not server or domain:match("^SSH%u*:(.+)") == server.name then return here() end

    local _, process_args = foreground_process(pane)
    local host, user, session = parse_ssh(process_args)
    local command = session and session.command
    if not host then
        host, user, session = parse_ssh(split_words((pane:get_user_vars() or {}).WEZTERM_PROG))
        command = host and safe_command(host, user, session)
    end

    if not host then -- only the name is known
        if not ssh_hosts[server.name] then return here() end
        command = { "ssh", server.name }
    end
    -- Only a local pane can share a tab with an SSH domain. Elsewhere (multiplexer, WSL, a hop from
    -- another server) the command runs where the first one did.
    if domain == "local" and (not host or matches_config(server.name, host, user, session)) then
        local target = ssh_domain(server.name)
        if target then return { domain = target } end
    end
    return here(command)
end

--- Panes with a shell on a server, by server name. The current window takes priority.
local function open_servers(window)
    local found = {}
    for _, mux_window in ipairs(wezterm.mux.all_windows()) do
        local is_current = mux_window:window_id() == window:window_id()
        for _, tab in ipairs(mux_window:tabs()) do
            for _, pane in ipairs(tab:panes()) do
                local server = M.detect(pane)
                if server and not server.no_shell and (is_current or not found[server.name]) then
                    found[server.name] = { pane = pane, window = mux_window, is_current = is_current }
                end
            end
        end
    end
    return found
end

local function go_to(target)
    target.pane:activate()
    if target.is_current then return end
    local workspace = target.window:get_workspace()
    if workspace ~= wezterm.mux.get_active_workspace() then
        wezterm.mux.set_active_workspace(workspace)
    end
    local ok, gui_window = pcall(function() return target.window:gui_window() end)
    if ok and gui_window then gui_window:focus() end
end

--- Menu entries: open servers first, then by name.
local function server_choices(open)
    local names, width = {}, 0
    for name in pairs(ssh_hosts) do
        table.insert(names, name)
        width = math.max(width, wezterm.column_width(name))
    end
    table.sort(names, function(a, b)
        if (open[a] ~= nil) ~= (open[b] ~= nil) then return open[a] ~= nil end
        return a < b
    end)

    local choices = {}
    for _, name in ipairs(names) do
        local ssh = ssh_hosts[name]
        local address = (ssh.user and ssh.user .. "@" or "") .. (ssh.hostname or name)
        if ssh.port and ssh.port ~= "22" then address = address .. ":" .. ssh.port end
        table.insert(choices, {
            id = name,
            label = wezterm.format({
                { Text = open[name] and "● " or "  " },
                { Foreground = { Color = M.color(name) } },
                { Text = options.server_icon .. " " .. wezterm.pad_right(name, width) },
                "ResetAttributes",
                { Text = "  " .. address },
            }),
        })
    end
    return choices
end

--- Action: a new tab on the server the current pane is working on.
function M.spawn_tab()
    return wezterm.action_callback(function(window, pane)
        window:perform_action(act.SpawnCommandInNewTab(same_server(pane)), pane)
    end)
end

--- Action: splits the pane and stays on the same server. Direction: "Right", "Down", "Left" or "Up".
function M.split(direction)
    return wezterm.action_callback(function(window, pane)
        window:perform_action(act.SplitPane({ direction = direction, command = same_server(pane) }), pane)
    end)
end

--- Action: a menu of the hosts in ~/.ssh/config. Goes to the server's open tab or connects in a new one.
function M.pick()
    return wezterm.action_callback(function(window, pane)
        if not next(ssh_hosts) then
            return window:toast_notification("WezTerm", "No hosts found in ~/.ssh/config", nil, 4000)
        end
        window:perform_action(act.InputSelector({
            title = "Servers",
            fuzzy = true,
            fuzzy_description = "Server (● is open, Esc to cancel): ",
            choices = server_choices(open_servers(window)),
            action = wezterm.action_callback(function(win, current_pane, name)
                if not name then return end
                local target = open_servers(win)[name]
                if target then return go_to(target) end
                local domain = ssh_domain(name)
                win:perform_action(act.SpawnCommandInNewTab({
                    domain = domain or "DefaultDomain",
                    args = not domain and { "ssh", name } or nil,
                }), current_pane)
            end),
        }), pane)
    end)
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

--- Tunnel mark with a leading space, or "" without tunnels: " ⇄ L8080 D1080", at most 3 ports.
local function tunnel_mark(server, with_ports)
    if not options.tunnels or not server or #server.tunnels == 0 then return "" end
    local mark = " " .. options.tunnel_icon
    if not with_ports then return mark end
    for i, tunnel in ipairs(server.tunnels) do
        if i > 3 then return mark .. " +" .. #server.tunnels - 3 end
        mark = mark .. " " .. tunnel.type .. tunnel.port
    end
    return mark
end

local function format_tab(tab, _, _, _, hover, max_width)
    local server = M.detect(tab.active_pane)
    local title = tab.tab_title ~= "" and tab.tab_title or pane_title(tab.active_pane)
    if server and not (tab.is_active and options.badge) then
        -- With the badge on, it already names the active tab's server
        title = options.server_icon .. " " .. server.label .. tunnel_mark(server)
            .. (tab.tab_title ~= "" and " " .. tab.tab_title or "")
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
        { Text = " " .. icon .. " " .. (server and server.label or local_host) .. tunnel_mark(server, true) .. " " },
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
