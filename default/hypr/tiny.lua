-- Tiny (omarchy-system-tiny): Hyprland alone, for a machine with little
-- memory or one that gives its memory to one job, such as a local model.
-- Hyprland stays whole (hyprctl, keybindings, real windows, screenshots), but
-- without animations, blur or shadows, and without Xwayland: browsers,
-- Omarchy's apps and agents' tools are all Wayland. At start it shows its
-- background, the logo with TINY beneath it in the theme's colors
-- (omarchy-theme-set-tiny, from tiny.pam, made with ImageMagick from the
-- Omarchy font's logo glyph) and a status bar (omarchy-tiny-status: workspaces,
-- clock and battery), plus queued next-boot work and the power profile for AC
-- or battery (omarchy-powerprofiles-monitor); drive automount and user
-- start-ups stay off. On a laptop the display turns off after ten idle minutes.
-- Super+Space opens omarchy-tiny-launcher, a bar typed into over the status bar
-- that starts apps, runs omarchy commands, reboots, shuts down, logs out and
-- leaves Tiny.

local M = {}

-- Whether this session is Tiny: OMARCHY_TINY, which omarchy-system-tiny
-- exports at login (default/uwsm/default) while Tiny is on, or
-- omarchy-tiny-headless.service exports for a persistent headless session.
function o.tiny()
  return os.getenv("OMARCHY_TINY") == "1"
end

-- Whether this Tiny session is managed by omarchy-tiny-headless.service
-- (cloud VM / remote headless server).
function o.tiny_headless()
  return os.getenv("OMARCHY_TINY_HEADLESS") == "1"
end

local function file_exists(path)
  local file = io.open(path, "r")
  if file then
    file:close()
    return true
  end
  return false
end

-- True when the kernel's vkms virtual KMS driver is active and exposes a
-- connected Virtual-1 output (handles both pre-6.14 platform_device and 6.14+
-- faux_device sysfs layouts as well as built-in vkms).
local function has_vkms_virtual_output()
  local sys = os.getenv("OMARCHY_SYS_ROOT")
  if not sys or sys == "" then
    sys = "/sys"
  end

  local vkms_loaded = file_exists(sys .. "/module/vkms/initstate")
    or file_exists(sys .. "/module/vkms/parameters/enable_cursor")
    or file_exists(sys .. "/module/vkms/parameters/create_default_dev")

  for i = 0, 7 do
    local status_file = io.open(sys .. "/class/drm/card" .. i .. "-Virtual-1/status", "r")
    if status_file then
      local status = status_file:read("*l")
      status_file:close()
      if status == "connected" then
        if vkms_loaded then
          return true
        end
        local uevent = io.open(sys .. "/class/drm/card" .. i .. "/device/uevent", "r")
        if uevent then
          local content = uevent:read("*a") or ""
          uevent:close()
          if content:find("vkms", 1, true) then
            return true
          end
        end
      end
    end
  end

  return false
end

-- Without the shell nothing turns a laptop's display off, so a minute's tick
-- counts idle minutes; input.lua's *_enables_dpms turn it back on.
local function screen_off_when_idle()
  local idle, last_cursor = 0, hl.get_cursor_pos()
  hl.on("input.keyboard.key", function() idle = -1 end)
  hl.timer(function()
    local cursor = hl.get_cursor_pos()
    if cursor and last_cursor and (cursor.x ~= last_cursor.x or cursor.y ~= last_cursor.y) then idle = -1 end
    last_cursor = cursor
    for _, window in ipairs(hl.get_windows()) do
      if window.inhibiting_idle then idle = -1 end
    end
    -- Lit again by something else, such as a touch or a swipe.
    if idle >= 10 then
      for _, monitor in ipairs(hl.get_monitors()) do
        if monitor.dpms_status then idle = -1 end
      end
    end
    idle = idle + 1
    if idle == 10 then hl.dispatch(hl.dsp.dpms({ action = "disable" })) end
  end, { timeout = 60 * 1000, type = "repeat" })
end

if o.tiny() then
  -- default/uwsm/default sets it at login when the machine has a battery.
  if os.getenv("OMARCHY_TINY_BATTERY") == "1" then
    screen_off_when_idle()
  end

  -- Tiny has no shell to take global shortcuts, so bindings run their commands
  -- directly (volume and brightness keys still work, without the OSD).
  o.shell_shortcuts = false

  -- Tiny starts nothing at login beyond its own handler below, user start-ups
  -- included.
  function o.exec_on_start() end

  hl.config({
    xwayland = {
      enabled = false,
    },
    -- Skip syncing the xcursor theme with GSettings, which otherwise
    -- D-Bus-activates gvfsd, gvfsd-fuse and dconf-service at Hyprland startup.
    cursor = {
      sync_gsettings_theme = false,
    },
  })

  hl.on("hyprland.start", function()
    hl.exec_cmd("omarchy-system-session finalize")
    hl.exec_cmd("omarchy-provision-next-boot")
    hl.exec_cmd("omarchy-theme-set-tiny")
    hl.exec_cmd(o.launch("omarchy-tiny-status"))
    -- The shell switches the power profile between AC and battery; Tiny has
    -- no shell, so a small UPower watcher does it. Headless cloud VMs have
    -- neither a battery nor power-profiles-daemon.
    if not o.tiny_headless() then
      hl.exec_cmd(o.launch("omarchy-powerprofiles-monitor"))
    end
  end)
end

-- Lighter look after looknfeel and the theme, and before ~/.config/hypr.
function M.apply()
  if o.tiny() then
    -- The menu and the app launcher are the shell's; Tiny's launcher takes
    -- their keys. Run again while open, it closes.
    if _G.omarchy_default_bindings ~= false then
      o.rebind("SUPER + SPACE", "Apps", "omarchy-tiny-launcher")
      o.rebind("SUPER + ALT + SPACE", "Apps", "omarchy-tiny-launcher")
    end
    require("default.hypr.toggles.no-animations")
    -- Give vkms's Virtual-1 output a crisp 1080p scale-1 default (while
    -- gliff --headless creates its own dynamically sized HEADLESS-* output,
    -- and ~/.config/hypr/monitors.lua still wins if the user overrides it).
    if has_vkms_virtual_output() then
      hl.monitor({ output = "Virtual-1", mode = "1920x1080@60", position = "0x0", scale = 1 })
      hl.env("GDK_SCALE", "1")
    end
    -- Tiny starts no shell, so its startup cover never appears; don't hold the
    -- boot splash's last frame waiting for it.
    if hl.get_config("misc.startup_hold_layer") ~= nil then
      hl.config({ misc = { startup_hold_layer = "" } })
    end
  end
end

return M
