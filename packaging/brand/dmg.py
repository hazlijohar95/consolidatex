# dmgbuild settings for Consolidatex.dmg:
#   script/dmg dist/Consolidatex.app dist/Consolidatex.dmg
# Positions match the arrow and captions drawn in dmg-background.svg.
import os.path

app = defines["app"]  # noqa: F821 (dmgbuild supplies `defines`)
here = defines["brand"]  # noqa: F821

format = "UDZO"
filesystem = "HFS+"
files = [app]
symlinks = {"Applications": "/Applications"}
icon = os.path.join(app, "Contents", "Resources", "AppIcon.icns")

background = os.path.join(here, "dmg-background.tiff")
window_rect = ((200, 160), (640, 400))
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
default_view = "icon-view"
icon_size = 112
text_size = 13
include_icon_view_settings = True
arrange_by = None
icon_locations = {"Consolidatex.app": (160, 190), "Applications": (480, 190)}
hide_extension = ["Consolidatex.app"]
