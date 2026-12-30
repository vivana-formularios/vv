#!/bin/bash
# Pone la versión en todas las páginas y la comprueba. Si algo falla, no guarda nada en git.
# Uso: herramientas/publicar.sh V0.04 "qué cambia"
set -e
cd "$(dirname "$0")/.."
[[ "$1" =~ ^V[0-9]+\.[0-9]{2}$ && -n "$2" ]] || { echo "Uso: publicar.sh V0.04 \"qué cambia\""; exit 1; }
sed -i -E "s/>V[0-9]+\.[0-9]{2}</>$1</" index.html
sed -i -E "s/const VERSION='V[0-9.]+'/const VERSION='$1'/" inmobiliaria/index.html
echo "{\"version\":\"$1\"}" > version.json
sed -n '/^<script>$/,/^<\/script>$/p' inmobiliaria/index.html | sed '1d;$d' > /tmp/vv-app.js && node --check /tmp/vv-app.js
node herramientas/comprobar.js "$3" | tail -12
[ "${PIPESTATUS[0]}" = 0 ] || exit 1
git add -A && git commit -qm "$1: $2

Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>
Claude-Session: https://claude.ai/code/session_01KJJbGtxZjnuQrVFxGc4gG1" && echo "Guardado $1"
