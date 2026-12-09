#!/usr/bin/env python3
# /// script
# requires-python = ">=3.10"
# dependencies = [
#     "msal",
#     "requests",
#     "pyobjc-framework-EventKit; sys_platform == 'darwin'",
#     "pyobjc-framework-Cocoa; sys_platform == 'darwin'",
# ]
# ///
"""
Planner-Sync: Spiegelt die Microsoft-Planner-Aufgaben, die DIR zugewiesen sind,
aus den Tenants BDV und DDV (Microsoft Graph: GET /me/planner/tasks) in Apple
Erinnerungen. Läuft wie der Kalender-Sync nur auf dem privaten Mac, stündlich
per launchd (com.guido.plannersync, Wrapper plannersync-run.sh).

Aufruf (immer mit uv):
    uv run --script ~/bin/planner_sync.py login BDV --browser   # einmalig je Tenant
    uv run --script ~/bin/planner_sync.py login DDV --browser
    uv run --script ~/bin/planner_sync.py test                  # nur Planner lesen
    uv run --script ~/bin/planner_sync.py sync --dry-run
    uv run --script ~/bin/planner_sync.py sync

"login" ohne --browser nutzt den Device-Code-Flow; der hing bei Tasks.ReadWrite
in einer Anmeldeschleife, deshalb ist --browser der empfohlene Weg.

Konfiguration: ~/.config/planner-sync/config.json (wird beim ersten Aufruf als
Vorlage angelegt; dort u. a. login_hint je Tenant, Listennamen, "zwei_wege").
Token-Cache je Tenant: ~/.config/planner-sync/token-<LABEL>.json (Rechte 600).
Beides liegt bewusst NICHT im Repo.

Jede gespiegelte Erinnerung trägt in den Notizen einen Marker
    PLANNERID:<LABEL>:<task-id>
Darüber erkennt das Skript bei jedem Lauf, ob die Erinnerung schon existiert.
Erinnerungen ohne diesen Marker werden nie angefasst. Kann ein Tenant nicht
gelesen werden, wird für ihn nichts geändert oder gelöscht.

Mit "zwei_wege": true (braucht Tasks.ReadWrite, also login danach erneut)
wird eine in Erinnerungen abgehakte Aufgabe in Planner auf erledigt gesetzt.

Tags (#_dart, #-bdv, #-ddv): Apples öffentliche EventKit-API kann keine Tags
setzen. Optional ruft das Skript nach Läufen mit neuen Erinnerungen einen
Kurzbefehl auf ("tag_kurzbefehl" in der Config). Ungetestet.
"""

import argparse
import datetime
import json
import os
import subprocess
import sys
from pathlib import Path

import msal
import requests

GRAPH = "https://graph.microsoft.com/v1.0"
CONFIG_DIR = Path.home() / ".config" / "planner-sync"
CONFIG_FILE = CONFIG_DIR / "config.json"
MARKER_PREFIX = "PLANNERID:"

# Öffentliche Client-ID von "Microsoft Graph Command Line Tools" (Microsoft,
# wird u. a. vom Graph-PowerShell-SDK verwendet). Damit braucht es für den
# Test KEINE eigene App-Registrierung. Ob der Tenant die Zustimmung (Consent)
# für Tasks.Read durch normale Benutzer erlaubt, ist genau das, was der Test
# herausfinden soll. Alternativ eine eigene App-ID eintragen.
DEFAULT_CLIENT_ID = "14d82eec-204b-4c2f-b7e8-296a70dab67e"

CONFIG_VORLAGE = {
    "client_id": DEFAULT_CLIENT_ID,
    "zwei_wege": False,
    "erinnerungen_account": "iCloud",
    "tag_kurzbefehl": "",
    "tenants": [
        {
            "label": "BDV",
            "authority": "organizations",
            "login_hint": "",
            "liste": "Planner BDV",
            "tags": ["_dart", "-bdv"],
        },
        {
            "label": "DDV",
            "authority": "organizations",
            "login_hint": "",
            "liste": "Planner DDV",
            "tags": ["_dart", "-ddv"],
        },
    ],
}


