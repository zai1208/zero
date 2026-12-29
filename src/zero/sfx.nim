# SPDX-License-Identifier: LicenseRef-ZEPSL-1.1
# This Source Code Form is subject to the terms of the Zero Engine Public Source
# License, v. 1.1. If a copy of the license was not distributed with this
# file, You can obtain one at https://zain-khan.dev/zeroengine/license/1.1/.

## Game audio: synthesised effects (see sfxsynth.nim), positional playback, and a streamed
## wind + thruster layer that follows the player. No audio files, so nothing to ship or embed.
##
##   initSfx()                          once, after the window exists
##   setListener(camPos, camTarget)     every frame
##   play(sfxHit) / playAt(sfxBoom, worldPos, ...)
##   updateSfx(thrust, dash)            every frame (0..1 levels)
##
## Build with -d:noAudio to compile all of it out (the calls stay, they just do nothing).
import std/math
import sfxsynth
export Sfx

when defined(noAudio):
  import raylib
  proc initSfx*() = discard
  proc setListener*(camPos, camTarget: Vector3) = discard
  proc play*(k: Sfx, vol = 1.0'f32, pitch = 1.0'f32) = discard
  proc playAt*(k: Sfx, pos: Vector3, vol = 1.0'f32, pitch = 1.0'f32) = discard
  proc updateSfx*(thrust, dash: float32) = discard
  proc toggleMute*() = discard
  proc shutdownSfx*() = discard
