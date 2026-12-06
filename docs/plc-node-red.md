# PLCs and Node-RED

Two Omron PLCs, previously driven by a WinCC flexible panel on Windows XP:

| PLC | Controls | Link to Node-RED |
|---|---|---|
| CP1E-N30 | Heating: wood stove, boiler, per-floor valves, purges, thermostats | RS-232 → USB adapter on the netbook → `ser2net` → TCP |
| CP1L | Garden: monthly irrigation and lighting schedules | RS-232 → USR serial-to-Ethernet converter → TCP |

## Protocol: Host Link C-mode, by hand

Both PLCs speak **Host Link (C-mode)** over a raw TCP socket. No Omron npm
package is used: frames (`@` + unit + header + address + data + **FCS**
(XOR) + `*` + CR) are built and validated in plain JavaScript inside
`function` nodes, over one persistent `tcp request` node per PLC.

How we got there:

1. **FINS/TCP** through a CP1W-CIF41 Ethernet module: random disconnects,
   late responses with the wrong SID, never fully stable. Module removed.
2. **Windows XP + a Python bridge**: fragile, no restart on failure.
3. **Debian + `ser2net`**: a stock package, managed by systemd, restarts on
   its own, survives USB re-plugs. `max-connections: 1` with `kickolduser`
   prevents zombie sessions, so **no idle timeout** (a timeout would kill
   the one persistent connection).
4. The garden used `socat` + a virtual serial port inside the container
   (high CPU, fragile pty) → replaced by the same direct TCP approach.

## Rules learnt the hard way

- **Values are decimal, not hex.** `parseInt(x, 16)` turned `1701` into
  `5889`. It happened twice; it is now the first thing to check.
- **No bit writes in Host Link:** every bit write is read-modify-write of
  the whole word.
- **Reassemble frames by content** (`@…*`), not by socket chunks: responses
  arrive split or glued together.
- **Schedule values are BCD** (hex digits = decimal digits of HHMM).
- **Host Link cannot read long frames:** reads are split into small blocks.

## Flow architecture

- **Model / View** with a central variable dictionary: Views only know
  variable names; Models know addresses and protocol.
- Each Model: **one queue** (writes before reads), **one mutex**,
  reconnection with back-off, **optimistic echo** (the UI updates at once,
  the next real read corrects it if the write did not land).
- Self-stopping dispatcher: the queue timer only runs while there is work.
- Rarely-changing values (48 monthly schedules) are read on demand when their
  page opens, not polled.
- A switch on the dashboard **pauses communications** so the PLC can be
  programmed over the same serial link.

Flows are versioned in a separate private repository (Node-RED Projects).
