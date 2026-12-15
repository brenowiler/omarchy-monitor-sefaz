#!/usr/bin/env bash
# Monitor SEFAZ para o GNOME Shell (46 a 49).
#
#   gnome/install.sh            instala ou atualiza e liga a extensão
#   gnome/install.sh --remove   desliga e remove
#
# Copia a extensão, o leitor sefaz.py e as bandeiras para
# ~/.local/share/gnome-shell/extensions/monitor-sefaz@b1n. Rode como seu
# usuário, dentro da sessão do GNOME.
set -euo pipefail

UUID=monitor-sefaz@b1n
RAIZ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DESTINO="${XDG_DATA_HOME:-$HOME/.local/share}/gnome-shell/extensions/$UUID"

[[ $EUID -ne 0 ]] || { echo "Rode como seu usuário, não como root." >&2; exit 1; }

if [[ "${1:-}" == --remove ]]; then
    gnome-extensions disable "$UUID" 2>/dev/null || true
    if [[ -f "$DESTINO/metadata.json" ]]; then
        rm -r -- "${DESTINO:?}"
        echo "Monitor SEFAZ removido."
    else
        echo "Monitor SEFAZ não estava instalado."
    fi
    exit 0
fi

for cmd in python3 openssl glib-compile-schemas; do
    command -v "$cmd" >/dev/null || { echo "Falta o comando $cmd (sudo apt install python3 openssl libglib2.0-bin)." >&2; exit 1; }
done

novo=1
[[ -f "$DESTINO/metadata.json" ]] && novo=0
mkdir -p "$DESTINO/schemas" "$DESTINO/bandeiras"
cp "$RAIZ/gnome/$UUID/"{metadata.json,extension.js,prefs.js,stylesheet.css} "$DESTINO/"
cp "$RAIZ/gnome/$UUID/schemas/"*.gschema.xml "$DESTINO/schemas/"
glib-compile-schemas "$DESTINO/schemas"
cp "$RAIZ/sefaz.py" "$DESTINO/"
cp "$RAIZ/bandeiras/"*.png "$RAIZ/bandeiras/CREDITOS.md" "$DESTINO/bandeiras/"
echo "Monitor SEFAZ copiado para ${DESTINO/#$HOME/\~}"

if gnome-extensions enable "$UUID" 2>/dev/null; then
    if [[ $novo -eq 1 && "${XDG_SESSION_TYPE:-}" == wayland ]]; then
        echo "Ligado. No Wayland o GNOME só carrega extensões novas no login: saia e entre de novo."
    else
        echo "Ligado. A bandeira aparece no lado direito da barra."
    fi
else
    # O Shell ainda não conhece a extensão: grava a lista para o próximo login.
    atual="$(gsettings get org.gnome.shell enabled-extensions 2>/dev/null || echo '@as []')"
    if [[ "$atual" != *"'$UUID'"* ]]; then
        novo_valor="$(python3 -I -c 'import ast,sys
s=sys.argv[1].strip()
s=s[3:].strip() if s.startswith("@as") else s
l=list(ast.literal_eval(s)) if s else []
l.append(sys.argv[2]); print(repr(l))' "$atual" "$UUID")"
        gsettings set org.gnome.shell enabled-extensions "$novo_valor"
    fi
    echo "Instalado. Saia e entre de novo na sessão para o GNOME carregar a extensão."
fi
echo "Preferências: gnome-extensions prefs $UUID"
