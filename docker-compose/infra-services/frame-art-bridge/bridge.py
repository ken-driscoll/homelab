#!/usr/bin/env python3
"""Bridge a Samsung Frame's Art Mode to Home Assistant over MQTT.

Works around a 2022 Frame (QN55LS03BAFXZA) firmware bug: after switching from
TV mode back to Art Mode, the art is shown much brighter than the Art Mode
brightness slider says. Moving the slider one step and back makes the TV
re-apply the real value. Core HA's samsungtv integration can't see Art Mode or
touch its brightness, so this bridge does both through the TV's art API:

  binary_sensor  Art Mode       -- from the TV's own art_mode_changed events
  button         Art brightness nudge -- one step away from the current value and back

HA owns the logic: an automation presses the button when Art Mode turns on.

The art channel has one websocket, so a single loop owns it: it reads TV events
with a short timeout and runs queued nudge requests between reads.
"""
import json
import logging
import os
import queue
import signal
import sys
import time

import paho.mqtt.client as mqtt
from samsungtvws import SamsungTVWS, exceptions

TV_HOST = os.environ["TV_HOST"]
TV_PORT = int(os.environ.get("TV_PORT", "8002"))
TV_NAME = os.environ.get("TV_CLIENT_NAME", "HA Art Brightness")
TOKEN_FILE = os.environ.get("TOKEN_FILE", "/data/frame-token.txt")
MQTT_HOST = os.environ["MQTT_HOST"]
MQTT_PORT = int(os.environ.get("MQTT_PORT", "1883"))
MQTT_USER = os.environ.get("MQTT_USER")
MQTT_PASSWORD = os.environ.get("MQTT_PASSWORD")
NODE_ID = os.environ.get("NODE_ID", "living_room_frame")
DEVICE_NAME = os.environ.get("DEVICE_NAME", "Living room Frame art")
# HA entity_id prefix, e.g. binary_sensor.living_room_tv_art_mode
ENTITY_PREFIX = os.environ.get("ENTITY_PREFIX", "living_room_tv")
NUDGE_HOLD = float(os.environ.get("NUDGE_HOLD_SECONDS", "2"))
POLL_INTERVAL = float(os.environ.get("POLL_INTERVAL_SECONDS", "60"))
RETRY_INTERVAL = float(os.environ.get("RETRY_INTERVAL_SECONDS", "15"))

BASE = f"frame-art-bridge/{NODE_ID}"
BRIDGE_STATUS = f"{BASE}/status"        # LWT: online/offline
ART_MODE_STATE = f"{BASE}/art_mode"     # ON/OFF
NUDGE_COMMAND = f"{BASE}/nudge/press"

logging.basicConfig(
    level=os.environ.get("LOG_LEVEL", "INFO"),
    format="%(asctime)s %(levelname)s %(message)s",
    stream=sys.stdout,
)
log = logging.getLogger("frame-art-bridge")
# samsungtvws logs every frame at INFO; keep it quiet unless debugging.
logging.getLogger("samsungtvws").setLevel(logging.WARNING)

nudge_requests: "queue.Queue[str]" = queue.Queue()
stopping = False


# ---------------------------------------------------------------- MQTT

def publish_discovery(client: mqtt.Client) -> None:
    device = {
        "identifiers": [f"frame_art_bridge_{NODE_ID}"],
        "name": DEVICE_NAME,
        "manufacturer": "Samsung",
        "model": "The Frame (art API bridge)",
    }
    availability = [{"topic": BRIDGE_STATUS}]
    configs = {
        f"homeassistant/binary_sensor/{NODE_ID}/art_mode/config": {
            "name": "Art Mode",
            "unique_id": f"{NODE_ID}_art_mode",
            "default_entity_id": f"binary_sensor.{ENTITY_PREFIX}_art_mode",
            "state_topic": ART_MODE_STATE,
            "icon": "mdi:image-frame",
            "availability": availability,
            "device": device,
        },
        f"homeassistant/button/{NODE_ID}/art_brightness_nudge/config": {
            "name": "Art brightness nudge",
            "unique_id": f"{NODE_ID}_art_brightness_nudge",
            "default_entity_id": f"button.{ENTITY_PREFIX}_art_brightness_nudge",
            "command_topic": NUDGE_COMMAND,
            "payload_press": "PRESS",
            "icon": "mdi:brightness-6",
            "availability": availability,
            "device": device,
        },
    }
    for topic, payload in configs.items():
        client.publish(topic, json.dumps(payload), retain=True)


