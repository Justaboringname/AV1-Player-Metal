"""Assemble and ad-hoc sign a development build, without modifying Applications."""
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
build = Path(sys.argv[1]) if len(sys.argv) > 1 else root / ".build"
target = build / "AV1 Player.app"
bundle_id = "local.av1play.player"
info = dict(
    CFBundleIdentifier=bundle_id,
    CFBundleDisplayName="AV1 Player",
    CFBundleName="AV1 Player",
    CFBundleExecutable="AV1Player",
    CFBundlePackageType="APPL",
    CFBundleVersion="10",
    CFBundleShortVersionString="2.1",
    NSHighResolutionCapable=True,
    LSMinimumSystemVersion="26.0",
    CFBundleIconFile="Icon.icns",
    NSServices=[dict(
        NSMenuItem=dict(default="用 AV1 Player 下载"),
        NSMessage="downloadFromService",
        NSPortName="AV1Player",
        NSSendTypes=["public.url", "public.utf8-plain-text"],
        NSRequiredContext=dict(NSTextContent="URL"),
    )],
    CFBundleDocumentTypes=[dict(
        CFBundleTypeName="Video",
        CFBundleTypeRole="Viewer",
        LSHandlerRank="Alternate",
        LSItemContentTypes=["public.mpeg-4", "com.apple.quicktime-movie", "com.apple.m4v-video"],
    )],
)
layered_icon = build / "Assets.car"
if layered_icon.exists():
    info["CFBundleIconName"] = "AppIcon"
with tempfile.TemporaryDirectory(dir=build) as tmp:
    app = Path(tmp) / target.name
    contents = app / "Contents"
    resources = contents / "Resources"
    exe = contents / "MacOS" / "AV1Player"
    resources.mkdir(parents=True)
    exe.parent.mkdir()
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))
    shutil.copyfile(build / "AV1Player", exe)
    exe.chmod(0o755)
    shutil.copyfile(build / "Icon.icns", resources / "Icon.icns")
    if layered_icon.exists():
        shutil.copyfile(layered_icon, resources / "Assets.car")
    shutil.copyfile(root / "Licenses/dav1d.txt", resources / "dav1d-license.txt")
    shutil.copyfile(root / "LICENSE", resources / "LICENSE.txt")
    notice = (root / "Sources/Codec/deblock.metal").read_text().split("*/", 1)[0] + "*/\n"
    (resources / "Metal-license.txt").write_text(notice)
    subprocess.run(["codesign", "--force", "--sign", "-", app], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    old = Path(tmp) / "Previous.app"
    if target.exists():
        if target.is_symlink() or plistlib.loads((target / "Contents/Info.plist").read_bytes()).get("CFBundleIdentifier") != bundle_id:
            raise RuntimeError("Unexpected application in the build directory")
        target.rename(old)
    try:
        app.rename(target)
    except OSError:
        if old.exists():
            old.rename(target)
        raise
print(f"Built {target}")
