-- Extra autostart processes.
-- o.launch_on_start("my-service")

-- Re-apply the saved cursor theme and size, which Hyprland does not pick up on its own at boot.
o.exec_on_start(os.getenv("HOME") .. "/.local/bin/omarchy-cursor-menu restore")
