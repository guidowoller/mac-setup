# Jumphost-Helfer (nur fuer Ghostty gedacht, das fuer ssh auf Uni-Hosts genutzt wird)
#   h <name>      tmux-Session <name> auf dem Jumphost (ssh-Host "uni") anhaengen oder neu anlegen;
#                 neu = in der Session wird `r <host>` getippt (r = Alias auf dep-rsh, nur in interaktiver Shell)
#   h uni         normale Shell-Session "uni" auf dem Jumphost selbst (ohne `r`), wie frueher a.sh
#   h -j <name>   beliebige weitere normale Session <name> auf dem Jumphost (ohne `r`)
#   h             Menue (fzf) mit den Sessions auf dem Jumphost als Tabelle: Enter haengt an, "neue Session" fragt
#                 nach dem Host; ohne fzf/Terminal eine einfache Liste
#   h -l          nur die Liste (tmux ls), ohne Menue
# <host> ist der Name wie getippt, ausser eine Regel ergaenzt eine Subdomain (z. B. cpu001 -> cpu001.<sub>).
# Die Regeln stehen NICHT im Repo, sondern in iCloud: bootstrap/h-rules.txt (Vorlage: config/h-rules.example.txt),
# Zeilenformat `muster|suffix`; im Muster steht # fuer eine Ziffer; die erste passende Regel gilt.
# Tippst du selbst einen Namen mit Punkt (cpu001.sub), wird er unveraendert an `r` gegeben.
# Die Session heisst immer wie der Kurzname (erster Teil vor dem Punkt): tmux behandelt . und : in
# Zielnamen besonders.
# Warum send-keys statt `tmux new-session '...r name'`: r ist ein Alias und in nicht-interaktiven
# Shells unbekannt; ausserdem findet ansible dort das Inventory nicht (dep-ssh scheitert).
# Namen sind auf [A-Za-z0-9_.-] beschraenkt: sie stehen in einem Remote-Befehl.
# Voraussetzung: Host "uni" in ~/.ssh/config (setup.sh aus templates/ssh-uni.conf.tpl).

H_RULES_FILE="${H_RULES:-$HOME/Library/Mobile Documents/com~apple~CloudDocs/bootstrap/h-rules.txt}"

