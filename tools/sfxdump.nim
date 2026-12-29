# SPDX-License-Identifier: LicenseRef-ZEPSL-1.1
# This Source Code Form is subject to the terms of the Zero Engine Public Source
# License, v. 1.1. If a copy of the license was not distributed with this
# file, You can obtain one at https://zain-khan.dev/zeroengine/license/1.1/.

## sfxdump - writes every sound effect to a .wav so you can listen to it and tune sfxsynth.nim.
##   nim c -r sfxdump.nim [outdir]
import std/[os, strformat, strutils]
import sfxsynth

proc writeWav(path: string, s: seq[float32]) =
  var f = open(path, fmWrite)
  defer: f.close()
  let dataBytes = s.len * 2
  template u32(v: int) = (var x = uint32(v); discard f.writeBuffer(addr x, 4))
  template u16(v: int) = (var x = uint16(v); discard f.writeBuffer(addr x, 2))
  f.write("RIFF"); u32(36 + dataBytes); f.write("WAVEfmt "); u32(16); u16(1); u16(1)
  u32(SampleRate); u32(SampleRate * 2); u16(2); u16(16); f.write("data"); u32(dataBytes)
  for x in s:
    var v = int16(clamp(x, -1.0, 1.0) * 32767.0)
    discard f.writeBuffer(addr v, 2)

let dir = if paramCount() >= 1: paramStr(1) else: "sfx_out"
createDir(dir)
for k in Sfx:
  let s = synth(k)
  writeWav(dir / ($k)[3 .. ^1].toLowerAscii() & ".wav", s)
  echo &"{($k)[3..^1]:12} {s.len.float / SampleRate.float:5.2f}s"
# the continuous layer: wind alone, thrust ramping up, a dash burst
proc asFloats(b: seq[int16]): seq[float32] =
  for x in b: result.add(x.float32 / 32768.0)
var amb = initAmbience()
var buf = newSeq[int16](SampleRate * 3)
var chunk = newSeq[int16](1024)
var pos = 0
while pos < buf.len:
  let t = pos.float / SampleRate.float
  let thrust = (if t < 1.0: 0.0 elif t < 2.0: 1.0 else: 0.0)
  let dash = (if t >= 2.0 and t < 2.5: 1.0 else: 0.0)
  amb.fill(chunk, thrust, dash, 1.0)
  for i in 0 ..< chunk.len:
    if pos + i < buf.len: buf[pos + i] = chunk[i]
  pos += chunk.len
writeWav(dir / "ambience_wind_thrust_dash.wav", asFloats(buf))
echo "ambience      3.00s (wind 0-1s, thrust 1-2s, dash 2-2.5s)"
