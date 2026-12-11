#!/usr/bin/env python3
# /// script
# requires-python = ">=3.10"
# dependencies = [
#     "requests",
#     "pyobjc-framework-EventKit; sys_platform == 'darwin'",
#     "pyobjc-framework-Cocoa; sys_platform == 'darwin'",
# ]
# ///
"""
GitLab-Sync: Uni-GitLab -> Apple Erinnerungen. Läuft vorerst nur auf dem
privaten Mac, stündlich per launchd (com.guido.gitlabsync, Wrapper
gitlabsync-run.sh), wie Kalender- und Planner-Sync.

Spiegelt aus dem Uni-GitLab
  - offene Issues, die DIR zugewiesen sind  -> Liste "Uni Issues"
  - deine offenen GitLab-To-Dos             -> Liste "Uni ToDos"
in Apple Erinnerungen.

Aufruf (mit uv):
    uv run --script ~/bin/gitlab_sync.py test            # nur GitLab lesen
    uv run --script ~/bin/gitlab_sync.py sync --dry-run
    uv run --script ~/bin/gitlab_sync.py sync

Konfiguration: ~/.config/gitlab-sync/config.json (Vorlage wird beim ersten
Aufruf angelegt; dort die GitLab-Adresse eintragen).
Token: im macOS-Schlüsselbund, NICHT in einer Datei:
    security add-generic-password -s gitlab-sync -a "$USER" -w
(fragt das Token verdeckt ab).

Token: Fine-grained Personal Access Token, Rechte im Reiter "User":
Work Item: Read (für GET /issues), Todo: Read, Todo: Update (Rückrichtung).

Rückrichtung (nur mit "zwei_wege": true):
  - To-Do in Erinnerungen abgehakt  -> To-Do in GitLab auf "erledigt"
  - Issue in Erinnerungen abgehakt  -> in GitLab passiert NICHTS (bewusst)
Ist ein Issue geschlossen / nicht mehr zugewiesen oder ein To-Do in GitLab
erledigt, wird die Erinnerung abgehakt (nicht gelöscht).

Marker in den Notizen: GITLABID:issue:<id> bzw. GITLABID:todo:<id>.
Erinnerungen ohne Marker werden nie angefasst. Schlägt das Lesen aus GitLab
fehl, wird in diesem Lauf nichts geändert.
"""

import argparse
import datetime
import json
import subprocess
import sys
from pathlib import Path

import requests

CONFIG_DIR = Path.home() / ".config" / "gitlab-sync"
CONFIG_FILE = CONFIG_DIR / "config.json"
MARKER_PREFIX = "GITLABID:"

CONFIG_VORLAGE = {
    "gitlab_url": "https://gitlab.example.org",
    "keychain_service": "gitlab-sync",
    "erinnerungen_account": "iCloud",
    "liste_issues": "Uni Issues",
    "liste_todos": "Uni ToDos",
    "zwei_wege": False,
    # To-Dos vom Typ "assigned" (dir wurde ein Issue/MR zugewiesen) überspringen,
    # weil zugewiesene Issues schon in der Issue-Liste stehen. Sonst doppelt.
    "todos_assigned_ueberspringen": True,
}

AKTIONEN = {
    "assigned": "Zugewiesen",
    "mentioned": "Erwähnt",
    "directly_addressed": "Angesprochen",
    "review_requested": "Review",
    "approval_required": "Freigabe",
    "build_failed": "Pipeline fehlgeschlagen",
    "marked": "Markiert",
    "unmergeable": "Nicht mergebar",
    "member_access_requested": "Zugriffsanfrage",
}


# ---------------------------------------------------------------------------
# Konfiguration / Token
# ---------------------------------------------------------------------------

