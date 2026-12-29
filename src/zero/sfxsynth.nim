# SPDX-License-Identifier: LicenseRef-ZEPSL-1.1
# This Source Code Form is subject to the terms of the Zero Engine Public Source
# License, v. 1.1. If a copy of the license was not distributed with this
# file, You can obtain one at https://zain-khan.dev/zeroengine/license/1.1/.

## Procedural sound effects. Everything is synthesised at startup, so the APK carries no audio files.
## Pure Nim (no raylib), so `sfxdump` can write the same sounds out as .wav for auditioning and tuning.
import std/[math, random]

const SampleRate* = 22050

type
  Sfx* = enum
    sfxFire, sfxEnemyFire, sfxCharge, sfxHit, sfxExplode, sfxBoom, sfxHurt,
    sfxRepair, sfxBoost, sfxScrap, sfxLevelUp, sfxLand, sfxStep, sfxDash, sfxJump,
    sfxRaid, sfxLiberated, sfxDeath

const
  TwoPi = 2.0 * PI
  Sr = float(SampleRate)

proc lpCoef(fc: float): float = 1.0 - exp(-TwoPi * fc / Sr)

proc secs(n: float): int = int(n * Sr)

proc finish(buf: var seq[float32], peak = 0.95) =
  ## remove DC, de-click the edges, scale to a fixed peak (per-sound loudness is set when playing)
  var mean = 0.0
  for x in buf: mean += x
  mean /= max(1, buf.len).float
  var mx = 1e-6
  for x in mitems(buf):
    x = float32(x.float - mean)
    mx = max(mx, abs(x.float))
  let fadeIn = secs(0.0015); let fadeOut = secs(0.012)
  for i in 0 ..< buf.len:
    var g = peak / mx
    if i < fadeIn: g *= i.float / fadeIn.float
    let rem = buf.len - 1 - i
    if rem < fadeOut: g *= rem.float / fadeOut.float
    buf[i] = float32(buf[i].float * g)