# ---------------------------------------------------------------------------
# Konfiguration / Auth
# ---------------------------------------------------------------------------

def lade_config() -> dict:
    if not CONFIG_FILE.exists():
        CONFIG_DIR.mkdir(parents=True, exist_ok=True)
        CONFIG_FILE.write_text(json.dumps(CONFIG_VORLAGE, indent=2, ensure_ascii=False) + "\n")
        print(f"Config-Vorlage angelegt: {CONFIG_FILE}")
        print("Bitte login_hint (deine Mail-Adresse je Tenant) eintragen und erneut aufrufen.")
        sys.exit(2)
    return json.loads(CONFIG_FILE.read_text())


def scopes(cfg: dict) -> list[str]:
    return ["Tasks.ReadWrite"] if cfg.get("zwei_wege") else ["Tasks.Read"]


def tenant_cfg(cfg: dict, label: str) -> dict:
    for t in cfg["tenants"]:
        if t["label"].upper() == label.upper():
            return t
    sys.exit(f"Tenant '{label}' nicht in {CONFIG_FILE}")


def msal_app(cfg: dict, t: dict):
    cache_file = CONFIG_DIR / f"token-{t['label']}.json"
    cache = msal.SerializableTokenCache()
    if cache_file.exists():
        cache.deserialize(cache_file.read_text())
    app = msal.PublicClientApplication(
        cfg.get("client_id") or DEFAULT_CLIENT_ID,
        authority=f"https://login.microsoftonline.com/{t.get('authority') or 'organizations'}",
        token_cache=cache,
    )

    def speichern():
        if cache.has_state_changed:
            cache_file.write_text(cache.serialize())
            os.chmod(cache_file, 0o600)

    return app, speichern


def token_still(cfg: dict, t: dict) -> str | None:
    app, speichern = msal_app(cfg, t)
    accounts = app.get_accounts(username=t.get("login_hint") or None) or app.get_accounts()
    if not accounts:
        return None
    res = app.acquire_token_silent(scopes(cfg), account=accounts[0])
    speichern()
    if res and "access_token" in res:
        return res["access_token"]
    return None


def browser_login(app, t: dict, sc: list[str], port: int) -> dict:
    """Anmeldung per Link (Auth-Code-Flow mit PKCE) statt Device-Code.

    Das Skript gibt einen Link aus, den du in DEM Browser öffnest, in dem der
    passende Tenant angemeldet ist. Microsoft leitet danach auf
    http://localhost:<port> zurück, wo das Skript kurz lauscht.
    """
    from http.server import BaseHTTPRequestHandler, HTTPServer
    from urllib.parse import parse_qs, urlparse
    import warnings
    warnings.filterwarnings("ignore", message="response_mode")

    redirect = f"http://localhost:{port}"
    flow = app.initiate_auth_code_flow(sc, redirect_uri=redirect, login_hint=t.get("login_hint") or None)
    print(f"[{t['label']}] Diesen Link im Browser des Tenants öffnen:\n\n{flow['auth_uri']}\n")
    print(f"Warte auf die Rückmeldung an {redirect} ... (Abbruch mit Ctrl-C)")

    antwort: dict = {}

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            q = parse_qs(urlparse(self.path).query)
            if "code" in q or "error" in q:
                antwort.update({k: v[0] for k, v in q.items()})
                text = "Anmeldung abgeschlossen. Fenster kann geschlossen werden."
            else:
                text = "Warte auf Anmeldung ..."
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.end_headers()
            self.wfile.write(text.encode("utf-8"))

        def log_message(self, *args):
            pass

    srv = HTTPServer(("127.0.0.1", port), Handler)
    while not antwort:
        srv.handle_request()
    srv.server_close()
    return app.acquire_token_by_auth_code_flow(flow, antwort)