def on_connect(client, userdata, flags, reason_code, properties):
    if reason_code.is_failure:
        log.error("MQTT connect failed: %s", reason_code)
        return
    log.info("MQTT connected to %s:%s", MQTT_HOST, MQTT_PORT)
    publish_discovery(client)
    client.publish(BRIDGE_STATUS, "online", retain=True)
    client.subscribe(NUDGE_COMMAND)
    # Re-announce discovery when HA restarts.
    client.subscribe("homeassistant/status")
    if userdata.get("art_mode") is not None:
        publish_art_mode(client, userdata["art_mode"], force=True)


def on_message(client, userdata, msg):
    if msg.topic == NUDGE_COMMAND:
        log.info("Nudge requested over MQTT")
        nudge_requests.put("mqtt")
    elif msg.topic == "homeassistant/status" and msg.payload == b"online":
        publish_discovery(client)
        if userdata.get("art_mode") is not None:
            publish_art_mode(client, userdata["art_mode"], force=True)


def publish_art_mode(client: mqtt.Client, on: bool, force: bool = False) -> None:
    state = client.user_data_get()
    if not force and state.get("art_mode") == on:
        return
    state["art_mode"] = on
    client.publish(ART_MODE_STATE, "ON" if on else "OFF", retain=True)
    log.info("Art Mode -> %s", "ON" if on else "OFF")


# ---------------------------------------------------------------- TV

def connect_tv():
    tv = SamsungTVWS(host=TV_HOST, port=TV_PORT, token_file=TOKEN_FILE,
                     timeout=10, name=TV_NAME)
    art = tv.art()
    art.open()
    # Reads below use a 1s timeout so queued nudges are handled promptly.
    return art


def nudge(art) -> None:
    """Move Art Mode brightness one step and back so the TV re-applies it."""
    setting = art.get_artmode_settings("brightness")
    current = int(setting["value"])
    step = current + 1 if current < int(setting.get("max", 10)) else current - 1
    log.info("Nudging brightness %s -> %s -> %s", current, step, current)
    art.set_brightness(step)
    time.sleep(NUDGE_HOLD)
    art.set_brightness(current)


def handle_frame(client, frame) -> None:
    if frame.get("event") != "d2d_service_message":
        return
    try:
        data = json.loads(frame.get("data") or "{}")
    except (TypeError, json.JSONDecodeError):
        return
    if data.get("event") == "art_mode_changed" and data.get("status") in ("on", "off"):
        publish_art_mode(client, data["status"] == "on")


def run_tv_session(client) -> None:
    """Stay connected to the TV until the connection breaks."""
    art = connect_tv()
    log.info("Connected to TV art channel at %s", TV_HOST)
    try:
        publish_art_mode(client, art.get_artmode() == "on")
        art.connection.settimeout(1)
        last_poll = time.monotonic()
        while not stopping:
            try:
                nudge_requests.get_nowait()
            except queue.Empty:
                pass
            else:
                art.connection.settimeout(10)
                nudge(art)
                art.connection.settimeout(1)

            if time.monotonic() - last_poll >= POLL_INTERVAL:
                # Keeps the socket alive and corrects any missed event.
                art.connection.settimeout(10)
                publish_art_mode(client, art.get_artmode() == "on")
                art.connection.settimeout(1)
                last_poll = time.monotonic()

            try:
                _, frame = art._recv_frame()
            except exceptions.ConnectionFailure as err:
                if "Time out" in str(err):
                    continue
                raise
            handle_frame(client, frame)
    finally:
        try:
            art.close()
        except Exception:
            pass


def main() -> None:
    global stopping

    def stop(*_):
        global stopping
        stopping = True

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)

    client = mqtt.Client(mqtt.CallbackAPIVersion.VERSION2,
                         client_id=f"frame-art-bridge-{NODE_ID}",
                         userdata={"art_mode": None})
    if MQTT_USER:
        client.username_pw_set(MQTT_USER, MQTT_PASSWORD)
    client.will_set(BRIDGE_STATUS, "offline", retain=True)
    client.on_connect = on_connect
    client.on_message = on_message
    client.connect_async(MQTT_HOST, MQTT_PORT)
    client.loop_start()

    while not stopping:
        try:
            run_tv_session(client)
        except Exception as err:  # TV off, network blip, websocket closed...
            log.warning("TV connection lost or unavailable: %s", err)
            # Only report Art Mode off once the TV stops answering, so a
            # websocket blip mid-Art Mode doesn't fake an off -> on and
            # trigger an extra nudge.
            try:
                connect_tv().close()
            except Exception:
                publish_art_mode(client, False)
            # A nudge asked for while the TV was unreachable is stale.
            while not nudge_requests.empty():
                nudge_requests.get_nowait()
        if not stopping:
            time.sleep(RETRY_INTERVAL)

    if client.is_connected():
        client.publish(BRIDGE_STATUS, "offline", retain=True).wait_for_publish(5)
    client.loop_stop()
    client.disconnect()


if __name__ == "__main__":
    main()
