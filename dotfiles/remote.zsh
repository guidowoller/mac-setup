# Jumphost-Helfer (nur fuer Ghostty gedacht, das fuer ssh auf Uni-Hosts genutzt wird)
#   h <name>      tmux-Session <name> auf dem Jumphost (ssh-Host "uni") anhaengen oder neu anlegen;
#                 neu = in der Session wird `r <host>` getippt (r = Alias auf dep-rsh, nur in interaktiver Shell)
#   h uni         normale Shell-Session "uni" auf dem Jumphost selbst (ohne `r`), wie frueher a.sh
#   h -j <name>   beliebige weitere normale Session <name> auf dem Jumphost (ohne `r`)
#   h             vorhandene Sessions auf dem Jumphost anzeigen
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

h() {
  local plain=0 name host

  if [[ "$1" == "-j" ]]; then
    plain=1
    shift
  fi
  name="$1"

  if [[ -z "$name" ]]; then
    ssh uni 'tmux ls'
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