proc synth*(kind: Sfx): seq[float32] =
  var rng = initRand(1000 + kind.ord * 77)          # fixed seed: same sounds every run
  template noise(): float = rng.rand(2.0) - 1.0
  var ph, ph2 = 0.0
  var l1, l2, l3 = 0.0                             # filter memories

  case kind
  of sfxFire:        # beam shot: fast downward zap with a punchy thump and a crack of noise
    let n = secs(0.30)
    result = newSeq[float32](n)
    for i in 0 ..< n:
      let t = i.float / Sr
      ph += TwoPi * (260.0 + 1250.0 * exp(-t * 20.0)) / Sr
      let body = (sin(ph) * 0.55 + sin(ph * 2.0) * 0.22 + (ph / TwoPi mod 1.0 * 2.0 - 1.0) * 0.18) * exp(-t * 10.5)
      let nz = noise(); l1 += lpCoef(3000.0) * (nz - l1)
      let crack = (nz - l1) * exp(-t * 80.0) * 0.55
      ph2 += TwoPi * (60.0 + 90.0 * exp(-t * 30.0)) / Sr
      let thump = sin(ph2) * exp(-t * 24.0) * 0.65
      result[i] = float32(body + crack + thump)

  of sfxEnemyFire:   # lower, buzzier, a little menacing
    let n = secs(0.38)
    result = newSeq[float32](n)
    for i in 0 ..< n:
      let t = i.float / Sr
      let f = 120.0 + 480.0 * exp(-t * 9.0) + sin(t * TwoPi * 34.0) * 14.0
      ph += TwoPi * f / Sr; ph2 += TwoPi * f * 1.012 / Sr
      let s = ((ph / TwoPi mod 1.0) * 2.0 - 1.0) * 0.5 + ((ph2 / TwoPi mod 1.0) * 2.0 - 1.0) * 0.5
      l1 += lpCoef(1500.0) * (s - l1)
      let nz = noise(); l2 += lpCoef(900.0) * (nz - l2)
      let att = min(1.0, t / 0.004)
      result[i] = float32((l1 * 0.9 + l2 * 0.35) * exp(-t * 6.5) * att)

  of sfxCharge:      # rising whine, cut at its peak: the "something is about to fire" cue
    let n = secs(0.50)
    result = newSeq[float32](n)
    for i in 0 ..< n:
      let t = i.float / Sr
      let u = t / 0.50
      ph += TwoPi * (170.0 + 760.0 * u * u) / Sr
      let trem = 0.75 + 0.25 * sin(t * TwoPi * (14.0 + 36.0 * u))
      let s = sin(ph) * 0.7 + ((ph / TwoPi mod 1.0) * 2.0 - 1.0) * 0.22
      result[i] = float32(s * trem * pow(u, 1.4))

  of sfxHit:         # short metallic tick when your shot lands
    let n = secs(0.10)
    result = newSeq[float32](n)
    for i in 0 ..< n:
      let t = i.float / Sr
      let nz = noise(); l1 += lpCoef(2500.0) * (nz - l1)
      result[i] = float32((nz - l1) * exp(-t * 70.0) * 0.6 + sin(TwoPi * 1480.0 * t) * exp(-t * 48.0) * 0.5 +
                           sin(TwoPi * 610.0 * t) * exp(-t * 32.0) * 0.3)

  of sfxExplode, sfxBoom, sfxDeath:
    let big = kind != sfxExplode
    let dur = (if kind == sfxExplode: 1.0 elif kind == sfxBoom: 1.7 else: 2.2)
    let n = secs(dur)
    result = newSeq[float32](n)
    let decay = (if kind == sfxExplode: 4.3 elif kind == sfxBoom: 2.6 else: 2.0)
    for i in 0 ..< n:
      let t = i.float / Sr
      let fc = (if big: 90.0 else: 130.0) + (if big: 1700.0 else: 2600.0) * exp(-t * 5.0)
      let nz = noise()
      l1 += lpCoef(fc) * (nz - l1); l2 += lpCoef(fc) * (l1 - l2)     # steep low-pass, closes as it decays
      let rumble = l2 * 4.5 * exp(-t * decay) * min(1.0, t / 0.003)
      ph += TwoPi * (38.0 + 38.0 * exp(-t * 3.0)) / Sr
      let sub = sin(ph) * exp(-t * (decay * 0.9)) * 0.7
      let crack = (nz - l3) * exp(-t * 45.0) * 0.55
      l3 += lpCoef(4000.0) * (nz - l3)
      var s = rumble + sub + crack
      if kind == sfxBoom and t > 0.16: s += sin(ph * 0.5) * exp(-(t - 0.16) * 2.5) * 0.25     # second, deeper swell
      if kind == sfxDeath:
        ph2 += TwoPi * (520.0 * exp(-t * 1.9) + 30.0) / Sr
        s += (((ph2 / TwoPi mod 1.0) * 2.0 - 1.0) * 0.18) * exp(-t * 1.4)                  # falling power-down drone
      result[i] = float32(s)

  of sfxHurt:        # taking a hit: thud with a crunch
    let n = secs(0.30)
    result = newSeq[float32](n)
    for i in 0 ..< n:
      let t = i.float / Sr
      ph += TwoPi * (55.0 + 100.0 * exp(-t * 16.0)) / Sr
      let nz = noise(); l1 += lpCoef(900.0) * (nz - l1)
      ph2 += TwoPi * 92.0 / Sr
      result[i] = float32(sin(ph) * exp(-t * 13.0) * 0.9 + l1 * 2.2 * exp(-t * 17.0) +
                           ((ph2 / TwoPi mod 1.0) * 2.0 - 1.0) * exp(-t * 11.0) * 0.28)

  of sfxRepair:      # warm two-note rise
    let n = secs(0.50)
    result = newSeq[float32](n)
    for i in 0 ..< n:
      let t = i.float / Sr
      let a1 = min(1.0, t / 0.012) * exp(-t * 5.5)
      let t2 = max(0.0, t - 0.09)
      let a2 = min(1.0, t2 / 0.012) * exp(-t2 * 5.0) * (if t >= 0.09: 1.0 else: 0.0)
      result[i] = float32((sin(TwoPi * 523.25 * t) * 0.5 + sin(TwoPi * 1046.5 * t) * 0.1) * a1 +
                           (sin(TwoPi * 783.99 * t) * 0.5 + sin(TwoPi * 1567.98 * t) * 0.1) * a2)

  of sfxBoost:       # airy upward whoosh-chime
    let n = secs(0.42)
    result = newSeq[float32](n)
    for i in 0 ..< n:
      let t = i.float / Sr
      let u = t / 0.42
      ph += TwoPi * (330.0 * pow(5.0, u)) / Sr
      let nz = noise(); l1 += lpCoef(5000.0) * (nz - l1)
      let env = sin(PI * min(1.0, u * 1.15)) * (1.0 - u * 0.4)
      result[i] = float32((sin(ph) * 0.6 + (nz - l1) * 0.18) * env)

  of sfxScrap:       # bright coin-like ding
    let n = secs(0.28)
    result = newSeq[float32](n)
    for i in 0 ..< n:
      let t = i.float / Sr
      let att = min(1.0, t / 0.004)
      result[i] = float32((sin(TwoPi * 1567.98 * t) * 0.55 + sin(TwoPi * 2349.3 * t) * 0.3 + sin(TwoPi * 3136.0 * t) * 0.1) * exp(-t * 13.0) * att)

  of sfxLevelUp:     # four-note arpeggio, last note rings
    let n = secs(0.95)
    result = newSeq[float32](n)
    let notes = [523.25, 659.25, 783.99, 1046.5]
    for i in 0 ..< n:
      let t = i.float / Sr
      var s = 0.0
      for k in 0 .. 3:
        let t0 = k.float * 0.10
        if t >= t0:
          let tt = t - t0
          let dec = (if k == 3: 3.2 else: 9.0)
          let f = notes[k]
          s += (sin(TwoPi * f * tt) * 0.5 + sin(TwoPi * f * 2.0 * tt) * 0.2 + sin(TwoPi * f * 3.0 * tt) * 0.08) *
               exp(-tt * dec) * min(1.0, tt / 0.005)
      result[i] = float32(s)

  of sfxLand:        # heavy mechanical thud
    let n = secs(0.38)
    result = newSeq[float32](n)
    for i in 0 ..< n:
      let t = i.float / Sr
      ph += TwoPi * (38.0 + 80.0 * exp(-t * 14.0)) / Sr
      let nz = noise(); l1 += lpCoef(600.0) * (nz - l1)
      result[i] = float32(sin(ph) * exp(-t * 9.0) + l1 * 2.4 * exp(-t * 15.0) +
                           sin(TwoPi * 1750.0 * t) * exp(-t * 55.0) * 0.12)

  of sfxStep:        # servo clunk
    let n = secs(0.20)
    result = newSeq[float32](n)
    for i in 0 ..< n:
      let t = i.float / Sr
      ph += TwoPi * (46.0 + 52.0 * exp(-t * 28.0)) / Sr
      let nz = noise(); l1 += lpCoef(700.0) * (nz - l1)
      result[i] = float32(sin(ph) * exp(-t * 20.0) * 0.9 + l1 * 1.8 * exp(-t * 32.0) + sin(TwoPi * 1900.0 * t) * exp(-t * 70.0) * 0.18)

  of sfxDash:        # whoosh: band of noise sweeping up then back down
    let n = secs(0.55)
    result = newSeq[float32](n)
    for i in 0 ..< n:
      let t = i.float / Sr
      let u = t / 0.55
      let fc = 500.0 + 3000.0 * sin(PI * u)
      let nz = noise()
      l1 += lpCoef(fc) * (nz - l1); l2 += lpCoef(fc * 0.45) * (nz - l2)
      result[i] = float32((l1 - l2) * 3.0 * pow(sin(PI * u), 1.5))

  of sfxJump:        # booster ignition
    let n = secs(0.42)
    result = newSeq[float32](n)
    for i in 0 ..< n:
      let t = i.float / Sr
      let u = t / 0.42
      let fc = 260.0 + 2200.0 * u
      let nz = noise(); l1 += lpCoef(fc) * (nz - l1)
      ph += TwoPi * (110.0 + 160.0 * u) / Sr
      result[i] = float32((l1 * 3.0 + sin(ph) * 0.45) * min(1.0, t / 0.02) * exp(-t * 5.0))

  of sfxRaid:        # two-tone alarm, twice
    let n = secs(1.45)
    result = newSeq[float32](n)
    for i in 0 ..< n:
      let t = i.float / Sr
      let seg = int(t / 0.36)
      let f = (if seg mod 2 == 0: 660.0 else: 495.0)
      ph += TwoPi * f / Sr
      let s = ((ph / TwoPi mod 1.0) * 2.0 - 1.0)
      l1 += lpCoef(1300.0) * (s - l1)
      let local = t - seg.float * 0.36
      let env = min(1.0, local / 0.01) * (if local > 0.30: max(0.0, 1.0 - (local - 0.30) / 0.06) else: 1.0)
      result[i] = float32(l1 * env * (if seg < 4: 1.0 else: 0.0))

  of sfxLiberated:   # outpost cleared: bright rising chords
    let n = secs(1.60)
    result = newSeq[float32](n)
    let chordA = [261.63, 329.63, 392.0, 523.25]
    let chordB = [392.0, 493.88, 587.33, 783.99]
    for i in 0 ..< n:
      let t = i.float / Sr
      var s = 0.0
      for k in 0 .. 3:
        s += sin(TwoPi * chordA[k] * t) * exp(-t * 2.2) * min(1.0, t / 0.02)
        if t >= 0.28:
          let tt = t - 0.28
          s += (sin(TwoPi * chordB[k] * tt) + sin(TwoPi * chordB[k] * 2.0 * tt) * 0.25) * exp(-tt * 1.8) * min(1.0, tt / 0.02)
      result[i] = float32(s)

  result.finish()