def lade_config() -> dict:
    if not CONFIG_FILE.exists():
        CONFIG_DIR.mkdir(parents=True, exist_ok=True)
        CONFIG_FILE.write_text(json.dumps(CONFIG_VORLAGE, indent=2, ensure_ascii=False) + "\n")
        print(f"Config-Vorlage angelegt: {CONFIG_FILE}")
        print("Bitte gitlab_url eintragen und erneut aufrufen.")
        sys.exit(2)
    cfg = dict(CONFIG_VORLAGE)
    cfg.update(json.loads(CONFIG_FILE.read_text()))
    if "example.org" in cfg["gitlab_url"]:
        sys.exit(f"gitlab_url in {CONFIG_FILE} ist noch die Vorlage.")
    return cfg


def hole_token(cfg: dict) -> str:
    p = subprocess.run(
        ["security", "find-generic-password", "-s", cfg["keychain_service"], "-w"],
        capture_output=True, text=True,
    )
    if p.returncode != 0 or not p.stdout.strip():
        sys.exit(
            f"Kein Token im Schlüsselbund (Dienst '{cfg['keychain_service']}'). Anlegen mit:\n"
            f"  security add-generic-password -s {cfg['keychain_service']} -a \"$USER\" -w"
        )
    return p.stdout.strip()


# ---------------------------------------------------------------------------
# GitLab
# ---------------------------------------------------------------------------

class GitLab:
    def __init__(self, cfg: dict, token: str):
        self.base = cfg["gitlab_url"].rstrip("/") + "/api/v4"
        self.s = requests.Session()
        self.s.headers["PRIVATE-TOKEN"] = token

    def get_alle(self, pfad: str, params: dict) -> list:
        items, page = [], 1
        while page:
            r = self.s.get(f"{self.base}{pfad}", params={**params, "per_page": 100, "page": page}, timeout=30)
            if r.status_code >= 400:
                raise RuntimeError(f"GET {pfad} -> HTTP {r.status_code}: {r.text[:200]}")
            items.extend(r.json())
            nxt = r.headers.get("X-Next-Page", "")
            page = int(nxt) if nxt.strip() else 0
        return items

    def todo_erledigt(self, todo_id: int) -> bool:
        r = self.s.post(f"{self.base}/todos/{todo_id}/mark_as_done", timeout=30)
        if r.status_code >= 400:
            print(f"  FEHLER beim Erledigt-Setzen des To-Dos: HTTP {r.status_code}: {r.text[:200]}")
            if r.status_code == 403:
                print("  (Hinweis: dafür braucht das Token den Scope 'api', 'read_api' reicht nicht.)")
            return False
        return True


def datum(s: str | None) -> datetime.date | None:
    if not s:
        return None
    try:
        return datetime.date.fromisoformat(s[:10])
    except ValueError:
        return None


def soll_eintraege(gl: GitLab, cfg: dict) -> dict:
    """key -> dict(titel, notiz, faellig, url, art, remote_id)"""
    soll = {}

    for i in gl.get_alle("/issues", {"scope": "assigned_to_me", "state": "opened"}):
        ref = (i.get("references") or {}).get("full", f"#{i.get('iid')}")
        teile = []
        if i.get("labels"):
            teile.append("Labels: " + ", ".join(i["labels"]))
        if i.get("milestone"):
            teile.append(f"Meilenstein: {i['milestone'].get('title', '')}")
        teile += [f"Issue: {ref}", i.get("web_url", "")]
        key = f"issue:{i['id']}"
        teile.append(f"{MARKER_PREFIX}{key}")
        soll[key] = {
            "titel": i.get("title") or "(ohne Titel)",
            "notiz": "\n".join(teile),
            "faellig": datum(i.get("due_date")),
            "url": i.get("web_url"),
            "art": "issue",
            "remote_id": i["id"],
        }

    for t in gl.get_alle("/todos", {"state": "pending"}):
        aktion = t.get("action_name", "")
        if aktion == "assigned" and cfg.get("todos_assigned_ueberspringen", True):
            continue
        target = t.get("target") or {}
        ziel_titel = target.get("title") or t.get("body") or "(ohne Titel)"
        projekt = (t.get("project") or {}).get("path_with_namespace", "")
        typ = t.get("target_type", "")
        key = f"todo:{t['id']}"
        teile = [
            f"{AKTIONEN.get(aktion, aktion)} von {(t.get('author') or {}).get('name', '?')}",
            f"{typ} in {projekt}" if projekt else typ,
            t.get("target_url", ""),
            f"{MARKER_PREFIX}{key}",
        ]
        soll[key] = {
            "titel": f"{AKTIONEN.get(aktion, aktion)}: {ziel_titel}",
            "notiz": "\n".join(x for x in teile if x),
            "faellig": datum(target.get("due_date")),
            "url": t.get("target_url"),
            "art": "todo",
            "remote_id": t["id"],
        }
    return soll


