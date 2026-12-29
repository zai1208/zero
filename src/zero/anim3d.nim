# SPDX-License-Identifier: LicenseRef-ZEPSL-1.1
# This Source Code Form is subject to the terms of the Zero Engine Public Source
# License, v. 1.1. If a copy of the license was not distributed with this
# file, You can obtain one at https://zain-khan.dev/zeroengine/license/1.1/.

import std/[math, strutils]
import raylib
import svg3d

type
  JointPose* = object
    rot*: Vector3
    offset*: Vector3

  AnimKey* = object
    time*: float32
    poses*: seq[JointPose] # Indexed 1-to-1 with rig.joints

  AnimClip* = object
    name*: string
    duration*: float32
    loop*: bool
    keys*: seq[AnimKey]

proc findJointIndex(rig: Svg3dRig, name: string): int =
  for i, j in rig.joints:
    if j.name == name: return i
  return -1

proc parseAnim3d*(text: string, rig: Svg3dRig): seq[AnimClip] =
  var curClip: AnimClip
  var hasClip = false
  var curKey: AnimKey
  var hasKey = false

  template flushKey() =
    if hasKey and hasClip:
      curClip.keys.add(curKey)
      hasKey = false

  template flushClip() =
    flushKey()
    if hasClip:
      if curClip.duration <= 0.0'f32 and curClip.keys.len > 0:
        curClip.duration = curClip.keys[^1].time
      result.add(curClip)
      hasClip = false

  for raw in text.splitLines():
    let clean = raw.split("#")[0].strip()
    if clean.len == 0: continue
    let toks = clean.splitWhitespace()

    case toks[0].toLowerAscii()
    of "clip":
      flushClip()
      curClip = AnimClip(
        name: if toks.len >= 2: toks[1] else: "default",
        duration: if toks.len >= 3: parseFloat(toks[2]).float32 else: 1.0'f32,
        loop: toks.len < 4 or toks[3].toLowerAscii() != "once"
      )
      hasClip = true
    of "key":
      if not hasClip:
        curClip = AnimClip(name: "default", duration: 1.0'f32, loop: true)
        hasClip = true
      flushKey()
      curKey = AnimKey(
        time: if toks.len >= 2: parseFloat(toks[1]).float32 else: 0.0'f32,
        poses: newSeq[JointPose](rig.joints.len)
      )
      hasKey = true
    else:
      if hasKey and toks.len >= 4:
        let jIdx = rig.findJointIndex(toks[0])
        if jIdx >= 0:
          curKey.poses[jIdx].rot = Vector3(
            x: parseFloat(toks[1]).float32,
            y: parseFloat(toks[2]).float32,
            z: parseFloat(toks[3]).float32
          )
          if toks.len >= 7:
            curKey.poses[jIdx].offset = Vector3(
              x: parseFloat(toks[4]).float32,
              y: parseFloat(toks[5]).float32,
              z: parseFloat(toks[6]).float32
            )

  flushClip()

proc loadAnim3d*(path: string, rig: Svg3dRig): seq[AnimClip] =
  parseAnim3d(readFile(path), rig)

proc lerpV3(a, b: Vector3, t: float32): Vector3 =
  Vector3(
    x: a.x + (b.x - a.x) * t,
    y: a.y + (b.y - a.y) * t,
    z: a.z + (b.z - a.z) * t
  )

proc sampleClip*(clip: AnimClip, timeSec: float32, dstPoses: var seq[JointPose]) =
  if clip.keys.len == 0: return
  if dstPoses.len != clip.keys[0].poses.len:
    dstPoses.setLen(clip.keys[0].poses.len)

  let dur = max(clip.duration, 0.0001'f32)
  let t = if clip.loop: timeSec mod dur else: clamp(timeSec, 0.0'f32, dur)

  if clip.keys.len == 1 or t <= clip.keys[0].time:
    dstPoses = clip.keys[0].poses
    return

  var k0 = clip.keys.high
  var k1 = 0
  for i in 0 ..< clip.keys.high:
    if t >= clip.keys[i].time and t <= clip.keys[i + 1].time:
      k0 = i
      k1 = i + 1
      break

  let t0 = clip.keys[k0].time
  let t1 = if k1 == 0 and clip.loop: dur else: clip.keys[k1].time
  let span = max(t1 - t0, 0.0001'f32)
  let alpha = clamp((t - t0) / span, 0.0'f32, 1.0'f32)
  # Smoothstep ease for natural keyframe transitions
  let smooth = alpha * alpha * (3.0'f32 - 2.0'f32 * alpha)

  for j in 0 ..< dstPoses.len:
    dstPoses[j].rot = lerpV3(clip.keys[k0].poses[j].rot, clip.keys[k1].poses[j].rot, smooth)
    dstPoses[j].offset = lerpV3(clip.keys[k0].poses[j].offset, clip.keys[k1].poses[j].offset, smooth)
