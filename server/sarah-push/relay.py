"""Personal, opt-in informational relay. NOT an official emergency warning service."""
import asyncio
import hashlib
import hmac
import json
import os
import pathlib
import re
import sqlite3
import time
import uuid
from contextlib import asynccontextmanager
from datetime import datetime
import socketio

import httpx
import jwt
from fastapi import FastAPI, Header, HTTPException
from pydantic import BaseModel

DB = pathlib.Path(os.environ.get("SARAH_STATE", "./state/relay.sqlite3"))
SOURCE = "https://www.oref.org.il/WarningMessages/alert/alerts.json"

def parse_feed(body: bytes, now: float):
    content = body.decode("utf-8-sig").strip()
    if not content:
        return []
    raw = json.loads(content)
    rows = raw if isinstance(raw, list) else [raw]
    output = []
    for row in rows:
        if not isinstance(row, dict):
            raise ValueError("invalid row")
        areas = row.get("data")
        if isinstance(areas, str):
            areas = [areas]
        title, desc = row.get("title"), row.get("desc")
        cat = row.get("cat", row.get("category"))
        if (not isinstance(areas, list) or not areas or not all(isinstance(x, str) and x.strip() for x in areas)
                or not isinstance(title, str) or not title.strip() or not isinstance(desc, str)):
            raise ValueError("invalid alert fields")
        category = int(cat)
        if "בדיקה" in title + desc or "test" in title.lower():
            continue
        stamp = row.get("alertStartTime")
        identity = row.get("id") or stamp
        if not identity:
            raise ValueError("no event identity")
        if stamp is not None and abs(now - float(stamp)) > 180:
            raise ValueError("stale event")
        areas = sorted(set(x.strip() for x in areas))
        key = hashlib.sha256(json.dumps([str(identity), category, areas], ensure_ascii=False).encode()).hexdigest()
        output.append(dict(id=key, title=title, description=desc, areas=areas, category=category))
    return output

def db():
    DB.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    conn = sqlite3.connect(DB)
    os.chmod(DB, 0o600)
    conn.execute("CREATE TABLE IF NOT EXISTS device (singleton INTEGER PRIMARY KEY CHECK(singleton=1), token TEXT NOT NULL, israel INTEGER NOT NULL)")
    conn.execute("CREATE TABLE IF NOT EXISTS seen (id TEXT PRIMARY KEY, ts REAL)")
    return conn

def authorize(value):
    secret = os.environ.get("SARAH_RELAY_SECRET", "")
    if len(secret) < 32 or not hmac.compare_digest(value or "", "Bearer " + secret):
        raise HTTPException(401, "Not authorized")

class Device(BaseModel):
    token: str
    israel: bool = False

def device():
    with db() as c:
        return c.execute("SELECT token, israel FROM device WHERE singleton=1").fetchone()

def payload_for_alert(alert):
    source = alert.get("source", "oref.org.il")
    kind = alert.get("type", "information")
    cities = alert["areas"]
    title = alert["title"] or ""
    body = (", ".join(cities) + " : " + title)[:400]
    return {"aps": {"alert": {"title": "Local Agent · Yoan", "body": body},
        "sound": "default", "interruption-level": "active"},
        "sarahIsraelInfo": True, "source": source, "alertID": alert["id"],
        "areas": cities, "alertTitle": title, "instructions": alert.get("description", "")[:600],
        "receivedAt": alert.get("receivedAt", time.time()), "alertType": kind}

def payload_for_test(stamp, event_id):
    return {"aps": {"alert": {"title": "Local Agent · TEST Yoan",
        "body": "SIMULATION / TEST / תרגיל בלבד — Netanya. Aucun danger réel / No real danger."},
        "sound": "default", "interruption-level": "active"},
        "yoanSimulation": True, "alertID": event_id, "scheduledAt": stamp, "source": "remote-test"}

