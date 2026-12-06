#!/usr/bin/env python3
"""onvif-cameras.py — Manage cheap ONVIF cameras without their (broken) web UI.

  onvif-cameras.py info [name]                    time, video and network settings
  onvif-cameras.py time                           set the clock (used by camera-time.timer)
  onvif-cameras.py video attic --stream main --bitrate 3072 --fps 15 --gop 15
  onvif-cameras.py net attic --gateway 192.168.1.254 --dns 192.168.1.10
  onvif-cameras.py reboot attic

Written for Anyka AK3918 cameras (firmware 2.5.8W, 2018): no RTC battery,
no NTP option in the web UI, broken timezone handling. See docs/cameras.md.

Configuration from the repo's .env:
  ONVIF_CAMERAS=attic=192.168.1.21,terrace=192.168.1.22
  ONVIF_USER=admin
  FRIGATE_CAM_PASSWORD=...   (same password Frigate uses for RTSP)
  TZ=Europe/Madrid

Standard library only.
"""
import argparse
import base64
import copy
import datetime as dt
import hashlib
import os
import sys
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path
from zoneinfo import ZoneInfo

ENV_FILE = Path(__file__).resolve().parent.parent / ".env"

S = "http://www.w3.org/2003/05/soap-envelope"
TDS = "http://www.onvif.org/ver10/device/wsdl"
TRT = "http://www.onvif.org/ver10/media/wsdl"
TT = "http://www.onvif.org/ver10/schema"
WSSE = "http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-secext-1.0.xsd"
WSU = "http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-utility-1.0.xsd"
PW_DIGEST = "http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-username-token-profile-1.0#PasswordDigest"
B64 = "http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-soap-message-security-1.0#Base64Binary"
for prefix, ns in (("s", S), ("tds", TDS), ("trt", TRT), ("tt", TT)):
    ET.register_namespace(prefix, ns)


class OnvifError(Exception):
    pass


def read_env():
    env = {}
    try:
        for line in ENV_FILE.read_text(encoding="utf-8").splitlines():
            if "=" in line and not line.lstrip().startswith("#"):
                k, v = line.split("=", 1)
                env[k.strip()] = v.strip().strip("'\"")
    except PermissionError:
        sys.exit(f"Cannot read {ENV_FILE}: run it as the homelab user")
    except FileNotFoundError:
        sys.exit(f"{ENV_FILE} not found")
    return env


def local(tag):
    return tag.rsplit("}", 1)[-1]


def child(el, *names):
    """First descendant following local names (ignores namespace prefixes)."""
    for n in names:
        if el is None:
            return None
        el = next((c for c in el.iter() if c is not el and local(c.tag) == n), None)
    return el


def text(el, *names):
    e = child(el, *names)
    return e.text.strip() if e is not None and e.text else None