# ---------------------------------------------------------------------------
# Continuous layer: wind + thrusters, rendered a block at a time so it can follow the player.
# ---------------------------------------------------------------------------

type
  Ambience* = object
    rng: Rand
    a, b, c, d, e: float
    ph, t: float
    curThrust, curDash, curWind: float

proc initAmbience*(): Ambience =
  result.rng = initRand(4242)
  result.curWind = 1.0

proc fill*(m: var Ambience, buf: var openArray[int16], thrust, dash, wind: float) =
  ## thrust/dash/wind are 0..1 targets; levels glide toward them so changes never click.
  let glide = 1.0 - exp(-1.0 / (0.12 * Sr))
  for i in 0 ..< buf.len:
    m.curThrust += (thrust - m.curThrust) * glide
    m.curDash += (dash - m.curDash) * glide
    m.curWind += (wind - m.curWind) * glide
    m.t += 1.0 / Sr
    let nz = m.rng.rand(2.0) - 1.0
    # wind: two slowly swelling low-passed layers
    m.a += lpCoef(420.0) * (nz - m.a)
    m.b += lpCoef(70.0) * (nz - m.b)
    let swell = 0.55 + 0.45 * sin(m.t * TwoPi * 0.11) * sin(m.t * TwoPi * 0.29 + 1.3)
    let windS = (m.a * 0.5 + m.b * 1.2) * swell * 0.16 * m.curWind
    # thrusters: rumble that opens up with power, a hiss on top and a low engine tone
    let th = m.curThrust
    m.c += lpCoef(160.0 + 900.0 * th) * (nz - m.c)
    m.d += lpCoef(2600.0) * (nz - m.d)
    m.ph += TwoPi * (58.0 + 26.0 * th) / Sr
    let hiss = (nz - m.d) * 0.09
    let thrustS = (m.c * 4.2 + hiss + sin(m.ph) * 0.42 + sin(m.ph * 2.01) * 0.14) * pow(th, 1.2) * 0.8
    # dash adds a broad rushing roar
    m.e += lpCoef(2600.0) * (nz - m.e)
    let dashS = m.e * 1.6 * m.curDash
    let s = tanh(windS + thrustS + dashS)
    buf[i] = int16(s * 30000.0)