def parse_siren_event(row, now):
    if not isinstance(row, dict) or row.get("isTest") is True:
        return None
    kind = row.get("type")
    allowed = {"missiles", "general", "hostileAircraftIntrusion", "earthQuake", "radiologicalEvent", "tsunami", "hazardousMaterials", "terroristInfiltration", "newsFlash", "endAlert"}
    cities = row.get("cities")
    identity = row.get("id")
    stamp = row.get("receivedAt")
    if kind not in allowed or not isinstance(cities, list) or not cities or not all(isinstance(x, str) and x.strip() for x in cities) or not isinstance(identity, str) or not identity or not isinstance(stamp, str):
        return None
    try:
        dt = datetime.fromisoformat(stamp.replace("Z", "+00:00"))
        if dt.tzinfo is None:
            return None
        timestamp = dt.timestamp()
    except ValueError:
        return None
    if not -15 <= now - timestamp <= 120:
        return None
    return {"id": identity, "type": kind, "areas": list(dict.fromkeys(cities)),
            "title": row.get("title") if isinstance(row.get("title"), str) else "",
            "description": row.get("instructions") if isinstance(row.get("instructions"), str) else "",
            "receivedAt": timestamp, "source": "Pikoud HaOref via Siren"}

def payload_for_watch(now):
    return {"aps": {"alert": {"title": "Sarah • Translate Live",
        "body": "Ta montre attend l’iPhone. Touche pour reprendre la traduction."},
        "sound": "default", "interruption-level": "active"},
        "watchTranslation": True, "requestedAt": now}

async def push(token, payload, collapse, ttl=30):
    key = pathlib.Path(os.environ["APNS_KEY_PATH"]).read_text()
    auth = jwt.encode({"iss": os.environ["APNS_TEAM_ID"], "iat": int(time.time())},
                      key, algorithm="ES256", headers={"kid": os.environ["APNS_KEY_ID"]})
    host = "api.push.apple.com" if os.environ.get("APNS_ENV") == "production" else "api.sandbox.push.apple.com"
    headers = {"authorization": "bearer " + auth, "apns-topic": os.environ["APNS_TOPIC"],
               "apns-push-type": "alert", "apns-priority": "10",
               "apns-expiration": str(int(time.time()) + ttl), "apns-collapse-id": collapse[:64]}
    async with httpx.AsyncClient(http2=True, timeout=10) as client:
        response = await client.post("https://" + host + "/3/device/" + token, json=payload, headers=headers)
    if response.status_code == 410:
        with db() as c:
            c.execute("DELETE FROM device WHERE token=?", (token,))
    return response.status_code == 200

health = {"feed": "not_configured", "last_success": None}
last_watch = 0.0
watch_lock = asyncio.Lock()

async def monitor():
    # Do not poll an undocumented endpoint unless operator has verified permission and reliability.
    if os.environ.get("SARAH_ENABLE_OREF_FEED") != "1":
        return
    async with httpx.AsyncClient(timeout=8, follow_redirects=False) as client:
        while True:
            try:
                current = device()
                if current and current[1]:
                    response = await client.get(SOURCE, headers={"Referer": "https://www.oref.org.il/",
                        "X-Requested-With": "XMLHttpRequest", "Accept": "application/json"})
                    if response.status_code != 200:
                        raise ValueError("feed unavailable")
                    alerts = parse_feed(response.content, time.time())
                    health.update(feed="reachable", last_success=time.time())
                    for alert in alerts:
                        with db() as c:
                            known = c.execute("SELECT 1 FROM seen WHERE id=?", (alert["id"],)).fetchone()
                        if not known and await push(current[0], payload_for_alert(alert), alert["id"]):
                            with db() as c:
                                c.execute("INSERT OR IGNORE INTO seen VALUES (?,?)", (alert["id"], time.time()))
                    with db() as c:
                        c.execute("DELETE FROM seen WHERE ts < ?", (time.time()-7*86400,))
                else:
                    health.update(feed="not_subscribed")
            except Exception:
                # A failed/blocked feed never becomes an all-clear.
                health.update(feed="unavailable")
            await asyncio.sleep(10)

