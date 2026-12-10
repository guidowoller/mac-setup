# Projekte: `proj` (Alias `p`) wechselt in einen Ordner im Projekte-Verzeichnis
#   p            Menue (fzf) der Projektordner mit Vorschau, Enter wechselt dorthin
#   p <name>     direkt wechseln (nicht case-sensitiv; Name, Namensanfang oder eindeutiger Namensteil)
#   p list       Projektordner auflisten
#   p .          ins Projekte-Verzeichnis selbst wechseln
# Projekte-Verzeichnis: $PROJ_DIR, sonst der Favorit "projekte" aus der fav-Liste
# (iCloud bootstrap/favorites.txt, siehe dotfiles/favorites.zsh), sonst ~/Documents/Projekte.
# Muss eine Funktion sein, damit `cd` die Shell betrifft.

_proj_base() {
  local d
  if [[ -n "$PROJ_DIR" ]]; then
    print -r -- "$PROJ_DIR"; return
  fi
  if [[ -x "${FAV_BIN:-$HOME/bin/fav-resolve.sh}" ]]; then
    d=$("${FAV_BIN:-$HOME/bin/fav-resolve.sh}" get projekte 2>/dev/null)
    if [[ -n "$d" && -d "$d" ]]; then print -r -- "$d"; return; fi
  fi
  print -r -- "$HOME/Documents/Projekte"
}

# Ausgabe je Projektordner: name<TAB>pfad (versteckte Ordner ausgenommen, alphabetisch)
_proj_entries() {
  local base=$1 d
  for d in "$base"/*(N/on); do
    print -r -- "${d:t}"$'\t'"$d"
  done
}

proj() {
  local base entries sel target l n want
  local -a hits

  case "$1" in
    -h|--help|help)
      print "proj / p: in einen Projektordner wechseln (cd)
  p            Menue (fzf)
  p <name>     direkt wechseln (Namensanfang oder eindeutiger Namensteil reicht)
  p list       Projektordner auflisten
  p .          ins Projekte-Verzeichnis wechseln
Projekte-Verzeichnis: $(_proj_base)"
      return 0 ;;
  esac

  base=$(_proj_base)
  if [[ ! -d "$base" ]]; then
    print -u2 "p: Projekte-Verzeichnis fehlt: $base (iCloud/Cloud nicht synchronisiert? Sonst PROJ_DIR setzen)"
    return 1
  fi

  if [[ "$1" == "." ]]; then
    builtin cd -- "$base"; return
  fi

  entries=$(_proj_entries "$base")
  if [[ -z "$entries" ]]; then
    print -u2 "p: keine Ordner in $base"
    return 1
  fi

  case "$1" in
    list|ls)
      print -r -- "$entries" | cut -f1
      return 0 ;;
  esac

  if [[ -z "$1" ]]; then
    if (( $+commands[fzf] )); then
      sel=$(print -r -- "$entries" | fzf --delimiter=$'\t' --with-nth=1 --height=60% --reverse \
            --header="$base · Enter = wechseln · Esc = abbrechen" \
            --preview='eza -la --color=always {2} 2>/dev/null || ls -la {2}' \
            --preview-window=right:50%) || return 0
      target=${${(ps:\t:)sel}[2]}
    else
      print -r -- "$entries" | cut -f1
      return 0
    fi
  else
    want=${(L)*}
    # 1. exakter Name, 2. Namensanfang, 3. Namensteil
    for l in ${(f)entries}; do
      n=${(L)${(ps:\t:)l}[1]}
      if [[ "$n" == "$want" ]]; then hits=("$l"); break; fi
      [[ "$n" == "$want"* ]] && hits+=("$l")
    done
    if (( ${#hits} == 0 )); then
      for l in ${(f)entries}; do
        n=${(L)${(ps:\t:)l}[1]}
        [[ "$n" == *"$want"* ]] && hits+=("$l")
      done
    fi
    if (( ${#hits} == 0 )); then
      print -u2 "p: '$*' nicht gefunden. Projekte in $base:"
      print -r -- "$entries" | cut -f1 >&2
      return 1
    elif (( ${#hits} > 1 )); then
      print -u2 "p: '$*' ist nicht eindeutig:"
      for l in $hits; do print -u2 -r -- "  ${${(ps:\t:)l}[1]}"; done
      return 1
    fi
    target=${${(ps:\t:)hits[1]}[2]}
  fi

  [[ -n "$target" ]] || return 0
  builtin cd -- "$target"
}

# Tab-Vervollstaendigung (Projektnamen)
_proj() {
  local -a names
  if (( CURRENT == 2 )); then
    names=(${${(f)"$(_proj_entries "$(_proj_base)" 2>/dev/null | cut -f1)"}//:/\\:} list:'Projekte auflisten' help:'Hilfe')
    _describe -t projects 'Projekt' names
  fi
}
(( $+functions[compdef] )) && compdef _proj proj p

alias p=proj