# Name -> Name mit Subdomain laut Regeldatei (ohne passende Regel unveraendert)
_h_expand() {
  local name="$1" line pat suf
  if [[ "$name" == *.* || ! -f "$H_RULES_FILE" ]]; then
    print -r -- "$name"
    return
  fi
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "${line//[[:space:]]/}" || "$line" == \#* || "$line" != *"|"* ]] && continue
    pat=${${line%%|*}//[[:space:]]/}
    suf=${${line#*|}//[[:space:]]/}
    [[ -n "$pat" && -n "$suf" && "$suf" != *[!A-Za-z0-9_.-]* ]] || continue
    [[ "$suf" == .* ]] || suf=".$suf"
    pat=${pat//\#/[0-9]}
    if [[ "$name" == ${~pat} ]]; then
      print -r -- "${name}${suf}"
      return
    fi
  done < "$H_RULES_FILE"
  print -r -- "$name"
}

# Sekunden -> "vor 5 Min." usw.
_h_age() {
  local s=$1
  (( s < 0 )) && s=0
  if (( s < 60 )); then print -r -- "gerade eben"
  elif (( s < 3600 )); then print -r -- "vor $(( s / 60 )) Min."
  elif (( s < 86400 )); then print -r -- "vor $(( s / 3600 )) Std."
  elif (( s < 172800 )); then print -r -- "gestern"
  else print -r -- "vor $(( s / 86400 )) Tagen"
  fi
}

# Menue mit den tmux-Sessions auf dem Jumphost; ruft bei Auswahl h <name> auf
_h_menu() {
  local raw now line name wins att act age st stc sel header
  local rows="" have_uni=0 tab=$'\t' nl=$'\n'
  local -a lines f
  local c_g=$'\e[32m' c_y=$'\e[33m' c_b=$'\e[1;34m' c_d=$'\e[90m' c_n=$'\e[1m' c_0=$'\e[0m'

  raw=$(ssh -o ConnectTimeout=5 uni 'date +%s; tmux list-sessions -F "#{session_name}|#{session_windows}|#{session_attached}|#{session_activity}" 2>/dev/null; true') \
    || { print -u2 "h: Jumphost nicht erreichbar (VPN/Netzwerk?)"; return 1 }
  lines=("${(@f)raw}")
  now=${lines[1]}
  [[ "$now" == <-> ]] || { print -u2 "h: unerwartete Antwort vom Jumphost"; return 1 }

  for line in "${(@)lines[2,-1]}"; do
    f=("${(@s:|:)line}")
    name=${f[1]} wins=${f[2]} att=${f[3]} act=${f[4]}
    [[ -n "$name" && "$wins" == <-> && "$att" == <-> && "$act" == <-> ]] || continue
    [[ "$name" == uni ]] && have_uni=1
    age=$(_h_age $(( now - act )))
    if (( att > 0 )); then st="● verbunden"; stc=$c_g; else st="○ frei"; stc=$c_y; fi
    rows+="${name}${tab}${c_n}${(r:14:)name}${c_0}${c_b}${(l:7:)wins}${c_0}  ${stc}${(r:12:)st}${c_0}  ${c_d}${age}${c_0}${nl}"
  done
  # Die Jumphost-Shell "uni" soll immer waehlbar sein, auch wenn es sie noch nicht gibt
  if (( ! have_uni )); then
    local u_name=uni u_wins="-" u_st="(neu)"
    rows="uni${tab}${c_n}${(r:14:)u_name}${c_0}${c_d}${(l:7:)u_wins}  ${(r:12:)u_st}  Jumphost-Shell${c_0}${nl}${rows}"
  fi
  rows+="__new__${tab}${c_d}+ neue Session ...${c_0}${nl}"

  header=$(printf '%-14s%7s  %-12s  %s' SESSION FENSTER STATUS "LETZTE AKTIVITAET")
  sel=$(print -rn -- "$rows" | fzf --ansi --delimiter=$'\t' --with-nth=2 --no-sort --height=50% --reverse \
        --header="$header" --prompt='Session > ') || return 0
  name=${sel%%$'\t'*}
  [[ -n "$name" ]] || return 0
  if [[ "$name" == __new__ ]]; then
    read -r "name?Host oder Session-Name: " || return 0
    [[ -n "$name" ]] || return 0
  fi
  h "$name"
}

h() {
  local plain=0 name host

  if [[ "$1" == "-j" ]]; then
    plain=1
    shift
  fi
  name="$1"

  if [[ "$name" == -l || "$name" == ls || "$name" == list ]]; then
    ssh uni 'tmux ls'
    return
  fi
  if [[ -z "$name" ]]; then
    if (( $+commands[fzf] )) && [[ -t 0 && -t 1 ]]; then
      _h_menu
    else
      ssh uni 'tmux ls'
    fi
    return
  fi
  if [[ "$name" == *[!A-Za-z0-9_.-]* || "$name" == .* || "$name" == *..* ]]; then
    print -u2 "h: ungueltiger Name '$name' (erlaubt: A-Z a-z 0-9 _ - und Punkte im Hostnamen)"
    return 1
  fi
  [[ "$name" == uni ]] && plain=1

  if (( plain )); then
    # Jumphost selbst: Session anhaengen, sonst neu anlegen (normale Login-Shell, kein `r`)
    if [[ "$name" == *.* ]]; then
      print -u2 "h: Session-Namen fuer den Jumphost ohne Punkt (h -j <name>)"
      return 1
    fi
    ssh -t uni "tmux new-session -A -s '$name'"
  else
    host=$(_h_expand "$name")
    name=${name%%.*}
    ssh -t uni "tmux has-session -t '$name' 2>/dev/null || { tmux new-session -d -s '$name' && tmux send-keys -t '$name' 'r $host' Enter; }; tmux attach -t '$name'"
  fi
}