class Camera:
    def __init__(self, name, ip, user, password, tz):
        self.name, self.ip, self.user, self.password, self.tz = name, ip, user, password, tz
        self.device = f"http://{ip}/onvif/device_service"
        self._media = None

    # --- transport -----------------------------------------------------------
    def _post(self, url, body, auth=True):
        header = self._security() if auth else ""
        xml = (f'<?xml version="1.0" encoding="UTF-8"?><s:Envelope xmlns:s="{S}" '
               f'xmlns:tds="{TDS}" xmlns:trt="{TRT}" xmlns:tt="{TT}">'
               f'<s:Header>{header}</s:Header><s:Body>{body}</s:Body></s:Envelope>')
        req = urllib.request.Request(url, data=xml.encode(), headers={
            "Content-Type": "application/soap+xml; charset=utf-8"})
        try:
            with urllib.request.urlopen(req, timeout=10) as r:
                data = r.read()
        except urllib.error.HTTPError as e:
            data = e.read()
        try:
            root = ET.fromstring(data)
        except ET.ParseError:
            raise OnvifError(f"response is not XML: {data[:200]!r}")
        fault = child(root, "Fault")
        if fault is not None:
            raise OnvifError(text(fault, "Text") or text(fault, "Value") or "SOAP Fault")
        return child(root, "Body")

    def _security(self):
        # "Created" uses the CAMERA's clock: with the camera stuck in 1980,
        # a 2026 timestamp makes some firmwares reject the authentication.
        created = (self.clock() or dt.datetime.now(dt.timezone.utc).replace(tzinfo=None))
        created = created.strftime("%Y-%m-%dT%H:%M:%SZ")
        nonce = os.urandom(16)
        digest = base64.b64encode(hashlib.sha1(nonce + created.encode() + self.password.encode()).digest()).decode()
        return (f'<Security s:mustUnderstand="1" xmlns="{WSSE}"><UsernameToken>'
                f'<Username>{self.user}</Username><Password Type="{PW_DIGEST}">{digest}</Password>'
                f'<Nonce EncodingType="{B64}">{base64.b64encode(nonce).decode()}</Nonce>'
                f'<Created xmlns="{WSU}">{created}</Created></UsernameToken></Security>')

    @property
    def media(self):
        if self._media is None:
            try:
                b = self._post(self.device, "<tds:GetCapabilities><tds:Category>Media</tds:Category></tds:GetCapabilities>")
                self._media = text(b, "Media", "XAddr")
            except OnvifError:
                pass
            self._media = self._media or f"http://{self.ip}/onvif/Media"
        return self._media

    # --- clock ---------------------------------------------------------------
    def clock(self):
        """GetSystemDateAndTime needs no authentication."""
        b = self._post(self.device, "<tds:GetSystemDateAndTime/>", auth=False)
        u = child(b, "UTCDateTime")
        if u is None:
            return None
        v = {k: int(text(u, k)) for k in ("Year", "Month", "Day", "Hour", "Minute", "Second")}
        return dt.datetime(v["Year"], v["Month"], v["Day"], v["Hour"], v["Minute"], v["Second"])

    def set_time(self):
        # These firmwares mishandle time zones (one ignores the POSIX TZ,
        # another inverts the sign of "CET-1"). So the camera is told its
        # zone is UTC and receives LOCAL time: the on-screen clock is right.
        # Its internal "UTC" is offset, which is irrelevant: Frigate records
        # with the server's clock. DST changes are picked up by the timer.
        a = dt.datetime.now(ZoneInfo(self.tz))
        self._post(self.device,
                   "<tds:SetSystemDateAndTime><tds:DateTimeType>Manual</tds:DateTimeType>"
                   "<tds:DaylightSavings>false</tds:DaylightSavings>"
                   "<tds:TimeZone><tt:TZ>GMT0</tt:TZ></tds:TimeZone><tds:UTCDateTime>"
                   f"<tt:Time><tt:Hour>{a.hour}</tt:Hour><tt:Minute>{a.minute}</tt:Minute><tt:Second>{a.second}</tt:Second></tt:Time>"
                   f"<tt:Date><tt:Year>{a.year}</tt:Year><tt:Month>{a.month}</tt:Month><tt:Day>{a.day}</tt:Day></tt:Date>"
                   "</tds:UTCDateTime></tds:SetSystemDateAndTime>")

    # --- video ---------------------------------------------------------------
    def encoders(self):
        """Encoder configurations, largest resolution first (main stream)."""
        b = self._post(self.media, "<trt:GetVideoEncoderConfigurations/>")
        confs = [c for c in b.iter() if local(c.tag) == "Configurations"]
        return sorted(confs, key=lambda c: -int(text(c, "Resolution", "Width") or 0))

    @staticmethod
    def describe(c):
        return (f"{text(c, 'Encoding')} {text(c, 'Resolution', 'Width')}x{text(c, 'Resolution', 'Height')} "
                f"{text(c, 'RateControl', 'FrameRateLimit')} fps, {text(c, 'RateControl', 'BitrateLimit')} kbps, "
                f"GOP {text(c, 'H264', 'GovLength') or '?'}, H.264 profile {text(c, 'H264', 'H264Profile') or '?'} "
                f"[token {c.get('token')}]")

    def set_video(self, stream, bitrate=None, fps=None, gop=None):
        confs = self.encoders()
        c = copy.deepcopy(confs[0 if stream == "main" else -1])
        for path, value in {("RateControl", "BitrateLimit"): bitrate,
                            ("RateControl", "FrameRateLimit"): fps,
                            ("H264", "GovLength"): gop}.items():
            if value is None:
                continue
            e = child(c, *path)
            if e is None:
                raise OnvifError(f"camera does not expose {'/'.join(path)}")
            e.text = str(value)
        c.tag = f"{{{TRT}}}Configuration"
        req = ET.Element(f"{{{TRT}}}SetVideoEncoderConfiguration")
        req.append(c)
        ET.SubElement(req, f"{{{TRT}}}ForcePersistence").text = "true"
        self._post(self.media, ET.tostring(req, encoding="unicode"))

    # --- network ---------------------------------------------------------------
    def network(self):
        gw = self._post(self.device, "<tds:GetNetworkDefaultGateway/>")
        dns = self._post(self.device, "<tds:GetDNS/>")
        return (text(gw, "IPv4Address"),
                [e.text for e in dns.iter() if local(e.tag) == "IPv4Address" and e.text])

    def set_gateway(self, ip):
        self._post(self.device, "<tds:SetNetworkDefaultGateway>"
                   f"<tds:IPv4Address>{ip}</tds:IPv4Address></tds:SetNetworkDefaultGateway>")

    def set_dns(self, ip):
        self._post(self.device, "<tds:SetDNS><tds:FromDHCP>false</tds:FromDHCP>"
                   f"<tds:DNSManual><tt:Type>IPv4</tt:Type><tt:IPv4Address>{ip}</tt:IPv4Address></tds:DNSManual></tds:SetDNS>")

    def reboot(self):
        self._post(self.device, "<tds:SystemReboot/>")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("info"); p.add_argument("camera", nargs="?")
    sub.add_parser("time")
    p = sub.add_parser("video"); p.add_argument("camera")
    p.add_argument("--stream", choices=["main", "sub"], default="main")
    p.add_argument("--bitrate", type=int); p.add_argument("--fps", type=int); p.add_argument("--gop", type=int)
    p = sub.add_parser("net"); p.add_argument("camera")
    p.add_argument("--gateway"); p.add_argument("--dns")
    p = sub.add_parser("reboot"); p.add_argument("camera")
    a = ap.parse_args()

    env = read_env()
    cams = dict(x.split("=", 1) for x in env.get("ONVIF_CAMERAS", "").split(",") if "=" in x)
    if not cams:
        sys.exit("ONVIF_CAMERAS missing in .env (format: name=ip,name=ip)")
    wanted = getattr(a, "camera", None)
    if wanted and wanted not in cams:
        sys.exit(f"Unknown camera: {wanted} (options: {', '.join(cams)})")
    selected = [(wanted, cams[wanted])] if wanted else list(cams.items())

    failures = 0
    for name, ip in selected:
        cam = Camera(name, ip, env.get("ONVIF_USER", "admin"), env.get("FRIGATE_CAM_PASSWORD", ""),
                     env.get("TZ", "UTC"))
        try:
            if a.cmd == "info":
                print(f"== {name} ({ip})")
                print(f"  clock: {cam.clock()}")
                for i, c in enumerate(cam.encoders()):
                    print(f"  {'main' if i == 0 else 'sub '}: {cam.describe(c)}")
                gw, dns = cam.network()
                print(f"  gateway: {gw}   dns: {', '.join(dns) or '?'}")
            elif a.cmd == "time":
                before = cam.clock()
                cam.set_time()
                print(f"{name}: {before} → {cam.clock()} (local time)")
            elif a.cmd == "video":
                if a.bitrate is None and a.fps is None and a.gop is None:
                    sys.exit("Give at least --bitrate, --fps or --gop")
                cam.set_video(a.stream, a.bitrate, a.fps, a.gop)
                c = cam.encoders()[0 if a.stream == "main" else -1]
                print(f"{name} {a.stream}: {cam.describe(c)}")
                for label, asked, path in (("bitrate", a.bitrate, ("RateControl", "BitrateLimit")),
                                           ("fps", a.fps, ("RateControl", "FrameRateLimit")),
                                           ("GOP", a.gop, ("H264", "GovLength"))):
                    if asked is not None and text(c, *path) != str(asked):
                        print(f"  warning: the camera ignored the {label} change (still {text(c, *path)})")
            elif a.cmd == "net":
                if a.gateway:
                    cam.set_gateway(a.gateway)
                if a.dns:
                    try:
                        cam.set_dns(a.dns)
                    except OnvifError as e:
                        print(f"  warning: the camera does not accept DNS changes over ONVIF ({e})")
                gw, dns = cam.network()
                print(f"{name}: gateway {gw}, dns {', '.join(dns)}")
            elif a.cmd == "reboot":
                cam.reboot()
                print(f"{name}: rebooting (~1 min; the clock goes back to 1980 until the next `time`)")
        except (OnvifError, urllib.error.URLError, OSError) as e:
            print(f"{name} ({ip}): ERROR {e}")
            failures += 1
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
