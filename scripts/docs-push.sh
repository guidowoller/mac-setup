#!/bin/bash
#
# docs-push.sh (Alias: dpush) - lokale Doku-Commits zu EINEM Commit zusammenfassen und pushen
#
#   dpush            fasst alle noch nicht gepushten Commits zu einem zusammen, fragt nach der
#                    Commit-Meldung, holt den Stand vom Server und pusht einmal
#   dpush --check    zeigt nur, was gepusht wuerde (aendert nichts)
#   dpush --abort    bricht einen haengenden Rebase ab (nach einem Konflikt-Abbruch)
#   dpush --help
#
# Hintergrund: GitDoc committet in Doku-Repos alle paar Sekunden lokal, pusht aber nicht (gitdoc.autoPush
# = off). Beim Testen entstehen so viele kleine Commits, die niemand auf dem Server sehen soll.
#
# Sicherheit:
#   - vorher wird ein Sicherungs-Branch dpush-backup/<Zeitstempel> angelegt (die letzten 5 bleiben)
#   - umgeschrieben werden nur Commits, die noch NICHT auf dem Server sind
#   - erst zusammenfassen, dann auf den Server-Stand aufsetzen: ein Konflikt tritt hoechstens
#     einmal pro Datei auf, nicht einmal pro lokalem Commit
#   - bei Konflikten fragt das Skript je Datei: meine Version / Server-Version / selbst mischen
#
# macOS-kompatibel (bash 3.2).

set -u

BACKUP_KEEP=5
TMP_FILES=""
cleanup() { [ -n "$TMP_FILES" ] && rm -f $TMP_FILES; }
trap cleanup EXIT

die() { echo "dpush: $*" >&2; exit 1; }

# ask "Frage"  -> Antwort in $ANSWER (leer bei EOF)
ask() {
    printf '%s ' "$1"
    ANSWER=""
    IFS= read -r ANSWER || ANSWER=""
}

usage() {
    sed -n '3,17p' "$0" | sed 's/^# \{0,1\}//'
}

MODE=push
case "${1:-}" in
    -h|--help) usage; exit 0 ;;
    --check|-n) MODE=check ;;
    --abort) MODE=abort ;;
    "") ;;
    *) die "unbekannte Option '$1' (dpush --help)" ;;
esac

git rev-parse --show-toplevel >/dev/null 2>&1 || die "kein Git-Ordner (erst in das Doku-Repo wechseln, z. B. mit: g docs)"
cd "$(git rev-parse --show-toplevel)" || exit 1
GITDIR=$(git rev-parse --git-dir)

rebase_running() { [ -d "$GITDIR/rebase-merge" ] || [ -d "$GITDIR/rebase-apply" ]; }

if [ "$MODE" = abort ]; then
    if rebase_running; then
        git rebase --abort && echo "dpush: Rebase abgebrochen. Dein Stand ist wieder wie vor dem Rebase."
        exit $?
    fi
    echo "dpush: es laeuft kein Rebase, nichts abzubrechen."
    exit 0
fi

if rebase_running; then
    die "ein frueherer Lauf wurde mitten im Abgleich unterbrochen. Mit 'dpush --abort' zuruecksetzen, dann 'dpush' neu starten."
fi
[ -f "$GITDIR/MERGE_HEAD" ] && die "ein Merge ist unfertig (git merge --abort ausfuehren, dann dpush neu starten)."

BRANCH=$(git symbolic-ref --short -q HEAD) || die "kein Branch ausgecheckt (detached HEAD)."
UPSTREAM=$(git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) \
    || die "Branch '$BRANCH' hat kein Gegenstueck auf dem Server (einmalig: git push -u origin $BRANCH)."

echo "Hole Stand vom Server ..."
git fetch --quiet || die "Server nicht erreichbar (VPN/Netzwerk?). Nichts veraendert."

BASE=$(git merge-base HEAD "$UPSTREAM") || die "kein gemeinsamer Ausgangspunkt mit $UPSTREAM gefunden."
AHEAD=$(git rev-list --count "$BASE"..HEAD)
BEHIND=$(git rev-list --count HEAD.."$UPSTREAM")
DIRTY=$(git status --porcelain)

# --- Nichts Lokales: nur ggf. Server-Stand uebernehmen -----------------------------------------------------
if [ "$AHEAD" -eq 0 ] && [ -z "$DIRTY" ]; then
    if [ "$BEHIND" -gt 0 ]; then
        if [ "$MODE" = check ]; then
            echo "Nichts zu pushen. Der Server hat $BEHIND neue Commit(s) (dpush holt sie)."
            exit 0
        fi
        git merge --ff-only --quiet "$UPSTREAM" || die "Server-Stand konnte nicht uebernommen werden."
        echo "Nichts zu pushen. $BEHIND neue Commit(s) vom Server uebernommen."
    else
        echo "Nichts zu pushen. Alles ist auf dem Stand des Servers."
    fi
    exit 0
fi

