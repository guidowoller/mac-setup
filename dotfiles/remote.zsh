# Jumphost-Helfer (nur fuer Ghostty gedacht, das fuer ssh auf Uni-Hosts genutzt wird)
#   h <name>   tmux-Session <name> auf dem Jumphost (ssh-Host "uni") anhaengen oder neu anlegen;
#              neu = in der Session wird `r <name>` getippt (r = Alias auf dep-rsh, nur in interaktiver Shell)
#   h          vorhandene Sessions auf dem Jumphost anzeigen
# Warum send-keys statt `tmux new-session '...r name'`: r ist ein Alias und in nicht-interaktiven
# Shells unbekannt; ausserdem findet ansible dort das Inventory nicht (dep-ssh scheitert).
# Der Session-Name ist auf [A-Za-z0-9_-] beschraenkt: er steckt in einem Remote-Befehl, und tmux
# behandelt . und : in Zielnamen besonders (Hostnamen daher ohne Domain, z. B. genu).
# Voraussetzung: Host "uni" in ~/.ssh/config (setup.sh aus templates/ssh-uni.conf.tpl).

h() {
  if [[ -z "$1" ]]; then
    ssh uni 'tmux ls'
    return
  fi
  if [[ "$1" == *[!A-Za-z0-9_-]* ]]; then
    print -u2 "h: ungueltiger Session-Name '$1' (erlaubt: A-Z a-z 0-9 _ -; Hostname ohne Domain)"
    return 1
  fi
  ssh -t uni "tmux has-session -t '$1' 2>/dev/null || { tmux new-session -d -s '$1' && tmux send-keys -t '$1' 'r $1' Enter; }; tmux attach -t '$1'"
}