else:
  import std/random
  import raylib

  const
    TargetDb = -20.0            # every effect is levelled to this RMS first, then `Mix` is applied
    MaxHearDist = 100.0'f32
    StreamFrames = 2048

  # relative loudness after levelling (taste), voices in the pool (overlap), and the minimum gap between triggers
  const Mix: array[Sfx, float32] = [
    sfxFire: 0.90, sfxEnemyFire: 0.80, sfxCharge: 0.55, sfxHit: 0.50, sfxExplode: 1.00, sfxBoom: 1.00,
    sfxHurt: 0.90, sfxRepair: 0.60, sfxBoost: 0.60, sfxScrap: 0.55, sfxLevelUp: 0.70, sfxLand: 0.90,
    sfxStep: 0.45, sfxDash: 0.60, sfxJump: 0.70, sfxRaid: 0.70, sfxLiberated: 0.80, sfxDeath: 1.00]
  const Pool: array[Sfx, int] = [
    sfxFire: 6, sfxEnemyFire: 4, sfxCharge: 4, sfxHit: 4, sfxExplode: 3, sfxBoom: 2,
    sfxHurt: 2, sfxRepair: 2, sfxBoost: 2, sfxScrap: 3, sfxLevelUp: 1, sfxLand: 2,
    sfxStep: 2, sfxDash: 1, sfxJump: 1, sfxRaid: 1, sfxLiberated: 1, sfxDeath: 1]
  const MinGap: array[Sfx, float] = [
    sfxFire: 0.0, sfxEnemyFire: 0.05, sfxCharge: 0.12, sfxHit: 0.035, sfxExplode: 0.05, sfxBoom: 0.2,
    sfxHurt: 0.12, sfxRepair: 0.05, sfxBoost: 0.05, sfxScrap: 0.04, sfxLevelUp: 0.5, sfxLand: 0.15,
    sfxStep: 0.12, sfxDash: 0.3, sfxJump: 0.15, sfxRaid: 2.0, sfxLiberated: 1.0, sfxDeath: 1.0]

  type
    Voice = object
      base: Sound
      aliases: seq[SoundAlias]
      next: int
      gain: float32
      lastPlayed: float64
    State = object
      ready, muted: bool
      voices: array[Sfx, Voice]
      stream: AudioStream
      amb: Ambience
      buf: seq[int16]
      listenerPos, listenerRight: Vector3

  # Lives on the heap and is never freed: the OS reclaims it at exit, which avoids unloading
  # sounds after the audio device has already been closed.
  var S: ptr State

  proc c_malloc(size: csize_t): pointer {.importc: "malloc", header: "<stdlib.h>".}

  proc toSound(samples: seq[float32]): Sound =
    let mem = c_malloc(csize_t(samples.len * 2))   # raylib frees Wave data with free(), so malloc it
    let p = cast[ptr UncheckedArray[int16]](mem)
    for i, x in samples: p[i] = int16(clamp(x, -1.0'f32, 1.0'f32) * 32767.0'f32)
    let w = Wave(frameCount: uint32(samples.len), sampleRate: uint32(SampleRate), sampleSize: 16'u32, channels: 1'u32, data: mem)
    result = loadSoundFromWave(w)                  # copies the samples; `w` frees ours when it goes out of scope

  proc initSfx*() =
    S = create(State)
    initAudioDevice()
    if not isAudioDeviceReady(): return            # no sound hardware: everything below stays a no-op
    S.ready = true
    setMasterVolume(0.9)
    S.listenerRight = Vector3(x: 1.0)
    for k in Sfx:
      let samples = synth(k)
      var sum = 0.0
      for x in samples: sum += float(x) * float(x)
      let rmsDb = 10.0 * log10(max(1e-9, sum / max(1, samples.len).float))
      S.voices[k].gain = float32(clamp(pow(10.0, (TargetDb - rmsDb) / 20.0), 0.05, 1.0)) * Mix[k]
      S.voices[k].base = toSound(samples)
      for _ in 1 ..< Pool[k]:
        S.voices[k].aliases.add(loadSoundAlias(S.voices[k].base))
    # wind + thrusters stream in small blocks so they can follow the player
    setAudioStreamBufferSizeDefault(StreamFrames.int32)
    S.stream = loadAudioStream(uint32(SampleRate), 16'u32, 1'u32)
    S.amb = initAmbience()
    S.buf = newSeq[int16](StreamFrames)
    for _ in 0 .. 1:
      S.amb.fill(S.buf, 0.0, 0.0, 1.0)
      updateAudioStream(S.stream, S.buf)
    setAudioStreamVolume(S.stream, 0.8)
    playAudioStream(S.stream)

  proc setListener*(camPos, camTarget: Vector3) =
    if S == nil or not S.ready: return
    let fx = camTarget.x - camPos.x; let fz = camTarget.z - camPos.z
    let l = max(sqrt(fx * fx + fz * fz), 0.001'f32)
    S.listenerPos = camPos
    S.listenerRight = Vector3(x: -fz / l, y: 0.0'f32, z: fx / l)   # screen-right on the ground plane

  proc trigger(s: Sound, vol, pitch, pan: float32) =
    setSoundVolume(s, vol)
    setSoundPitch(s, pitch)
    setSoundPan(s, pan)
    playSound(s)

  proc playRaw(k: Sfx, vol, pitch, pan: float32) =
    if S == nil or not S.ready or S.muted or vol < 0.004'f32: return
    let now = getTime()
    if now - S.voices[k].lastPlayed < MinGap[k]: return
    S.voices[k].lastPlayed = now
    when defined(sfxLog): echo "SFX ", k
    let idx = S.voices[k].next
    S.voices[k].next = (idx + 1) mod (1 + S.voices[k].aliases.len)
    let v = vol * S.voices[k].gain
    if idx == 0: trigger(S.voices[k].base, v, pitch, pan)
    else: trigger(Sound(S.voices[k].aliases[idx - 1]), v, pitch, pan)

  proc play*(k: Sfx, vol = 1.0'f32, pitch = 1.0'f32) =
    ## non-positional (UI, your own mecha). A touch of random pitch keeps repeats from sounding canned.
    playRaw(k, vol, pitch * rand(0.97'f32 .. 1.03'f32), 0.0'f32)

  proc playAt*(k: Sfx, pos: Vector3, vol = 1.0'f32, pitch = 1.0'f32) =
    ## positional: volume falls off with distance, pan follows the camera's left/right
    if S == nil or not S.ready: return
    let dx = pos.x - S.listenerPos.x; let dy = pos.y - S.listenerPos.y; let dz = pos.z - S.listenerPos.z
    let d = sqrt(dx * dx + dy * dy + dz * dz)
    if d >= MaxHearDist: return
    let att = if d < 8.0'f32: 1.0'f32 else: pow(1.0'f32 - (d - 8.0'f32) / (MaxHearDist - 8.0'f32), 2.0'f32)
    let flat = max(sqrt(dx * dx + dz * dz), 0.001'f32)
    let pan = clamp((dx * S.listenerRight.x + dz * S.listenerRight.z) / flat, -1.0'f32, 1.0'f32) * min(1.0'f32, d / 10.0'f32) * 0.85'f32
    playRaw(k, vol * att, pitch * rand(0.97'f32 .. 1.03'f32), pan)

  proc updateSfx*(thrust, dash: float32) =
    ## keep the wind/thruster stream fed; levels glide, so call this with raw 0..1 targets every frame
    if S == nil or not S.ready: return
    var guard = 0
    while guard < 3 and isAudioStreamProcessed(S.stream):
      S.amb.fill(S.buf, thrust.float, dash.float, (if S.muted: 0.0 else: 1.0))
      updateAudioStream(S.stream, S.buf)
      inc guard

  proc toggleMute*() =
    if S == nil or not S.ready: return
    S.muted = not S.muted
    setMasterVolume(if S.muted: 0.0'f32 else: 0.9'f32)

  proc shutdownSfx*() =
    if S != nil and S.ready:
      closeAudioDevice()
      S.ready = false