# --- Zusammenfassung zeigen -------------------------------------------------------------------------------
echo
echo "Branch: $BRANCH  ->  $UPSTREAM"
echo "Lokale Commits, die noch nicht auf dem Server sind: $AHEAD"
[ "$BEHIND" -gt 0 ] && echo "Neue Commits auf dem Server (werden eingebaut): $BEHIND"
if [ -n "$DIRTY" ]; then
    echo
    echo "Noch nicht eingecheckte Aenderungen (GitDoc hat sie noch nicht committet):"
    echo "$DIRTY" | sed 's/^/   /'
fi
echo
echo "Geaenderte Dateien gegenueber dem Server-Stand:"
git diff --stat "$BASE" | sed 's/^/   /'

# Netto keine Aenderung (z. B. alles wieder zurueckgesetzt) und nichts Unversioniertes
if [ -z "$DIRTY" ] && git diff --quiet "$BASE" HEAD; then
    echo
    echo "Die $AHEAD lokalen Commit(s) enthalten netto keine Aenderung gegenueber dem Server."
    [ "$MODE" = check ] && exit 0
    ask "Lokale Commits verwerfen und auf den Server-Stand setzen? [j/N]"
    case "$ANSWER" in
        j|J|ja|Ja) ;;
        *) echo "Abgebrochen, nichts veraendert."; exit 0 ;;
    esac
    TS=$(date +%Y%m%d-%H%M%S)
    BACKUP="dpush-backup/$TS"
    N=1
    while git show-ref --verify --quiet "refs/heads/$BACKUP"; do N=$((N + 1)); BACKUP="dpush-backup/$TS-$N"; done
    git branch "$BACKUP" || die "Sicherung konnte nicht angelegt werden."
    git reset --hard --quiet "$UPSTREAM" || die "Zuruecksetzen fehlgeschlagen."
    echo "Fertig. Sicherung: $BACKUP"
    exit 0
fi

[ "$MODE" = check ] && { echo; echo "(nur Pruefung, nichts veraendert)"; exit 0; }

# --- Meldung + Bestaetigung -------------------------------------------------------------------------------
echo
ask "Commit-Meldung (leer = abbrechen):"
MSG="$ANSWER"
[ -n "$MSG" ] || { echo "Abgebrochen, nichts veraendert."; exit 0; }
ask "Alles zu EINEM Commit zusammenfassen und pushen? [j/N]"
case "$ANSWER" in
    j|J|ja|Ja) ;;
    *) echo "Abgebrochen, nichts veraendert."; exit 0 ;;
esac

# --- Ausfuehren ---------------------------------------------------------------------------------------------
if [ -n "$DIRTY" ]; then
    git add -A && git commit -q -m "dpush: ungespeicherter Zwischenstand" || die "Zwischenstand konnte nicht eingecheckt werden."
fi

TS=$(date +%Y%m%d-%H%M%S)
BACKUP="dpush-backup/$TS"
N=1
while git show-ref --verify --quiet "refs/heads/$BACKUP"; do N=$((N + 1)); BACKUP="dpush-backup/$TS-$N"; done
git branch "$BACKUP" || die "Sicherung konnte nicht angelegt werden. Nichts weiter veraendert."

# alte Sicherungen aufraeumen (neueste $BACKUP_KEEP bleiben)
git for-each-ref --sort=-creatordate --format='%(refname:short)' 'refs/heads/dpush-backup/' \
    | tail -n +$((BACKUP_KEEP + 1)) | while IFS= read -r old; do git branch -D -q "$old" >/dev/null 2>&1; done

git reset --soft "$BASE" || die "Zusammenfassen fehlgeschlagen (Sicherung: $BACKUP)."
git commit -q -m "$MSG" || {
    git reset --soft "$BACKUP" 2>/dev/null
    die "Commit fehlgeschlagen. Stand wiederhergestellt (Sicherung: $BACKUP)."
}

code_bin() {
    if [ -x "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code" ]; then
        echo "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code"
    elif command -v code >/dev/null 2>&1; then
        echo code
    fi
}

