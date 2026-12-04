#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EXE="$DIR/kumo"
SRC_ICON="$DIR/kumo.png"

if [ ! -f "$EXE" ]; then
  echo "No encuentro el programa 'kumo' en $DIR."
  echo "Descomprime Kumo-linux.tar.gz completo y ejecuta: bash instalar-icono.sh"
  exit 1
fi

if [ ! -f "$SRC_ICON" ]; then
  echo "No encuentro el ícono 'kumo.png' en $DIR."
  exit 1
fi

chmod +x "$EXE"

ICONS_DIR="$HOME/.local/share/icons"
APPS_DIR="$HOME/.local/share/applications"
mkdir -p "$ICONS_DIR" "$APPS_DIR"

ICON_DEST="$ICONS_DIR/kumo.png"
cp -f "$SRC_ICON" "$ICON_DEST"

APP_DESKTOP="$APPS_DIR/kumo.desktop"
cat > "$APP_DESKTOP" <<EOF
[Desktop Entry]
Version=1.0
Type=Application
Name=Kumo
Comment=App de notas y estudio
Exec="$EXE"
Path=$DIR
Icon=$ICON_DEST
Terminal=false
Categories=Education;
EOF

mark_trusted() {
  local file="$1"
  chmod +x "$file"
  if command -v gio >/dev/null 2>&1; then
    gio set "$file" metadata::trusted true >/dev/null 2>&1 || true
  fi
}

mark_trusted "$APP_DESKTOP"

if command -v xdg-user-dir >/dev/null 2>&1; then
  DESKTOP_DIR="$(xdg-user-dir DESKTOP || true)"
else
  DESKTOP_DIR=""
fi

if [ -z "$DESKTOP_DIR" ] || [ "$DESKTOP_DIR" = "$HOME" ] || [ ! -d "$DESKTOP_DIR" ]; then
  if [ -d "$HOME/Escritorio" ]; then
    DESKTOP_DIR="$HOME/Escritorio"
  elif [ -d "$HOME/Desktop" ]; then
    DESKTOP_DIR="$HOME/Desktop"
  else
    DESKTOP_DIR=""
  fi
fi

if [ -n "$DESKTOP_DIR" ]; then
  DESKTOP_FILE="$DESKTOP_DIR/kumo.desktop"
  cp -f "$APP_DESKTOP" "$DESKTOP_FILE"
  mark_trusted "$DESKTOP_FILE"
fi

if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database "$APPS_DIR" >/dev/null 2>&1 || true
fi

echo "Listo: se instaló el ícono de Kumo."
echo " - Menú de aplicaciones: $APP_DESKTOP"
if [ -n "$DESKTOP_DIR" ]; then
  echo " - Escritorio: $DESKTOP_DIR/kumo.desktop"
fi