def cmd_login(cfg: dict, label: str, browser: bool = False, port: int = 8765) -> int:
    t = tenant_cfg(cfg, label)
    app, speichern = msal_app(cfg, t)
    if browser:
        res = browser_login(app, t, scopes(cfg), port)
    else:
        flow = app.initiate_device_flow(scopes=scopes(cfg))
        if "user_code" not in flow:
            print(f"Device-Flow konnte nicht gestartet werden: {flow.get('error')}: {flow.get('error_description')}")
            return 1
        print(f"[{t['label']}] {flow['message']}")
        if t.get("login_hint"):
            print(f"Bitte mit {t['login_hint']} anmelden.")
        res = app.acquire_token_by_device_flow(flow)
    speichern()
    if "access_token" not in res:
        print(f"\nAnmeldung FEHLGESCHLAGEN: {res.get('error')}")
        print(res.get("error_description", ""))
        print(
            "\nHinweis: AADSTS65001 / 'admin approval required' / 'Need admin approval' heißt,"
            "\ndass der Tenant die Zustimmung für Tasks.Read durch Benutzer nicht erlaubt."
        )
        return 1
    user = (res.get("id_token_claims") or {}).get("preferred_username", "?")
    print(f"\n[{t['label']}] angemeldet als {user}, Scopes: {res.get('scope')}")
    return 0


# ---------------------------------------------------------------------------
# Graph
# ---------------------------------------------------------------------------

def graph_get(token: str, url: str) -> dict:
    r = requests.get(url, headers={"Authorization": f"Bearer {token}"}, timeout=30)
    if r.status_code >= 400:
        raise RuntimeError(f"GET {url} -> HTTP {r.status_code}: {r.text[:300]}")
    return r.json()


def hole_aufgaben(token: str) -> list[dict]:
    """Alle mir zugewiesenen Planner-Aufgaben inkl. Plan-Name und Beschreibung."""
    tasks, url = [], f"{GRAPH}/me/planner/tasks"
    while url:
        data = graph_get(token, url)
        tasks.extend(data.get("value", []))
        url = data.get("@odata.nextLink")

    plaene: dict[str, str] = {}
    for task in tasks:
        pid = task.get("planId")
        if pid and pid not in plaene:
            try:
                plaene[pid] = graph_get(token, f"{GRAPH}/planner/plans/{pid}").get("title", "")
            except RuntimeError as e:
                print(f"  Warnung: Plan {pid} nicht lesbar ({e})")
                plaene[pid] = ""
        task["_plan"] = plaene.get(pid, "")
        task["_beschreibung"] = ""
        if task.get("hasDescription"):
            try:
                det = graph_get(token, f"{GRAPH}/planner/tasks/{task['id']}/details")
                task["_beschreibung"] = (det.get("description") or "").strip()
            except RuntimeError as e:
                print(f"  Warnung: Details zu '{task.get('title')}' nicht lesbar ({e})")
    return tasks


def planner_erledigt_setzen(token: str, task: dict) -> bool:
    r = requests.patch(
        f"{GRAPH}/planner/tasks/{task['id']}",
        headers={
            "Authorization": f"Bearer {token}",
            "If-Match": task.get("@odata.etag", ""),
            "Content-Type": "application/json",
        },
        json={"percentComplete": 100},
        timeout=30,
    )
    if r.status_code >= 400:
        print(f"  FEHLER beim Erledigt-Setzen in Planner: HTTP {r.status_code}: {r.text[:200]}")
        return False
    return True


def faellig_als_datum(task: dict) -> datetime.date | None:
    # Planner liefert dueDateTime als UTC-Zeitpunkt (z. B. 2026-12-15T10:00:00Z).
    # Wir nehmen nur das lokale Datum (ganztägige Fälligkeit, kein Wecker).
    s = task.get("dueDateTime")
    if not s:
        return None
    dt = datetime.datetime.fromisoformat(s.replace("Z", "+00:00"))
    return dt.astimezone().date()


def notiz_text(task: dict, label: str) -> str:
    teile = []
    if task.get("_beschreibung"):
        teile.append(task["_beschreibung"])
        teile.append("")
    if task.get("_plan"):
        teile.append(f"Plan: {task['_plan']}")
    teile.append(f"Quelle: Planner {label}")
    teile.append(f"{MARKER_PREFIX}{label}:{task['id']}")
    return "\n".join(teile)


