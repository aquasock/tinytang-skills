# The TinyTang ⇄ core link

The BL616 microcontroller on the Tang Console 138K talks to the running FPGA
core over a plain UART. `templates/tinytang_link.v` implements the FPGA side.
This page is the wire format, so you can extend it or debug it with a serial
port.

## Physical layer

| | |
|---|---|
| Pins (FPGA side) | `uart_rx` V14 (input, `PULL_MODE=UP`), `uart_tx` U15 (output), LVCMOS33 |
| Format | 2 000 000 baud, 8N1, LSB first, idle high |
| Two-wire mode | BL616 UART1, driven by the TinyTang firmware. `fpgapipe` in the shell bridges it to the USB console |
| One-wire mode | FT2232 channel B, `/dev/ttyUSB1` on the host. No firmware is involved; the host *is* the firmware |

At 50 MHz one bit is 25 clocks. The template samples mid-bit and survives a
±3 % baud error (tested).

## Frame

```
0xAA  len_hi  len_lo  type  payload[len-1]
```

- `len` is big-endian and counts the **type byte plus the payload**. A frame
  with no payload has `len = 1`.
- `len_hi >= 8` (len ≥ 2048) is never valid. Treat it as noise and go back to
  hunting for `0xAA`. This is how a receiver resynchronises after joining a
  stream mid-frame.
- There is no checksum. If no byte arrives for a while (the template uses
  500 µs) in the middle of a frame, drop the frame.
- Frames can be sent back to back.

## Firmware → core

| Type | Payload | Meaning |
|---|---|---|
| `0x01` | none | **Core ID request.** Answer within 500 ms with `AA 00 02 01 <id>` |
| `0x04` | x, y | OSD cursor position |
| `0x05` | text | OSD text (32×28 character page) |
| `0x06` | state | **Loading.** Non-zero: hold the core in reset and accept data. The 1→0 edge means "start" |
| `0x07` | data… | **ROM/data bytes**, sent in frames of up to 1024 bytes, sequential from address 0 |
| `0x08` | on | **Overlay** (bit 0). Cores come out of reset with the overlay on; the firmware sends 0 after a load |
| `0x09` | h1 h1 h2 h2 | **Pads**: two 16-bit words, big-endian, SNES bit order, HOME in bit 12 |
| `0x0e` | addr | Save-RAM read request |
| `0x0f` | addr, 128 bytes | Save-RAM write |
| `0x10` | request | CRC-16-protected register endpoint |
| `0x13`, `0x14`, `0x15` | | Desktop cursor, cells, control (TinyTang desktop core) |
| `0x16` | 6 bytes | Mouse |
| `0x17` | HID report | Keyboard |

The template decodes `0x01`, `0x06`, `0x07`, `0x08` and `0x09`, and shows
**every** frame on its `rx_*` port, so a core can handle the others itself.

## Core → firmware

| Type | Payload | Meaning |
|---|---|---|
| `0x01` | id | Core ID reply |
| `0x03` | 4 bytes | Joypad state, joy1 then joy2, big-endian |
| `0x10` / `0x11` | | Save data / save acknowledge |
| `0x20` | text | Text output (used by TinyVCMI's AE350) |
| `0x21` | 6 bytes | Wii controller report |

## Core IDs

The firmware's `fpga` command sends `AA 00 01 01` and prints the ID it gets
back. Pick an ID nobody uses. An ASCII capital letter is the convention.

| ID | Core |
|---|---|
| `0x00` | TangCore splash core in configuration flash (blue screen) |
| `0x01` | NES |
| `0x02` | SNES |
| `0x03` | GBA |
| `0x04` | MegaDrive |
| `0x05` | SMS |
| `0x06` | PC/XT |
| `0x4E` `'N'` | TinyNES |
| `0x50` `'P'` | Phosphor |
| `0x54` `'T'` | TinyTang desktop |
| `0x56` `'V'` | TinyVCMI |
| `0x7F` | template default: change it |

## Sequences

**Identify** (two-wire: `fpga` in the TinyTang shell; one-wire: by hand):
```
host → AA 00 01 01
core → AA 00 02 01 7F
```
```
tang_console.py query --direct /dev/ttyUSB1 aa000101
```

**Load data into a running core:**
```
AA 00 02 06 01            loading = 1: core held in reset, rom_addr = 0
AA 04 01 07 <1024 bytes>  bytes 0..1023
AA 04 01 07 <1024 bytes>  bytes 1024..2047
...
AA 00 02 06 00            loading = 0: core starts
AA 00 02 08 00            overlay off
```

**Custom request/response** (from `templates/link_demo_top.v`):
```
host → AA 00 04 7E 41 42 43     echo "ABC"
core → AA 00 04 7E 41 42 43
host → AA 00 01 7D              status
core → AA 00 02 7D <sum>
```

Use type numbers above `0x40` for your own frames so they don't collide with
future firmware commands. The firmware ignores types it doesn't know.

## Template interface timing

- `rx_start`, `rx_valid`, `rx_end`, `rom_we` and `tx_done` are one-cycle
  pulses.
- `rx_type` is valid from `rx_start` until the next frame.
- `rx_idx` is the index of the byte on `rx_data`.
- `rx_end` coincides with the last `rx_valid`, or with `rx_start` when the
  frame has no payload.
- `rom_addr` is valid with `rom_we` and increments after it. After a load it
  equals the number of bytes loaded.
- Sending: hold `tx_req` with `tx_type` and `tx_len` stable. The link sets
  `tx_idx = i` and samples `tx_byte` two clocks later, so a registered RAM read
  works. It pulses `tx_done` when the frame has gone; drop or change `tx_req`
  only after that.
- An ID request that arrives during your frame is answered after it.
