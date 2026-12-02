"""Ajusta las carpetas de Windows y Linux que crea `flutter create`:
nombre "Kumo" en la ventana, ícono del gatito y tamaño de ventana cómodo."""
import os
import shutil
import sys
from pathlib import Path

HERE = Path(__file__).parent / "desktop"

LINUX_README = """\
Kumo para Linux
1. Descomprime esta carpeta donde quieras.
2. Abre "kumo" (doble clic o ./kumo en la terminal).
3. Para crear el ícono en el Escritorio y en el menú, ejecuta:
   bash instalar-icono.sh
Necesita: libmpv (sudo apt install libmpv2) y, para el audio,
ffmpeg (sudo apt install ffmpeg).
"""


def sub(path: Path, old: str, new: str) -> None:
    if not path.exists():
        return
    s = path.read_text(encoding="utf-8")
    path.write_text(s.replace(old, new), encoding="utf-8")


def bundle_linux(bundle_dir: Path) -> None:
    """Agrega ícono, instalador de acceso directo y LEEME al paquete Linux."""
    bundle_dir.mkdir(parents=True, exist_ok=True)
    shutil.copy2(HERE / "kumo.png", bundle_dir / "kumo.png")
    installer = bundle_dir / "instalar-icono.sh"
    shutil.copy2(HERE / "instalar-icono.sh", installer)
    os.chmod(installer, 0o755)
    (bundle_dir / "LEEME.txt").write_text(LINUX_README, encoding="utf-8")
    print(f"Paquete Linux listo en {bundle_dir}")


def main() -> None:
    if "--bundle-linux" in sys.argv:
        idx = sys.argv.index("--bundle-linux")
        target = (
            Path(sys.argv[idx + 1])
            if idx + 1 < len(sys.argv)
            else Path("build/linux/x64/release/bundle")
        )
        bundle_linux(target)
        return

    # ---------------------------------------------------------------- Linux
    cc = Path("linux/runner/my_application.cc")
    if not cc.exists():
        cc = Path("linux/my_application.cc")
    sub(cc, '"app_notas"', '"Kumo"')
    sub(cc, "gtk_window_set_default_size(window, 1280, 720);", "gtk_window_set_default_size(window, 1200, 860);")
    if cc.exists() and "gtk_window_set_icon_from_file" not in cc.read_text(encoding="utf-8"):
        sub(
            cc,
            "gtk_window_set_default_size(window, 1200, 860);",
            "gtk_window_set_default_size(window, 1200, 860);\n"
            '  { g_autofree gchar* exe = g_file_read_link("/proc/self/exe", nullptr);\n'
            "    g_autofree gchar* dir = exe ? g_path_get_dirname(exe) : nullptr;\n"
            '    g_autofree gchar* icon = dir ? g_build_filename(dir, "kumo.png", nullptr) : nullptr;\n'
            "    if (icon) gtk_window_set_icon_from_file(window, icon, nullptr); }",
        )
    for cm in [Path("linux/CMakeLists.txt")]:
        sub(cm, 'set(BINARY_NAME "app_notas")', 'set(BINARY_NAME "kumo")')
        # El json.hpp de flutter_secure_storage no compila con el clang nuevo si
        # los avisos cuentan como errores.
        sub(cm, "PRIVATE -Wall -Werror)", "PRIVATE -Wall -Werror -Wno-deprecated-literal-operator)")

    # -------------------------------------------------------------- Windows
    main_cpp = Path("windows/runner/main.cpp")
    sub(main_cpp, 'L"app_notas"', 'L"Kumo"')
    sub(main_cpp, "Win32Window::Size size(1280, 720);", "Win32Window::Size size(1200, 860);")
    rc = Path("windows/runner/Runner.rc")
    for k in ["FileDescription", "InternalName", "ProductName"]:
        sub(rc, f'VALUE "{k}", "app_notas"', f'VALUE "{k}", "Kumo"')
    sub(rc, 'VALUE "OriginalFilename", "app_notas.exe"', 'VALUE "OriginalFilename", "Kumo.exe"')
    sub(Path("windows/CMakeLists.txt"), 'set(BINARY_NAME "app_notas")', 'set(BINARY_NAME "Kumo")')
    ico = Path("windows/runner/resources/app_icon.ico")
    if ico.parent.exists():
        shutil.copy(HERE / "app_icon.ico", ico)

    print("Escritorio listo")


if __name__ == "__main__":
    main()
