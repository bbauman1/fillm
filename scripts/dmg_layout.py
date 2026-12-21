"""Writes the look of the install window into a mounted disk image: dmg_layout.py <volume> <app name>
Must match the positions in scripts/art/main.swift."""
import sys
from ds_store import DSStore
from mac_alias import Alias

volume, app = sys.argv[1:]
with DSStore.open(f"{volume}/.DS_Store", "w+") as d:
    d["."]["vSrn"] = ("long", 1)
    d["."]["bwsp"] = {
        "ShowStatusBar": False, "ShowToolbar": False, "ShowTabView": False, "ShowPathbar": False, "ShowSidebar": False,
        "ContainerShowSidebar": False, "PreviewPaneVisibility": False, "SidebarWidth": 0,
        # The title bar adds 28 to the height of the picture.
        "WindowBounds": "{{240, 240}, {660, 428}}",
    }
    d["."]["icvp"] = {
        "viewOptionsVersion": 1, "backgroundType": 2, "backgroundImageAlias": Alias.for_file(f"{volume}/.background/background.tiff").to_bytes(),
        "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0,
        "iconSize": 128.0, "textSize": 13.0, "gridSpacing": 100.0, "gridOffsetX": 0.0, "gridOffsetY": 0.0,
        "arrangeBy": "none", "labelOnBottom": True, "showIconPreview": True, "showItemInfo": False,
    }
    d["."]["icvl"] = ("type", b"icnv")
    d[app]["Iloc"] = (170, 180)
    d["Applications"]["Iloc"] = (490, 180)
    # For people who show hidden files: out of the picture.
    for hidden in (".background", ".DS_Store", ".VolumeIcon.icns", ".fseventsd"):
        d[hidden]["Iloc"] = (900, 200)