# Konflikte Datei fuer Datei klaeren. Bei einem Rebase ist stage 2 = Server ("ours"), stage 3 = meine Version.
resolve_conflicts() {
    LIST=$(mktemp "${TMPDIR:-/tmp}/dpush.XXXXXX") || return 1
    TMP_FILES="$TMP_FILES $LIST"
    git diff --name-only --diff-filter=U > "$LIST"
    echo
    echo "Der Server hat dieselben Stellen geaendert wie du. Ich frage dich Datei fuer Datei."
    while IFS= read -r f <&3; do
        [ -n "$f" ] || continue
        HAS2=$(git ls-files -u -- "$f" | awk '$3==2' | wc -l | tr -d ' ')
        HAS3=$(git ls-files -u -- "$f" | awk '$3==3' | wc -l | tr -d ' ')
        echo
        echo "Konflikt: $f"
        [ "$HAS2" -eq 0 ] && echo "   (auf dem Server wurde die Datei geloescht, du hast sie geaendert)"
        [ "$HAS3" -eq 0 ] && echo "   (du hast die Datei geloescht, auf dem Server wurde sie geaendert)"
        while :; do
            echo "   m = meine Version behalten      s = Server-Version behalten"
            echo "   e = selbst in VS Code mischen   a = alles abbrechen (dein Stand bleibt erhalten)"
            ask "   Auswahl [m/s/e/a]:"
            case "$ANSWER" in
                m|M)
                    if [ "$HAS3" -eq 1 ]; then git checkout --theirs -- "$f" && git add -- "$f" && break
                    else git rm -q -- "$f" && break; fi
                    echo "   -> hat nicht geklappt, bitte eine andere Auswahl." ;;
                s|S)
                    if [ "$HAS2" -eq 1 ]; then git checkout --ours -- "$f" && git add -- "$f" && break
                    else git rm -q -- "$f" && break; fi
                    echo "   -> hat nicht geklappt, bitte eine andere Auswahl." ;;
                e|E)
                    if [ "$HAS2" -eq 0 ] || [ "$HAS3" -eq 0 ]; then
                        echo "   -> bei geloeschten Dateien bitte m oder s waehlen."
                        continue
                    fi
                    CODE=$(code_bin)
                    [ -n "$CODE" ] || { echo "   -> VS Code ('code') nicht gefunden, bitte m oder s waehlen."; continue; }
                    "$CODE" -- "$f"
                    echo "   In der Datei stehen Markierungen <<<<<<< / ======= / >>>>>>>."
                    echo "   Behalte, was gelten soll, loesche die Markierungen und speichere."
                    while :; do
                        ask "   Fertig? Dann Enter (a = abbrechen):"
                        case "$ANSWER" in a|A) return 1 ;; esac
                        if grep -qE '^(<<<<<<<|=======|>>>>>>>)' "$f"; then
                            echo "   -> in der Datei sind noch Markierungen. Bitte entfernen und speichern."
                        else
                            git add -- "$f" && break 2
                        fi
                    done ;;
                a|A) return 1 ;;
                *) echo "   Bitte m, s, e oder a eingeben." ;;
            esac
        done
    done 3< "$LIST"
    return 0
}

integrate() {
    # Gesammelten Commit auf den aktuellen Server-Stand setzen
    if git rebase --quiet "$UPSTREAM" >/dev/null 2>&1; then
        return 0
    fi
    if ! rebase_running; then
        return 1
    fi
    if ! resolve_conflicts; then
        git rebase --abort >/dev/null 2>&1
        echo
        echo "Abgebrochen. Nichts wurde gepusht. Dein Stand: ein zusammengefasster Commit (Original-Verlauf: Branch $BACKUP)."
        echo "Neuer Versuch jederzeit mit: dpush"
        exit 1
    fi
    GIT_EDITOR=true git rebase --continue >/dev/null 2>&1 || {
        # kann weitere Konflikte haben (mehrere Commits) - bei uns genau einer, trotzdem absichern
        if rebase_running && [ -n "$(git diff --name-only --diff-filter=U)" ]; then
            resolve_conflicts || { git rebase --abort >/dev/null 2>&1; echo "Abgebrochen. Nichts gepusht (Sicherung: $BACKUP)."; exit 1; }
            GIT_EDITOR=true git rebase --continue >/dev/null 2>&1 || { git rebase --abort >/dev/null 2>&1; die "Rebase fehlgeschlagen (Sicherung: $BACKUP)."; }
        else
            git rebase --abort >/dev/null 2>&1
            die "Rebase fehlgeschlagen (Sicherung: $BACKUP)."
        fi
    }
    return 0
}

if [ "$BEHIND" -gt 0 ]; then
    integrate || die "Abgleich mit dem Server fehlgeschlagen (Sicherung: $BACKUP)."
fi

if ! git push --quiet 2>/tmp/dpush-push.$$; then
    # Der Server kann sich zwischenzeitlich bewegt haben: einmal neu abgleichen
    git fetch --quiet 2>/dev/null
    if [ "$(git rev-list --count HEAD.."$UPSTREAM" 2>/dev/null || echo 0)" -gt 0 ]; then
        echo "Der Server hat sich waehrenddessen geaendert, gleiche noch einmal ab ..."
        integrate || die "Abgleich fehlgeschlagen (Sicherung: $BACKUP)."
        git push --quiet 2>/tmp/dpush-push.$$ || { cat /tmp/dpush-push.$$ >&2; rm -f /tmp/dpush-push.$$; die "Push fehlgeschlagen. Dein Stand ist sicher (ein Commit lokal, Sicherung: $BACKUP). Spaeter 'dpush' erneut starten."; }
    else
        cat /tmp/dpush-push.$$ >&2
        rm -f /tmp/dpush-push.$$
        die "Push fehlgeschlagen (Rechte/VPN?). Dein Stand ist sicher (ein Commit lokal, Sicherung: $BACKUP). Spaeter 'dpush' erneut starten."
    fi
fi
rm -f /tmp/dpush-push.$$

echo
echo "Fertig: 1 Commit gepusht (statt $AHEAD lokaler)."
echo "Sicherung des alten Verlaufs: Branch $BACKUP"
echo "  zurueckholen (falls noetig): git reset --hard $BACKUP"
