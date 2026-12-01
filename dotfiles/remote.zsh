# Jumphost-Helfer (nur fuer Ghostty gedacht, das fuer ssh auf Uni-Hosts genutzt wird)
#   h <name>      tmux-Session <name> auf dem Jumphost (ssh-Host "uni") anhaengen oder neu anlegen;
#                 neu = in der Session wird `r <name>` getippt (r = Alias auf dep-rsh, nur in interaktiver Shell)
#   h uni         normale Shell-Session "uni" auf dem Jumphost selbst (ohne `r`), wie frueher a.sh
#   h -j <name>   beliebige weitere normale Session <name> auf dem Jumphost (ohne `r`)
#   h             vorhandene Sessions auf dem Jumphost anzeigen
# Warum send-keys statt `tmux new-session '...r name'`: r ist ein Alias und in nicht-interaktiven
# Shells unbekannt; ausserdem findet ansible dort das Inventory nicht (dep-ssh scheitert).
# Der Session-Name ist auf [A-Za-z0-9_-] beschraenkt: er steckt in einem Remote-Befehl, und tmux
# behandelt . und : in Zielnamen besonders (Hostnamen daher ohne Domain, z. B. genu).
# Voraussetzung: Host "uni" in ~/.ssh/config (setup.sh aus templates/ssh-uni.conf.tpl).

h() {
  local plain=0 name

  if [[ "$1" == "-j" ]]; then
    plain=1
    shift
  fi
  name="$1"

  if [[ -z "$name" ]]; then
    ssh uni 'tmux ls'
    return
  fi
  if [[ "$name" == *[!A-Za-z0-9_-]* ]]; then
    print -u2 "h: ungueltiger Session-Name '$name' (erlaubt: A-Z a-z 0-9 _ -; Hostname ohne Domain)"
    return 1
  fi
  [[ "$name" == uni ]] && plain=1

  if (( plain )); then
    # Jumphost selbst: Session anhaengen, sonst neu anlegen (normale Login-Shell, kein `r`)
    ssh -t uni "tmux new-session -A -s '$name'"
  else
    ssh -t uni "tmux has-session -t '$name' 2>/dev/null || { tmux new-session -d -s '$name' && tmux send-keys -t '$name' 'r $name' Enter; }; tmux attach -t '$name'"
  fi
}
