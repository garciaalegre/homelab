# Cameras

## Frigate

- **Detection** with OpenVINO on the Intel iGPU (`ssdlite_mobilenet_v2`),
  5 fps on the sub streams. Decoding with Intel QuickSync.
- **go2rtc restream** for all cameras: one RTSP connection per camera, shared
  by recording, detection and the live view. Cheap cameras support very few
  simultaneous sessions.
- **Live view in full resolution** through `live.streams` (WebRTC/MSE).
  Without it, Frigate shows the 640×360 detection stream and everything
  looks blurry.
- **Recording:** motion only, 7 days, on the HDD. The bind mount uses
  `create_host_path: false`: if the HDD is missing, Frigate fails instead of
  filling the system SSD.
- Credentials come from `{FRIGATE_*}` environment variables, so
  [`config.yml`](../config/frigate/config.yml) can be public.
- The config file is **managed by Git**: `deploy.sh` copies it into place and
  refuses to overwrite it if someone edited it from Frigate's UI.

### OpenVINO model block (Frigate 0.17+)

Without an explicit `model:` block, the `openvino` detector crashes in a
loop. The model path in older tutorials does not exist in current images,
and `model.type: ssd` is now rejected. List the real files with
`docker exec frigate ls /openvino-model/`.

## The Anyka problem

Two cameras are orphans from a no-name NVR kit: Anyka AK3918 SoC, 2018
firmware, telnet open, P2P cloud client, **no RTC battery**, **no NTP
option** in the web UI, broken time-zone handling and a web UI with labels
like `undefined`. Discovery story: `tcpdump` on boot to catch the static IP
and the ONVIF WS-Discovery hello, `nmap` to identify the SoC, then ONVIF
`GetStreamUri` to find the *good* RTSP paths.

- **RTSP paths:** `ch0_0.264` / `ch0_1.264` serve clean H.264. The
  community-database path (`user=…_stream=0.sdp`) serves an HEVC stream with
  a broken SDP.
- **Green frames:** caused by forcing the H.265 hardware decoder on an H.264
  stream. Their sub stream also does not announce its size, which makes the
  QSV decoder fail (`Picture size 0x0 is invalid`); those two cameras decode
  the 640×360 detection stream in software.

### [`onvif-cameras.py`](../scripts/onvif-cameras.py)

Raw ONVIF SOAP with WS-Security digest auth, standard library only:

```
onvif-cameras.py info                       clock, both encoders, gateway, DNS
onvif-cameras.py time                       set the clock (systemd timer, every 15 min)
onvif-cameras.py video attic --bitrate 3072 bitrate / fps / GOP
onvif-cameras.py net attic --gateway X      default gateway / DNS
onvif-cameras.py reboot attic
```

What the firmware does with each request, as tested:

| Setting | Over ONVIF |
|---|---|
| Clock | ✅ — but see below |
| Bitrate | ✅ (once, a change left a stale 75 % frame; re-saving from the web UI fixed it) |
| Frame rate | ✅ |
| GOP | ❌ ignored, stays at 25 |
| Default gateway | ✅ applied to `wlan0` |
| DNS | ❌ SOAP fault |

**Time zones:** with a POSIX zone (`CET-1CEST,…`), one camera ignored it and
showed UTC, the other inverted the sign. The script declares the zone as
`GMT0` and sends **local time**, so the on-screen clock is right; DST
changes are picked up by the next run. The WS-Security `Created` timestamp
uses the camera's own clock (read first, unauthenticated): with the clock in
1980, a current timestamp gets rejected.

### No internet for the cameras

Their default gateway is set to an unused address on the LAN. Frigate, the
time sync and remote access (VPN and Tailscale both masquerade into the LAN)
keep working; the cameras just cannot reach anything outside. Do not use the
Docker host as a fake gateway: Docker enables IP forwarding and it would
route them out.
