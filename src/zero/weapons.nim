# SPDX-License-Identifier: LicenseRef-ZEPSL-1.1
# This Source Code Form is subject to the terms of the Zero Engine Public Source
# License, v. 1.1. If a copy of the license was not distributed with this
# file, You can obtain one at https://zain-khan.dev/zeroengine/license/1.1/.

import std/[strutils, os]
import raylib, rlgl
import svg3d, anim3d, rig

type
  WeaponDef* = object
    name*: string
    modelPath*: string
    muzzleLocal*: Vector3
    gripLocal*: Vector3   # the point on the model that sits in the palm (model space)
    fireRate*: float32
    damage*: float32
    boltSpeed*: float32
    boltColor*: Color
    boltRadius*: float32
    stabilize*: float32
    rig*: Svg3dRig
    poseBuf*: PoseBuffer
    jmap*: JointMap
    idxMuzzle*: int
    idxGrip*: int
    clips*: seq[AnimClip]

proc defaultWeapon(): WeaponDef =
  result.name = "unnamed"
  result.fireRate = 0.14'f32
  result.damage = 22.0'f32
  result.boltSpeed = 58.0'f32
  result.boltColor = Color(r: 70, g: 190, b: 255, a: 230)
  result.boltRadius = 0.11'f32
  result.stabilize = 0.0'f32
  result.muzzleLocal = Vector3(x: 0, y: -0.05'f32, z: 0.88'f32)
  result.idxMuzzle = -1
  result.idxGrip = -1

proc wdefModelPath*(text: string): string =
  ## the `model` line of a .wdef (compile-time friendly, used to embed the model on Android)
  for raw in text.splitLines():
    let toks = raw.split("#")[0].strip().splitWhitespace()
    if toks.len >= 2 and toks[0].toLowerAscii() == "model": return toks[1]

proc parseWdef(text: string, w: var WeaponDef) =
  for raw in text.splitLines():
    let line = raw.split("#")[0].strip()
    if line.len == 0: continue
    let toks = line.splitWhitespace()
    if toks.len == 0: continue
    case toks[0].toLowerAscii()
    of "weapon":
      if toks.len >= 2: w.name = toks[1]
    of "model":
      if toks.len >= 2: w.modelPath = toks[1]
    of "muzzle":
      if toks.len >= 4:
        w.muzzleLocal = Vector3(
          x: parseFloat(toks[1]).float32,
          y: parseFloat(toks[2]).float32,
          z: parseFloat(toks[3]).float32)
    of "grip":
      if toks.len >= 4:
        w.gripLocal = Vector3(
          x: parseFloat(toks[1]).float32,
          y: parseFloat(toks[2]).float32,
          z: parseFloat(toks[3]).float32)
    of "fire_rate":
      if toks.len >= 2: w.fireRate = parseFloat(toks[1]).float32
    of "damage":
      if toks.len >= 2: w.damage = parseFloat(toks[1]).float32
    of "bolt_speed":
      if toks.len >= 2: w.boltSpeed = parseFloat(toks[1]).float32
    of "bolt_radius":
      if toks.len >= 2: w.boltRadius = parseFloat(toks[1]).float32
    of "stabilize":
      if toks.len >= 2: w.stabilize = parseFloat(toks[1]).float32
    of "bolt_color":
      if toks.len >= 4:
        w.boltColor = Color(
          r: parseHexInt(toks[1]).uint8,
          g: parseHexInt(toks[2]).uint8,
          b: parseHexInt(toks[3]).uint8,
          a: 230)

proc attachRig(w: var WeaponDef, rig: sink Svg3dRig) =
  w.rig = rig
  w.jmap = buildJointMap(w.rig)
  w.poseBuf = newPoseBuffer(w.rig)
  w.idxMuzzle = w.jmap.idx("muzzle")
  w.idxGrip = w.jmap.idx("grip")

proc loadWeapon*(wdefPath: string, palette: openArray[Color]): WeaponDef =
  ## Desktop: reads the .wdef and its model from disk at runtime.
  result = defaultWeapon()
  if not fileExists(wdefPath):
    return
  parseWdef(readFile(wdefPath), result)
  if result.modelPath.len > 0 and fileExists(result.modelPath):
    result.attachRig(loadSvg3dRig(result.modelPath, palette))
    let animPath = wdefPath.changeFileExt(".3danim")
    if fileExists(animPath):
      result.clips = loadAnim3d(animPath, result.rig)

