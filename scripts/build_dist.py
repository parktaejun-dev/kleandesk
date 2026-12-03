#!/usr/bin/env python3
"""Build v3.0 Edge --app WebApp offline package and single-file .txt->.bat air-gap transfer bundle."""
from __future__ import annotations

import base64
import hashlib
import shutil
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "src"
DIST = ROOT / "dist"
PKG_NAME = "업무망_파일정리도우미_v1.0"
PKG_DIR = DIST / PKG_NAME


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest().upper()


def assemble_v30_ps1(out_ps1: Path) -> None:
    """Combine core engine + transparent 4-char widget + v3.0 Edge WebApp server & HTML."""
    engine_raw = (SRC / "FileCleaner.ps1").read_text(encoding="utf-8-sig").replace("\r\n", "\n")
    marker = "if ($NoUI) { return }"
    idx = engine_raw.find(marker)
    assert idx > 0, "Could not locate 'if ($NoUI) { return }' boundary in src/FileCleaner.ps1"

    engine_core = engine_raw[:idx].rstrip()
    engine_core = engine_core.replace("$script:AppVersion='2.4'", "$script:AppVersion='1.0'")
    engine_core = engine_core.replace("업무망 파일정리 도우미 2.4", "업무망 파일정리 도우미 1.0")
    engine_core = engine_core.replace("Version='2.4'", "Version='1.0'")
    engine_core = engine_core.replace("StartPosition = 'CenterParent'", "StartPosition = 'CenterScreen'")
    engine_core = engine_core.replace("StartPosition='CenterParent'", "StartPosition='CenterScreen'")

    wpf_shell = (SRC / "WpfFluentShell.ps1").read_text(encoding="utf-8-sig").replace("\r\n", "\n")
    web_html = (SRC / "webui" / "index.html").read_text(encoding="utf-8-sig")
    for cname, token in [
        ("folder", "__FOLDER_B64__"),
        ("crt", "__CRT_B64__"),
        ("slime", "__SLIME_B64__"),
        ("coffee", "__COFFEE_B64__"),
        ("bin", "__BIN_B64__"),
        ("potato", "__POTATO_B64__"),
        ("crow", "__CROW_B64__"),
        ("tofu", "__TOFU_B64__"),
        ("dust", "__DUST_B64__"),
        ("munch", "__MUNCH_B64__"),
    ]:
        img_bytes = (SRC / "characters" / f"{cname}_128.png").read_bytes()
        b64 = base64.b64encode(img_bytes).decode("ascii")
        assert token in wpf_shell, f"Missing token {token} in WpfFluentShell.ps1"
        assert token in web_html, f"Missing token {token} in webui/index.html"
        wpf_shell = wpf_shell.replace(token, b64)
        web_html = web_html.replace(token, b64)

    web_server = (SRC / "WebAppServer.ps1").read_text(encoding="utf-8-sig").replace("\r\n", "\n")
    html_b64 = base64.b64encode(web_html.encode("utf-8")).decode("ascii")
    assert "__WEBAPP_HTML_B64__" in web_server, "Missing __WEBAPP_HTML_B64__ in WebAppServer.ps1"
    web_server = web_server.replace("__WEBAPP_HTML_B64__", html_b64, 1)
    ico_path = SRC / "app.ico"
    if ico_path.exists() and "__APP_ICO_B64__" in web_server:
        ico_b64 = base64.b64encode(ico_path.read_bytes()).decode("ascii")
        web_server = web_server.replace("__APP_ICO_B64__", ico_b64, 1)

    combined = (
        engine_core
        + "\n\n"
        + wpf_shell.strip()
        + "\n\n"
        + web_server.strip()
        + "\n\nif ($NoUI) { return }\nStart-WebAppServer\n"
    )
    with out_ps1.open("wb") as f:
        f.write(b"\xef\xbb\xbf")
        f.write(combined.replace("\n", "\r\n").encode("utf-8"))


