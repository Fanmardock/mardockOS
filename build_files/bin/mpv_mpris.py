#!/usr/bin/env python3
"""MPRIS 2 bridge: mpv (IPC socket) -> D-Bus -> Dux Modular Shell (DMS)."""

import hashlib
import json
import os
import socket

import dbus
import dbus.service
import dbus.mainloop.glib
from gi.repository import GLib

UID = os.getuid()
SOCK = "/run/user/%d/mpv-mpris.sock" % UID
BUS_NAME = "org.mpris.MediaPlayer2.mpv"
OBJ_PATH = "/org/mpris/MediaPlayer2"
ROOT_IFACE = "org.mpris.MediaPlayer2"
PLAYER_IFACE = "org.mpris.MediaPlayer2.Player"
PROPS_IFACE = "org.freedesktop.DBus.Properties"

STATE = {
    "title": "",
    "artist": [],
    "album": "",
    "url": "",
    "status": "Stopped",
    "length": 0.0,
    "pos": 0.0,
    "volume": 1.0,
    "can_next": False,
    "can_prev": False,
    "reachable": False,
}


# --- helper types -----------------------------------------------------------
def s(value):
    return dbus.String("" if value is None else str(value))


def arrstr(values):
    return dbus.Array([dbus.String(str(v)) for v in (values or [])], signature="s")


def i64(value):
    return dbus.Int64(int(value or 0))


def dbl(value):
    return dbus.Double(float(value or 0))


def boolean(value):
    return dbus.Boolean(bool(value))


def meta_get(meta, *keys):
    """mpv metadata keys can differ in case between releases."""
    for key in keys:
        if key in meta:
            return meta[key]
    lowered = {str(k).lower(): v for k, v in meta.items()}
    for key in keys:
        if key.lower() in lowered:
            return lowered[key.lower()]
    return None


# --- mpv IPC ----------------------------------------------------------------
def mpv_get(props):
    """Read properties from the mpv JSON IPC socket, using request_id to map replies."""
    out = {}
    sock = socket.socket(socket.AF_UNIX)
    sock.settimeout(1.0)
    try:
        sock.connect(SOCK)
        for idx, prop in enumerate(props):
            sock.sendall(
                (json.dumps({"command": ["get_property", prop], "request_id": idx}) + "\n").encode()
            )
        buf = b""
        while len(out) < len(props):
            chunk = sock.recv(65536)
            if not chunk:
                break
            buf += chunk
            while b"\n" in buf and len(out) < len(props):
                line, buf = buf.split(b"\n", 1)
                if not line.strip():
                    continue
                try:
                    msg = json.loads(line)
                except Exception:
                    continue
                if "request_id" not in msg:  # unsolicited mpv event
                    continue
                idx = msg["request_id"]
                if not isinstance(idx, int) or idx < 0 or idx >= len(props):
                    continue
                out[idx] = msg.get("data") if msg.get("error") == "success" else None
    finally:
        sock.close()
    return {props[i]: out.get(i) for i in range(len(props))}


def mpv_send(command):
    try:
        sock = socket.socket(socket.AF_UNIX)
        sock.settimeout(1.0)
        sock.connect(SOCK)
        sock.sendall((json.dumps({"command": command}) + "\n").encode())
        sock.close()
    except Exception:
        pass


# --- MPRIS data -------------------------------------------------------------
def track_path():
    key = STATE["title"] or STATE["url"] or "unknown"
    digest = hashlib.sha1(key.encode("utf-8", "replace")).hexdigest()[:16]
    return "/org/mpris/MediaPlayer2/Track/%s" % digest


def metadata_dict():
    md = {
        "mpris:trackid": dbus.ObjectPath(track_path()),
        "xesam:title": s(STATE["title"]),
        "xesam:artist": arrstr(STATE["artist"]),
        "mpris:length": i64(STATE["length"] * 1_000_000),
    }
    if STATE["album"]:
        md["xesam:album"] = s(STATE["album"])
    if STATE["url"]:
        md["xesam:url"] = s(STATE["url"])
    # dbus.Dictionary takes the *entry* signature: "sv" -> marshalled as a{sv}
    return dbus.Dictionary(md, signature="sv")


def root_props():
    return {
        "Identity": s("mpv"),
        "DesktopEntry": s("mpv"),
        "CanQuit": boolean(False),
        "CanRaise": boolean(False),
        "HasTrackList": boolean(False),
        "SupportedUriSchemes": arrstr(["file", "http", "https"]),
        "SupportedMimeTypes": arrstr(["audio/*", "video/*"]),
    }


def player_props():
    return {
        "PlaybackStatus": s(STATE["status"]),
        "Metadata": metadata_dict(),
        "Volume": dbl(STATE["volume"]),
        "Position": i64(STATE["pos"] * 1_000_000),
        "Rate": dbl(1.0),
        "MinimumRate": dbl(1.0),
        "MaximumRate": dbl(1.0),
        "CanPlay": boolean(True),
        "CanPause": boolean(True),
        "CanSeek": boolean(True),
        "CanControl": boolean(True),
        "CanGoNext": boolean(STATE["can_next"]),
        "CanGoPrevious": boolean(STATE["can_prev"]),
    }


def props_for(iface):
    if iface == ROOT_IFACE:
        return root_props()
    if iface == PLAYER_IFACE:
        return player_props()
    return {}