template loadWeaponAsset*(wdefPath: static string, palette: openArray[Color]): WeaponDef =
  ## Use this one in the game. On Android the .wdef and its model are embedded at compile time
  ## (APK assets can't be read with fileExists/readFile); elsewhere it just calls loadWeapon.
  ## Build with -d:embedAssets to test the embedded path on desktop.
  when defined(android) or defined(embedAssets):
    block:
      var w = defaultWeapon()
      const wtext = staticRead(wdefPath)
      parseWdef(wtext, w)
      const mfile = wdefModelPath(wtext)
      when mfile.len > 0:
        const mraw = staticRead(mfile)
        let bytes = when mraw.len >= 5 and mraw[0 .. 3] == "3DSV": cast[seq[uint8]](@(mraw[5 .. ^1]))
                    else: textToBinarySvg3d(mraw)
        w.attachRig(decodeSvg3dRig(bytes, palette))
      w
  else:
    loadWeapon(wdefPath, palette)

proc weaponRoot*(w: WeaponDef, slotWorld: Matrix): Matrix =
  ## slot * translate(-grip): puts the model's grip point at the slot (the palm)
  let g = w.gripLocal
  result = slotWorld
  result.m12 = slotWorld.m12 - (slotWorld.m0 * g.x + slotWorld.m4 * g.y + slotWorld.m8 * g.z)
  result.m13 = slotWorld.m13 - (slotWorld.m1 * g.x + slotWorld.m5 * g.y + slotWorld.m9 * g.z)
  result.m14 = slotWorld.m14 - (slotWorld.m2 * g.x + slotWorld.m6 * g.y + slotWorld.m10 * g.z)

proc muzzleWorld*(w: WeaponDef, slotWorld: Matrix): Vector3 =
  ## World position of the barrel tip. A `muzzle` joint in the model is authoritative (jointWorldPoint
  ## already adds its pivot, so no extra offset); the .wdef `muzzle` line is the fallback, measured from the grip.
  let root = w.weaponRoot(slotWorld)
  if w.idxMuzzle >= 0:
    w.rig.jointWorldPoint(w.poseBuf.current, w.idxMuzzle, Vector3(), root)
  elif w.idxGrip >= 0:
    w.rig.jointWorldPoint(w.poseBuf.current, w.idxGrip, w.muzzleLocal, root)
  else:
    Vector3(
      x: root.m0 * w.muzzleLocal.x + root.m4 * w.muzzleLocal.y + root.m8 * w.muzzleLocal.z + root.m12,
      y: root.m1 * w.muzzleLocal.x + root.m5 * w.muzzleLocal.y + root.m9 * w.muzzleLocal.z + root.m13,
      z: root.m2 * w.muzzleLocal.x + root.m6 * w.muzzleLocal.y + root.m10 * w.muzzleLocal.z + root.m14)

proc matToArray(m: Matrix): array[16, float32] =
  [m.m0,  m.m1,  m.m2,  m.m3,
   m.m4,  m.m5,  m.m6,  m.m7,
   m.m8,  m.m9,  m.m10, m.m11,
   m.m12, m.m13, m.m14, m.m15]

proc drawWeaponNode(rig: var Svg3dRig, poses: openArray[JointPose], idx: int,
                    celShader: var Shader, matTypeLoc: ShaderLocation, plainMat: Material) =
  template joint: untyped = rig.joints[idx]
  let pose = if idx < poses.len: poses[idx] else: JointPose()
  rlgl.pushMatrix()
  translatef(joint.pivot.x + pose.offset.x, joint.pivot.y + pose.offset.y, joint.pivot.z + pose.offset.z)
  rotatef(pose.rot.z, 0, 0, 1)
  rotatef(pose.rot.y, 0, 1, 0)
  rotatef(pose.rot.x, 1, 0, 0)
  translatef(-joint.pivot.x, -joint.pivot.y, -joint.pivot.z)
  for i in 0 ..< joint.model.meshes.len:
    setShaderValue(celShader, matTypeLoc, joint.model.materialIds[i].int32)
    drawMesh(joint.model.meshes[i], plainMat, Matrix(m0: 1, m5: 1, m10: 1, m15: 1))
  for c in 0 ..< rig.joints.len:
    if rig.joints[c].parent == idx:
      drawWeaponNode(rig, poses, c, celShader, matTypeLoc, plainMat)
  rlgl.popMatrix()

proc drawWeaponAtSlot*(w: var WeaponDef, slotWorld: Matrix, celShader: var Shader,
                       matTypeLoc: ShaderLocation, plainMat: Material) =
  if w.rig.joints.len == 0: return
  rlgl.pushMatrix()
  var m16 = matToArray(w.weaponRoot(slotWorld))
  rlgl.multMatrixf(m16)
  for i in 0 ..< w.rig.joints.len:
    if w.rig.joints[i].parent < 0:
      drawWeaponNode(w.rig, w.poseBuf.current, i, celShader, matTypeLoc, plainMat)
  rlgl.popMatrix()
