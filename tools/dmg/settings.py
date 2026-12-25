# How the disk image looks when it opens. Read by dmgbuild; `defines` is what tools/dmg.sh passes.
format = "ULFO"
files = [defines["app"]]  # noqa: F821
symlinks = {"Applications": "/Applications"}
icon = defines["app"] + "/Contents/Resources/Bellboard.icns"  # noqa: F821
background = defines["background"]  # noqa: F821
window_rect = ((240, 180), (640, 428))
icon_locations = {"Bellboard.app": (160, 185), "Applications": (480, 185)}
# No hide_extensions: it tags the app itself, and the signature no longer holds.
icon_size = 112
text_size = 13
default_view = "icon-view"
show_status_bar = show_tab_view = show_toolbar = show_pathbar = show_sidebar = False