# --- D-Bus object -----------------------------------------------------------
class MprisObject(dbus.service.Object):
    @dbus.service.method(PROPS_IFACE, in_signature="s", out_signature="a{sv}")
    def GetAll(self, iface):
        return dbus.Dictionary(props_for(iface), signature="sv")

    @dbus.service.method(PROPS_IFACE, in_signature="ss", out_signature="v")
    def Get(self, iface, prop):
        props = props_for(iface)
        if prop not in props:
            raise dbus.exceptions.DBusException(
                "No such property: %s" % prop,
                name="org.freedesktop.DBus.Error.InvalidArgs",
            )
        # dbus-python 1.5 wraps the value in a variant automatically for out_signature="v"
        return props[prop]

    @dbus.service.signal(PROPS_IFACE, signature="sa{sv}as")
    def PropertiesChanged(self, iface, changed, invalidated):
        pass

    @dbus.service.method(PLAYER_IFACE)
    def Play(self):
        mpv_send(["set_property", "pause", False])

    @dbus.service.method(PLAYER_IFACE)
    def Pause(self):
        mpv_send(["set_property", "pause", True])

    @dbus.service.method(PLAYER_IFACE)
    def PlayPause(self):
        mpv_send(["cycle", "pause"])

    @dbus.service.method(PLAYER_IFACE)
    def Stop(self):
        mpv_send(["set_property", "pause", True])
        mpv_send(["set_property", "time-pos", 0.0])

    @dbus.service.method(PLAYER_IFACE)
    def Next(self):
        mpv_send(["playlist-next", "weak-only"])

    @dbus.service.method(PLAYER_IFACE)
    def Previous(self):
        mpv_send(["playlist-previous", "weak-only"])

    @dbus.service.method(PLAYER_IFACE, in_signature="x")
    def Seek(self, offset_us):
        mpv_send(["seek", int(offset_us) / 1_000_000.0, "relative"])

    @dbus.service.method(PLAYER_IFACE, in_signature="ox")
    def SetPosition(self, track_id, position_us):
        mpv_send(["seek", int(position_us) / 1_000_000.0, "absolute"])

    @dbus.service.method(PLAYER_IFACE, in_signature="s")
    def OpenUri(self, uri):
        mpv_send(["loadfile", str(uri), "replace"])

    @dbus.service.method(ROOT_IFACE)
    def Raise(self):
        pass

    @dbus.service.method(ROOT_IFACE)
    def Quit(self):
        pass


PLAYER = None


# --- polling ----------------------------------------------------------------
def poll():
    try:
        g = mpv_get([
            "media-title", "metadata", "path", "filename",
            "pause", "duration", "length", "time-pos", "volume", "playlist-count",
        ])
    except Exception:
        if STATE["reachable"]:
            STATE.update({
                "title": "", "artist": [], "album": "", "url": "",
                "status": "Stopped", "length": 0.0, "pos": 0.0,
                "volume": 1.0, "can_next": False, "can_prev": False,
                "reachable": False,
            })
        return

    meta = g.get("metadata") or {}
    if not isinstance(meta, dict):
        meta = {}

    title = g.get("media-title") or meta_get(meta, "title") or g.get("filename") or ""
    if isinstance(title, list):
        title = title[0] if title else ""
    title = str(title)

    url = g.get("path") or g.get("filename") or meta_get(meta, "url") or ""
    url = str(url)
    if not title and url:
        title = os.path.basename(url)

    artist = meta_get(meta, "artist", "performer", "album-artist") or []
    if isinstance(artist, str):
        artist = [artist]
    elif isinstance(artist, dict):
        artist = [str(v) for v in artist.values()]
    else:
        artist = [str(v) for v in (artist or [])]

    album = meta_get(meta, "album") or ""

    try:
        # mpv 0.41 exposes duration; "length" can be reported as "none"
        length = float(g.get("duration") or g.get("length") or 0)
    except (TypeError, ValueError):
        length = 0.0
    try:
        pos = float(g.get("time-pos") or 0)
    except (TypeError, ValueError):
        pos = 0.0
    try:
        volume = max(0.0, min(1.0, float(g.get("volume") if g.get("volume") is not None else 100) / 100.0))
    except (TypeError, ValueError):
        volume = 1.0
    try:
        count = int(g.get("playlist-count") or 0)
    except (TypeError, ValueError):
        count = 0

    if not title:
        status = "Stopped"
    else:
        status = "Paused" if bool(g.get("pause")) else "Playing"

    STATE.update({
        "title": title,
        "artist": artist,
        "album": str(album),
        "url": url,
        "status": status,
        "length": length,
        "pos": pos,
        "volume": volume,
        "can_next": count > 1,
        "can_prev": count > 1,
        "reachable": True,
    })


def snapshot():
    return (
        STATE["title"], tuple(STATE["artist"]), STATE["album"], STATE["url"],
        STATE["status"], round(STATE["length"]), STATE["volume"],
        STATE["can_next"], STATE["can_prev"], track_path(),
    )


def on_timeout():
    before = snapshot()
    poll()
    if PLAYER is not None and snapshot() != before:
        changed = dbus.Dictionary(player_props(), signature="sv")
        try:
            PLAYER.PropertiesChanged(PLAYER_IFACE, changed, dbus.Array([], signature="s"))
        except Exception:
            pass
    return True


def main():
    global PLAYER
    dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
    bus = dbus.SessionBus()
    bus_name = dbus.service.BusName(BUS_NAME, bus=bus)
    PLAYER = MprisObject(bus_name, OBJ_PATH)
    poll()
    GLib.timeout_add_seconds(1, on_timeout)
    GLib.MainLoop().run()


if __name__ == "__main__":
    main()