def cmd_test(cfg: dict) -> int:
    gl = GitLab(cfg, hole_token(cfg))
    try:
        soll = soll_eintraege(gl, cfg)
    except RuntimeError as e:
        print(f"GitLab-Fehler: {e}")
        return 1
    issues = [v for v in soll.values() if v["art"] == "issue"]
    todos = [v for v in soll.values() if v["art"] == "todo"]
    print(f"{len(issues)} offene, dir zugewiesene Issues:")
    for v in issues:
        print(f"  - {v['titel']!r}  fällig: {v['faellig']}")
    print(f"\n{len(todos)} offene To-Dos"
          f"{' (ohne Typ assigned)' if cfg.get('todos_assigned_ueberspringen', True) else ''}:")
    for v in todos:
        print(f"  - {v['titel']!r}  fällig: {v['faellig']}")
    return 0


# ---------------------------------------------------------------------------
# Erinnerungen (EventKit) - nur macOS
# ---------------------------------------------------------------------------

def cmd_sync(cfg: dict, dry_run: bool) -> int:
    from EventKit import EKEntityTypeReminder, EKEventStore, EKReminder
    from Foundation import NSDate, NSDateComponents, NSRunLoop, NSURL

    gl = GitLab(cfg, hole_token(cfg))
    try:
        soll = soll_eintraege(gl, cfg)
    except RuntimeError as e:
        print(f"GitLab-Fehler, nichts geändert: {e}")
        return 1

    def warte(flag: dict):
        while not flag["done"]:
            NSRunLoop.currentRunLoop().runUntilDate_(NSDate.dateWithTimeIntervalSinceNow_(0.1))

    store = EKEventStore.alloc().init()
    st = {"done": False, "ok": False}

    def cb(granted, error):
        st["ok"], st["done"] = granted, True

    if hasattr(store, "requestFullAccessToRemindersWithCompletion_"):
        store.requestFullAccessToRemindersWithCompletion_(cb)
    else:
        store.requestAccessToEntityType_completion_(EKEntityTypeReminder, cb)
    warte(st)
    if not st["ok"]:
        print("Kein Zugriff auf Erinnerungen - Systemeinstellungen > Datenschutz > Erinnerungen prüfen.")
        return 1

    account = cfg.get("erinnerungen_account", "iCloud")

    def finde_liste(titel: str):
        for cal in store.calendarsForEntityType_(EKEntityTypeReminder):
            src = cal.source()
            if src is not None and (src.title() or "").strip() == account and (cal.title() or "").strip() == titel:
                return cal
        return None

    listen = {"issue": finde_liste(cfg["liste_issues"]), "todo": finde_liste(cfg["liste_todos"])}
    for art, cal in listen.items():
        if cal is None:
            name = cfg["liste_issues"] if art == "issue" else cfg["liste_todos"]
            print(f"Liste '{name}' im Account '{account}' nicht gefunden - bitte in Erinnerungen anlegen.")
            return 1

    res = {"done": False, "items": []}

    def cb2(items):
        res["items"], res["done"] = list(items or []), True

    store.fetchRemindersMatchingPredicate_completion_(store.predicateForRemindersInCalendars_(None), cb2)
    warte(res)

    bestehende = {}
    for r in res["items"]:
        for zeile in (r.notes() or "").splitlines():
            if zeile.startswith(MARKER_PREFIX):
                bestehende[zeile[len(MARKER_PREFIX):].strip()] = r
                break

    if dry_run:
        print("=== DRY-RUN: in Erinnerungen und GitLab wird nichts geschrieben ===\n")

    zwei_wege = bool(cfg.get("zwei_wege"))
    summe = {"neu": 0, "akt": 0, "erl": 0, "zurueck": 0, "nur_lokal": 0}
    rc = 0

    def speichern(r):
        nonlocal rc
        ok, err = store.saveReminder_commit_error_(r, False, None)
        if not ok:
            print(f"  FEHLER beim Speichern: {err}")
            rc = 1

    for key, v in soll.items():
        r = bestehende.get(key)
        if r is None:
            print(f"[NEU] {v['titel']!r}")
            summe["neu"] += 1
            if dry_run:
                continue
            r = EKReminder.reminderWithEventStore_(store)
            r.setCalendar_(listen[v["art"]])
        else:
            if r.isCompleted():
                # In Erinnerungen abgehakt, in GitLab noch offen
                if v["art"] == "todo" and zwei_wege:
                    print(f"[ZURÜCK → GitLab-To-Do erledigt] {v['titel']!r}")
                    summe["zurueck"] += 1
                    if not dry_run:
                        gl.todo_erledigt(v["remote_id"])
                else:
                    print(f"[IN ERINNERUNGEN ABGEHAKT, GitLab offen] {v['titel']!r}")
                    summe["nur_lokal"] += 1
                continue
            dc = r.dueDateComponents()
            r_faellig = datetime.date(dc.year(), dc.month(), dc.day()) if dc is not None and dc.year() < 10000 else None
            url_alt = r.URL().absoluteString() if r.URL() is not None else None
            if (r.title() or "") == v["titel"] and (r.notes() or "") == v["notiz"] \
                    and r_faellig == v["faellig"] and url_alt == v["url"]:
                continue
            print(f"[AKTUALISIERT] {v['titel']!r}")
            summe["akt"] += 1
            if dry_run:
                continue

        r.setTitle_(v["titel"])
        r.setNotes_(v["notiz"])
        if v["url"]:
            r.setURL_(NSURL.URLWithString_(v["url"]))
        if v["faellig"]:
            comps = NSDateComponents.alloc().init()
            comps.setYear_(v["faellig"].year)
            comps.setMonth_(v["faellig"].month)
            comps.setDay_(v["faellig"].day)
            r.setDueDateComponents_(comps)
        else:
            r.setDueDateComponents_(None)
        speichern(r)

    # In GitLab erledigt / geschlossen / nicht mehr zugewiesen -> abhaken
    for key, r in bestehende.items():
        if key in soll or r.isCompleted():
            continue
        if not (key.startswith("issue:") or key.startswith("todo:")):
            continue
        print(f"[IN GITLAB ERLEDIGT → abgehakt] {r.title()!r}")
        summe["erl"] += 1
        if not dry_run:
            r.setCompleted_(True)
            speichern(r)

    if not dry_run:
        ok, err = store.commit_(None)
        if not ok:
            print(f"Fehler beim Commit: {err}")
            return 1

    print(
        f"\nZusammenfassung: {summe['neu']} neu, {summe['akt']} aktualisiert, "
        f"{summe['erl']} als erledigt übernommen, {summe['zurueck']} nach GitLab zurück, "
        f"{summe['nur_lokal']} nur in Erinnerungen abgehakt."
    )
    return rc


def main() -> int:
    ap = argparse.ArgumentParser(description="GitLab-Issues/To-Dos → Apple Erinnerungen (Test)")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("test", help="Nur GitLab lesen und anzeigen")
    p_sync = sub.add_parser("sync", help="In Erinnerungen spiegeln")
    p_sync.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()
    cfg = lade_config()
    return cmd_test(cfg) if args.cmd == "test" else cmd_sync(cfg, args.dry_run)


if __name__ == "__main__":
    sys.exit(main())
