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
from contextlib import asynccontextmanager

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
    return {"aps": {"alert": {"title": "Sarah • Information Israël",
        "body": (", ".join(alert["areas"]) + " : " + alert["title"] + ". Consulte les consignes officielles.")[:400]},
        "sound": "default", "interruption-level": "active"},
        "sarahIsraelInfo": True, "source": "oref.org.il", "alertID": alert["id"]}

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

@asynccontextmanager
async def lifespan(app):
    task = asyncio.create_task(monitor())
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