async def monitor_siren():
    key = os.environ.get("SIREN_API_KEY", "")
    if not key:
        health.update(feed="siren_key_missing")
        return
    sio = socketio.AsyncClient(reconnection=False, logger=False, engineio_logger=False)

    @sio.event
    async def connect():
        health.update(feed="siren_connected", last_success=time.time())

    @sio.event
    async def disconnect(*args):
        health.update(feed="siren_disconnected")

    @sio.on("alert")
    async def on_alert(rows):
        if not isinstance(rows, list):
            return
        health.update(feed="siren_connected", last_success=time.time())
        for row in rows:
            alert = parse_siren_event(row, time.time())
            if not alert:
                continue
            current = device()
            if not current or not current[1]:
                continue
            with db() as c:
                known = c.execute("SELECT 1 FROM seen WHERE id=?", (alert["id"],)).fetchone()
            if not known and await push(current[0], payload_for_alert(alert), alert["id"]):
                with db() as c:
                    c.execute("INSERT OR IGNORE INTO seen VALUES (?,?)", (alert["id"], time.time()))
                    c.execute("DELETE FROM seen WHERE ts < ?", (time.time()-7*86400,))

    delay = 5
    while True:
        try:
            await sio.connect("https://api.siren.co.il", auth={"apiKey": key}, transports=["websocket"], wait_timeout=12)
            delay = 5
            await sio.wait()
        except asyncio.CancelledError:
            if sio.connected:
                await sio.disconnect()
            raise
        except Exception:
            health.update(feed="siren_unavailable")
        await asyncio.sleep(delay)
        delay = min(300, delay * 2)

@asynccontextmanager
async def lifespan(app):
    task = asyncio.create_task(monitor_siren() if os.environ.get("SARAH_ALERT_PROVIDER") == "siren" else monitor())
    try:
        yield
    finally:
        task.cancel()
        await asyncio.gather(task, return_exceptions=True)

app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)

@app.post("/v1/device")
async def enroll(data: Device, authorization: str = Header(default="")):
    authorize(authorization)
    if not re.fullmatch(r"[a-fA-F0-9]{32,512}", data.token):
        raise HTTPException(400, "Invalid APNs device token")
    with db() as c:
        c.execute("INSERT OR REPLACE INTO device VALUES (1, ?, ?)", (data.token, int(data.israel)))
    return {"registered": True, "feed": health["feed"]}

@app.post("/v1/watch-start")
async def watch_start(authorization: str = Header(default="")):
    global last_watch
    authorize(authorization)
    async with watch_lock:
        current = device()
        if not current:
            raise HTTPException(409, "iPhone not enrolled")
        now = time.time()
        if now - last_watch < 30:
            return {"accepted": True, "duplicate": True}
        if not await push(current[0], payload_for_watch(now), "sarah-watch-start"):
            raise HTTPException(503, "APNs did not accept the notification")
        last_watch = now
        return {"accepted": True}

@app.get("/v1/status")
async def status(authorization: str = Header(default="")):
    authorize(authorization)
    return {**health, "registered": bool(device()), "not_official": True}


# Explicit opt-in test, separate from the real feed and with ordinary interruption level.
pending_test = None
last_test = 0.0
test_lock = asyncio.Lock()

@app.post("/v1/test-alert")
async def schedule_test(authorization: str = Header(default="")):
    global pending_test, last_test
    authorize(authorization)
    async with test_lock:
        current = device()
        if not current:
            raise HTTPException(409, "iPhone not enrolled")
        now = time.time()
        if now - last_test < 120 or (pending_test and not pending_test.done()):
            raise HTTPException(429, "Wait before requesting another test")
        token = current[0]
        event_id = "test-" + str(uuid.uuid4())
        async def deliver():
            await asyncio.sleep(60)
            enrolled = device()
            if enrolled and enrolled[0] == token:
                try:
                    health["last_test_accepted_by_apns"] = bool(await push(token, payload_for_test(time.time(), event_id), "yoan-test", ttl=60))
                except Exception:
                    health["last_test_accepted_by_apns"] = False
        last_test = now
        pending_test = asyncio.create_task(deliver())
        return {"scheduled": True, "delaySeconds": 60, "test": True}
