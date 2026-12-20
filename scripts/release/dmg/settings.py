import os.path

application = defines["app"]

files = [application]
symlinks = {"Applications": "/Applications"}
icon_locations = {
    os.path.basename(application): (176, 196),
    "Applications": (464, 196),
}

filesystem = "APFS"
format = "ULFO"

background = defines["background"]
window_rect = ((200, 120), (640, 432))
icon_size = 128
text_size = 13
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
