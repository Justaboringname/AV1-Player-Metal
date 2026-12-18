"""Assemble and ad-hoc sign a development build, without modifying Applications."""
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
build = root / ".build"
target = build / "AV1 Player.app"
bundle_id = "local.av1play.player"
info = dict(
    CFBundleIdentifier=bundle_id,
    CFBundleDisplayName="AV1 Player",
    CFBundleName="AV1 Player",
    CFBundleExecutable="AV1Player",
    CFBundlePackageType="APPL",
    CFBundleVersion="5",
    CFBundleShortVersionString="1.3.1",
    NSHighResolutionCapable=True,
    LSMinimumSystemVersion="14.0",
    CFBundleIconFile="Cinema.icns",
    NSDocumentsFolderUsageDescription="打开你从文件选择器或最近记录中选择的视频。",
    CFBundleDocumentTypes=[dict(
        CFBundleTypeName="Video",
        CFBundleTypeRole="Viewer",
        LSHandlerRank="Alternate",
        LSItemContentTypes=["public.mpeg-4", "com.apple.quicktime-movie", "com.apple.m4v-video"],
    )],
)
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
    shutil.copyfile(build / "Cinema.icns", resources / "Cinema.icns")
    shutil.copyfile(root / "Licenses/dav1d.txt", resources / "dav1d-license.txt")
    shutil.copyfile(root / "LICENSE", resources / "LICENSE.txt")
    notice = (root / "Sources/lf10.metal").read_text().split("*/", 1)[0] + "*/\n"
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
print("Built .build/AV1 Player.app")