def cmd_test(cfg: dict) -> int:
    rc = 0
    for t in cfg["tenants"]:
        print(f"\n=== {t['label']} ===")
        token = token_still(cfg, t)
        if not token:
            print(f"Kein gültiges Token - erst 'uv run planner_sync.py login {t['label']}'.")
            rc = 1
            continue
        try:
            tasks = hole_aufgaben(token)
        except RuntimeError as e:
            print(f"Graph-Fehler: {e}")
            rc = 1
            continue
        offen = [x for x in tasks if x.get("percentComplete", 0) < 100]
        print(f"{len(tasks)} zugewiesene Aufgaben, davon {len(offen)} offen")
        for x in tasks:
            status = "erledigt" if x.get("percentComplete", 0) >= 100 else f"{x.get('percentComplete', 0)} %"
            print(f"  - {x.get('title')!r}  Plan: {x['_plan']!r}  fällig: {faellig_als_datum(x)}  ({status})"
                  f"{'  [hat Beschreibung]' if x['_beschreibung'] else ''}")
    return rc


# ---------------------------------------------------------------------------
# Erinnerungen (EventKit) - nur macOS
# ---------------------------------------------------------------------------

def cmd_sync(cfg: dict, dry_run: bool) -> int:
    from EventKit import EKEntityTypeReminder, EKEventStore, EKReminder
    from Foundation import NSDate, NSDateComponents, NSRunLoop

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

    def hole_reminders(cals) -> list:
        res = {"done": False, "items": []}

        def cb2(items):
            res["items"], res["done"] = list(items or []), True

        store.fetchRemindersMatchingPredicate_completion_(store.predicateForRemindersInCalendars_(cals), cb2)
        warte(res)
        return res["items"]

    if dry_run:
        print("=== DRY-RUN: in Erinnerungen und Planner wird nichts geschrieben ===\n")

    zwei_wege = bool(cfg.get("zwei_wege"))
    summe = {"neu": 0, "akt": 0, "erl": 0, "zurueck": 0, "nur_lokal": 0, "del": 0}
    rc = 0

    for t in cfg["tenants"]:
        label = t["label"]
        print(f"\n=== {label} ===")
        liste = finde_liste(t["liste"])
        if liste is None:
            print(f"Liste '{t['liste']}' im Account '{account}' nicht gefunden - bitte in Erinnerungen anlegen.")
            rc = 1
            continue
        token = token_still(cfg, t)
        if not token:
            print(f"Kein gültiges Token - erst 'uv run planner_sync.py login {label}'. Tenant übersprungen.")
            rc = 1
            continue
        try:
            tasks = hole_aufgaben(token)
        except RuntimeError as e:
            # Ohne vollständige Aufgabenliste wird für diesen Tenant nichts
            # geändert und vor allem nichts gelöscht.
            print(f"Graph-Fehler, Tenant übersprungen: {e}")
            rc = 1
            continue
        print(f"{len(tasks)} zugewiesene Aufgaben gelesen")

        # Bestehende gespiegelte Erinnerungen dieses Tenants indizieren
        # (gesucht wird in ALLEN Erinnerungslisten, damit eine verschobene
        # Erinnerung nicht doppelt angelegt wird).
        prefix = f"{MARKER_PREFIX}{label}:"
        bestehende = {}
        for r in hole_reminders(None):
            for zeile in (r.notes() or "").splitlines():
                if zeile.startswith(prefix):
                    bestehende[zeile[len(prefix):].strip()] = r
                    break

        gesehen = set()
        for task in tasks:
            tid = task["id"]
            gesehen.add(tid)
            titel = task.get("title") or "(ohne Titel)"
            p_erledigt = task.get("percentComplete", 0) >= 100
            notiz = notiz_text(task, label)
            faellig = faellig_als_datum(task)
            r = bestehende.get(tid)

            if r is None:
                if p_erledigt:
                    continue
                print(f"[NEU] {titel!r} fällig {faellig}")
                summe["neu"] += 1
                if dry_run:
                    continue
                r = EKReminder.reminderWithEventStore_(store)
                r.setCalendar_(liste)
            else:
                # 2-Wege: in Erinnerungen abgehakt, in Planner noch offen
                if r.isCompleted() and not p_erledigt:
                    if zwei_wege:
                        print(f"[ZURÜCK → Planner erledigt] {titel!r}")
                        summe["zurueck"] += 1
                        if not dry_run:
                            planner_erledigt_setzen(token, task)
                    else:
                        print(f"[IN ERINNERUNGEN ABGEHAKT, Planner offen - 2-Wege aus] {titel!r}")
                        summe["nur_lokal"] += 1
                    continue  # abgehakte Erinnerung bleibt abgehakt

                r_faellig = None
                dc = r.dueDateComponents()
                if dc is not None and dc.year() < 10000:
                    r_faellig = datetime.date(dc.year(), dc.month(), dc.day())
                gleich = (
                    (r.title() or "") == titel
                    and (r.notes() or "") == notiz
                    and r_faellig == faellig
                    and (r.isCompleted() or not p_erledigt)
                )
                if gleich:
                    continue
                if p_erledigt and not r.isCompleted():
                    print(f"[ERLEDIGT in Planner] {titel!r}")
                    summe["erl"] += 1
                else:
                    print(f"[AKTUALISIERT] {titel!r}")
                    summe["akt"] += 1
                if dry_run:
                    continue

            r.setTitle_(titel)
            r.setNotes_(notiz)
            if faellig:
                comps = NSDateComponents.alloc().init()
                comps.setYear_(faellig.year)
                comps.setMonth_(faellig.month)
                comps.setDay_(faellig.day)
                r.setDueDateComponents_(comps)
            else:
                r.setDueDateComponents_(None)
            if p_erledigt:
                r.setCompleted_(True)
            ok, err = store.saveReminder_commit_error_(r, False, None)
            if not ok:
                print(f"  FEHLER beim Speichern: {err}")
                rc = 1

        # Erinnerungen, deren Aufgabe nicht mehr zugewiesen ist (gelöscht,
        # anderer Person zugewiesen) -> entfernen.
        for tid, r in bestehende.items():
            if tid not in gesehen:
                print(f"[ENTFERNT, nicht mehr zugewiesen] {r.title()!r}")
                summe["del"] += 1
                if not dry_run:
                    store.removeReminder_commit_error_(r, False, None)

    if not dry_run:
        ok, err = store.commit_(None)
        if not ok:
            print(f"Fehler beim Commit: {err}")
            return 1

    print(
        f"\nZusammenfassung: {summe['neu']} neu, {summe['akt']} aktualisiert, "
        f"{summe['erl']} als erledigt übernommen, {summe['zurueck']} nach Planner zurück, "
        f"{summe['nur_lokal']} nur in Erinnerungen abgehakt, "
        f"{summe['del']} entfernt."
    )

    kb = (cfg.get("tag_kurzbefehl") or "").strip()
    if kb and summe["neu"] > 0 and not dry_run:
        print(f"Starte Kurzbefehl '{kb}' für die Tags ...")
        p = subprocess.run(["shortcuts", "run", kb], capture_output=True, text=True)
        if p.returncode != 0:
            print(f"Kurzbefehl fehlgeschlagen (rc={p.returncode}): {p.stderr.strip()}")
    return rc


def main() -> int:
    ap = argparse.ArgumentParser(description="Planner → Apple Erinnerungen (Test)")
    sub = ap.add_subparsers(dest="cmd", required=True)
    p_login = sub.add_parser("login", help="Device-Code-Anmeldung für einen Tenant")
    p_login.add_argument("label", help="z. B. BDV oder DDV")
    p_login.add_argument("--browser", action="store_true",
                         help="Anmeldung per Link statt Device-Code (Rückleitung auf localhost)")
    p_login.add_argument("--port", type=int, default=8765)
    sub.add_parser("test", help="Nur Planner lesen und anzeigen")
    p_sync = sub.add_parser("sync", help="In Erinnerungen spiegeln")
    p_sync.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    cfg = lade_config()
    if args.cmd == "login":
        return cmd_login(cfg, args.label, args.browser, args.port)
    if args.cmd == "test":
        return cmd_test(cfg)
    return cmd_sync(cfg, args.dry_run)


if __name__ == "__main__":
    sys.exit(main())
