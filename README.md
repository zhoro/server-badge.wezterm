# server-badge.wezterm

A [WezTerm](https://wezterm.org) plugin that shows which server each tab is working on: a colored badge, tab titles and the window title. `root` sessions are always red.

![Tabs and badge colored per server](assets/screenshot.png)

It recognizes WezTerm SSH domains, a plain `ssh` or `mosh` started by hand, IP addresses listed in `~/.ssh/config`, and hops from one server to another.

## Installation

```lua
local wezterm = require("wezterm")
local config = wezterm.config_builder()

local servers = wezterm.plugin.require("https://github.com/zhoro/server-badge.wezterm")
servers.apply_to_config(config)

return config
```

Update later by running `wezterm.plugin.update_all()` in the debug overlay (`Ctrl + Shift + L`).

## Colors

The first match wins:

1. `root` on any server: red.
2. Your rules in `colors`.
3. `dev`, `test`, `stage` or `staging` in the name: green.
4. The first part of the name, so `acme-web` and `acme-db` share a color. There are six colors, so different groups may end up with the same one; add a rule when that happens.

```lua
servers.apply_to_config(config, {
    -- Lua pattern, then a color name or "#rrggbb"; write a hyphen as %-
    colors = {
        { "%-prod", "#ff5555" },
        { "^acme",  "purple" },
    },
})
```

Color names: `red`, `green`, `yellow`, `orange`, `purple`, `cyan`, `pink`, `blue`.

## Options

| Option | Default | Description |
| :--- | :--- | :--- |
| `colors` | `{}` | Your color rules |
| `badge` | `true` | Server name in the left status |
| `tabs` | `true` | Tab titles |
| `window_title` | `true` | Window title |
| `tunnels` | `true` | Mark `ssh` tunnels |
| `test_words` | `{ "dev", "test", "stage", "staging" }` | Words that mark a test server |
| `test_color`, `root_color` | `"green"`, `"red"` | Colors for test servers and `root` |

The remaining options (icons and local tab colors) are listed at the top of [plugin/init.lua](plugin/init.lua).

WezTerm uses only the first `format-tab-title` handler. If your config or another plugin already sets one, turn off `tabs` here and use `detect` instead.

## Tunnels

If `ssh` was started with `-L`, `-R` or `-D`, the badge shows the listening ports: `acme-web ⇄ L8080 D1080`. The letters are the `ssh` options: `L` local, `R` remote, `D` SOCKS proxy. Background tabs show only the icon, so you can see that closing the tab would cut the tunnel.

The mark comes from the command line. It does not check that the port was opened, and it does not include `LocalForward` and similar lines from `~/.ssh/config` or an `ssh -f` that went to the background.

## Key bindings

The plugin does not bind any keys. Add the actions you want:

```lua
local servers = wezterm.plugin.require("https://github.com/zhoro/server-badge.wezterm")

config.keys = {
    { key = "o",  mods = "ALT",      action = servers.pick() },
    { key = "t",  mods = "CTRL|ALT", action = servers.spawn_tab() },
    { key = "\\", mods = "CTRL|ALT", action = servers.split("Right") },
    { key = "-",  mods = "CTRL|ALT", action = servers.split("Down") },
}
```

- `servers.pick()`: a searchable menu of the hosts in `~/.ssh/config`. Goes to the server's tab if it is already open (marked `●`), otherwise connects in a new one.
- `servers.spawn_tab()`: a new tab on the server you are working on, even if you connected with a plain `ssh`. On the local machine it opens a local tab.
- `servers.split(direction)`: the same for a new pane. Direction: `"Right"`, `"Down"`, `"Left"` or `"Up"`.

If your `ssh` command matches a host in `~/.ssh/config`, the new session uses WezTerm's `SSH:<host>` domain, whose tabs share one connection. Otherwise the plugin repeats your command, without its tunnels and remote command. In a multiplexer or WSL the command is known only from shell integration, so just the host, user and port are repeated, never other options: a remote server could fake them.

## Use it in your own status bar

`servers.detect(pane)` returns `{ name, label, color, is_root, tunnels, no_shell }`, or `nil` on the local machine:

```lua
servers.apply_to_config(config, { badge = false })

wezterm.on("update-status", function(window, pane)
    local server = servers.detect(pane)
    window:set_right_status(server and server.label or "local")
end)
```

`servers.color(name)` returns the color for any server name.

## Shell integration

Inside a WezTerm multiplexer (for example `wezterm connect unix`), WezTerm cannot see which program is running. For a hand-started `ssh` to be recognized there, enable [shell integration](https://wezterm.org/shell-integration.html) on your own machine. Without it, the server name may stay on screen after you log out.

## License

[MIT](LICENSE)