def build_single_bat(ps1_path: Path, out_txt_path: Path, extra_args: str = "") -> None:
    """Wrap UTF-8 BOM FileCleaner.ps1 inside a self-launching .bat (.txt for air-gap transfer)."""
    ps1_text = ps1_path.read_text(encoding="utf-8-sig").replace("\r\n", "\n")
    marker = "##PS-FILECLEANER-START##"
    assert marker not in ps1_text, "Marker collision in FileCleaner.ps1"

    arg_suffix = f" {extra_args.strip()}" if extra_args.strip() else ""
    header = "\r\n".join([
        "@echo off",
        "setlocal",
        'set "PSX=%SystemRoot%\\System32\\WindowsPowerShell\\v1.0\\powershell.exe"',
        'set "TMPPS=%TEMP%\\OfflineFileCleaner_v10.ps1"',
        f'"%PSX%" -NoProfile -ExecutionPolicy Bypass -Command "$t=[IO.File]::ReadAllText(\'%~f0\',[Text.Encoding]::UTF8); $m=\'##PS-FILECLEANER-\'+\'START##\'; $i=$t.IndexOf($m); if($i -lt 0){{throw \'marker missing\'}}; $code=$t.Substring($i+$m.Length).TrimStart([char]13,[char]10); [IO.File]::WriteAllText(\'%TMPPS%\',$code,[Text.UTF8Encoding]::new($true))"',
        'if errorlevel 1 (echo Failed to launch OfflineFileCleaner. & pause & exit /b 1)',
        f'start "" "%PSX%" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "%TMPPS%"{arg_suffix}',
        "exit /b 0",
        marker,
    ])
    body = ps1_text.replace("\n", "\r\n")
    with out_txt_path.open("wb") as f:
        f.write((header + "\r\n" + body).encode("utf-8"))


def main() -> None:
    DIST.mkdir(parents=True, exist_ok=True)
    if PKG_DIR.exists():
        shutil.rmtree(PKG_DIR)
    app_dir = PKG_DIR / "app"
    app_dir.mkdir(parents=True)

    out_ps1 = app_dir / "FileCleaner.ps1"
    assemble_v30_ps1(out_ps1)

    for fname in ["실행.bat", "사용안내.txt"]:
        shutil.copy2(SRC / fname, PKG_DIR / fname)
    shutil.copy2(SRC / "app.ico", app_dir / "app.ico")

    sha_lines = [
        f"{sha256_file(out_ps1)}  app/FileCleaner.ps1",
        f"{sha256_file(app_dir / 'app.ico')}  app/app.ico",
        f"{sha256_file(PKG_DIR / '실행.bat')}  실행.bat",
        f"{sha256_file(PKG_DIR / '사용안내.txt')}  사용안내.txt",
    ]
    (app_dir / "SHA256.txt").write_text("\r\n".join(sha_lines) + "\r\n", encoding="utf-8")

    zip_path = DIST / f"{PKG_NAME}.zip"
    if zip_path.exists():
        zip_path.unlink()
    with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for p in sorted(PKG_DIR.rglob("*")):
            if p.is_file():
                rel = p.relative_to(PKG_DIR).as_posix()
                zf.write(p, arcname=f"{PKG_NAME}/{rel}")

    single_txt = DIST / f"{PKG_NAME}_단일파일_bat변경후실행.txt"
    build_single_bat(out_ps1, single_txt)

    widget_txt = DIST / "업무망_캐릭터위젯만_v1.0_단일파일_bat변경후실행.txt"
    build_single_bat(out_ps1, widget_txt, extra_args="-WidgetOnly")

    print(f"Built package dir : {PKG_DIR}")
    print(f"Built zip         : {zip_path} ({zip_path.stat().st_size:,} bytes)")
    print(f"Built single txt  : {single_txt} ({single_txt.stat().st_size:,} bytes)")
    print(f"Built widget txt  : {widget_txt} ({widget_txt.stat().st_size:,} bytes)")
    print(f"SHA256 (ps1)      : {sha256_file(out_ps1)}")


if __name__ == "__main__":
    main()
