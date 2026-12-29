# SPDX-License-Identifier: LicenseRef-ZEPSL-1.1
# This Source Code Form is subject to the terms of the Zero Engine Public Source
# License, v. 1.1. If a copy of the license was not distributed with this
# file, You can obtain one at https://zain-khan.dev/zeroengine/license/1.1/.

import raylib, rlgl, svg3d, anim3d, std/[math, tables]

type
  JointMap* = Table[string, int]

  PoseBuffer* = object
    target*: seq[JointPose]
    current*: seq[JointPose]

  RigRenderOpts* = object
    litShader*: ptr Shader
    outlineShader*: Shader
    outlineColor*: Color
    backfaceCull*: bool

# ---------------------------------------------------------------------------
# 1. Joint Lookup & Pose Buffer Lifecycle
# ---------------------------------------------------------------------------

proc buildJointMap*(rig: Svg3dRig): JointMap =
  result = initTable[string, int]()
  for i, j in rig.joints:
    result[j.name] = i

proc idx*(map: JointMap, name: string): int =
  map.getOrDefault(name, -1)

proc newPoseBuffer*(rig: Svg3dRig): PoseBuffer =
  let n = rig.joints.len
  result.target = newSeq[JointPose](n)
  result.current = newSeq[JointPose](n)
  for i in 0 ..< n:
    result.target[i] = JointPose()
    result.current[i] = JointPose()

proc resetTarget*(buf: var PoseBuffer) =
  for i in 0 ..< buf.target.len:
    buf.target[i] = JointPose(
      offset: Vector3(x: 0, y: 0, z: 0),
      rot: Vector3(x: 0, y: 0, z: 0)
    )

# ---------------------------------------------------------------------------
# 2. Composable Pose Blending & Physics Impulses
# ---------------------------------------------------------------------------

proc applyClip*(buf: var PoseBuffer, rig: Svg3dRig, clip: AnimClip, time: float32, weight: float32 = 1.0'f32) =
  var sampled = newSeq[JointPose](rig.joints.len)
  sampleClip(clip, time, sampled)
  let limit = min(buf.target.len, sampled.len)
  for i in 0 ..< limit:
    buf.target[i].offset.x += sampled[i].offset.x * weight
    buf.target[i].offset.y += sampled[i].offset.y * weight
    buf.target[i].offset.z += sampled[i].offset.z * weight
    buf.target[i].rot.x += sampled[i].rot.x * weight
    buf.target[i].rot.y += sampled[i].rot.y * weight
    buf.target[i].rot.z += sampled[i].rot.z * weight

proc addRot*(buf: var PoseBuffer, jointIdx: int, pitch: float32 = 0, yaw: float32 = 0, roll: float32 = 0) =
  if jointIdx < 0 or jointIdx >= buf.target.len: return
  buf.target[jointIdx].rot.x += pitch
  buf.target[jointIdx].rot.y += yaw
  buf.target[jointIdx].rot.z += roll

proc addOffset*(buf: var PoseBuffer, jointIdx: int, dx: float32 = 0, dy: float32 = 0, dz: float32 = 0) =
  if jointIdx < 0 or jointIdx >= buf.target.len: return
  buf.target[jointIdx].offset.x += dx
  buf.target[jointIdx].offset.y += dy
  buf.target[jointIdx].offset.z += dz

proc setRot*(buf: var PoseBuffer, jointIdx: int, pitch, yaw, roll: float32) =
  if jointIdx < 0 or jointIdx >= buf.target.len: return
  buf.target[jointIdx].rot = Vector3(x: pitch, y: yaw, z: roll)

proc blendRot*(buf: var PoseBuffer, jointIdx: int, pitch, yaw, roll: float32, alpha: float32) =
  if jointIdx < 0 or jointIdx >= buf.target.len: return
  let a = clamp(alpha, 0.0'f32, 1.0'f32)
  buf.target[jointIdx].rot.x += (pitch - buf.target[jointIdx].rot.x) * a
  buf.target[jointIdx].rot.y += (yaw - buf.target[jointIdx].rot.y) * a
  buf.target[jointIdx].rot.z += (roll - buf.target[jointIdx].rot.z) * a

proc smooth*(buf: var PoseBuffer, dt: float32, sharpness: float32 = 16.0'f32) =
  let alpha = 1.0'f32 - exp(-sharpness * dt)
  let limit = min(buf.current.len, buf.target.len)
  for i in 0 ..< limit:
    buf.current[i].offset.x += (buf.target[i].offset.x - buf.current[i].offset.x) * alpha
    buf.current[i].offset.y += (buf.target[i].offset.y - buf.current[i].offset.y) * alpha
    buf.current[i].offset.z += (buf.target[i].offset.z - buf.current[i].offset.z) * alpha
    buf.current[i].rot.x += (buf.target[i].rot.x - buf.current[i].rot.x) * alpha
    buf.current[i].rot.y += (buf.target[i].rot.y - buf.current[i].rot.y) * alpha
    buf.current[i].rot.z += (buf.target[i].rot.z - buf.current[i].rot.z) * alpha

# ---------------------------------------------------------------------------
# 2b. AMBAC: swing limb mass to steer attitude while airborne
# ---------------------------------------------------------------------------

type
  Spring = object
    x, v: float32

  AmbacState* = object
    pitch, roll, yaw, lift: Spring
    blend*: float32 # 0 = grounded, 1 = fully airborne

proc step(s: var Spring, target, dt: float32) =
  # Slightly under-damped, so limbs overshoot and settle like heavy machinery
  s.v += ((target - s.x) * 70.0'f32 - s.v * 9.0'f32) * dt
  s.x += s.v * dt

proc updateAmbac*(a: var AmbacState, dt: float32, airborne: bool,
                  velSide, velY, accFwd, accSide, yawRate: float32) =
  ## velSide/accSide are positive towards the mecha's left (+x). yawRate is deg/s.
  a.blend += ((if airborne: 1.0'f32 else: 0.0'f32) - a.blend) * (1.0'f32 - exp(-9.0'f32 * dt))
  a.pitch.step(clamp(accFwd / 40.0'f32, -1.0'f32, 1.0'f32), dt)
  a.roll.step(clamp(accSide / 40.0'f32 + velSide / 30.0'f32, -1.0'f32, 1.0'f32), dt)
  a.yaw.step(clamp(yawRate / 240.0'f32, -1.0'f32, 1.0'f32), dt)
  a.lift.step(clamp(velY / 13.0'f32, -1.0'f32, 1.0'f32), dt)

proc applyAmbac*(buf: var PoseBuffer, map: JointMap, a: AmbacState, velFwd, time: float32) =
  let w = a.blend
  if w < 0.01'f32: return
  let f = clamp(velFwd / 26.0'f32, -1.0'f32, 1.0'f32)
  let p = a.pitch.x; let r = a.roll.x; let y = a.yaw.x; let u = a.lift.x
  let fall = max(0.0'f32, -u)
  let idle = sin(time * 2.3'f32) * 3.0'f32 # hover trim

  template j(name: string, pit, yw, rl: float32) =
    buf.addRot(map.idx(name), pitch = (pit) * w, yaw = (yw) * w, roll = (rl) * w)

  j("pelvis", 16.0'f32 * f + 9.0'f32 * p, 0.0'f32, -20.0'f32 * r)
  j("torso", -5.0'f32 * f - 9.0'f32 * p - 5.0'f32 * u, 18.0'f32 * y, 6.0'f32 * r)
  j("head", -9.0'f32 * f + 4.0'f32 * u, 10.0'f32 * y, 9.0'f32 * r)

  # Legs carry the most mass: trail on acceleration, kick forward to brake, scissor to turn
  let legPitch = 4.0'f32 + 18.0'f32 * f + 32.0'f32 * p - 22.0'f32 * fall + idle
  j("leg_r", legPitch - 14.0'f32 + 32.0'f32 * y, 0.0'f32, clamp(-6.0'f32 - 28.0'f32 * r, -40.0'f32, 4.0'f32))
  j("leg_l", legPitch + 8.0'f32 - 32.0'f32 * y, 0.0'f32, clamp(6.0'f32 - 28.0'f32 * r, -4.0'f32, 40.0'f32))
  j("knee_r", 46.0'f32 + 20.0'f32 * fall - 18.0'f32 * max(0.0'f32, u) + 20.0'f32 * abs(p), 0.0'f32, 0.0'f32)
  j("knee_l", 18.0'f32 + 32.0'f32 * fall + 14.0'f32 * abs(y), 0.0'f32, 0.0'f32)
  j("foot_r", 18.0'f32, 0.0'f32, 0.0'f32)
  j("foot_l", 26.0'f32, 0.0'f32, 0.0'f32)

  # Arms counter-swing against the legs
  let armPitch = 8.0'f32 + 16.0'f32 * f + 28.0'f32 * p - idle
  j("arm_r", armPitch - 38.0'f32 * y, 0.0'f32, -24.0'f32 - 24.0'f32 * fall - 26.0'f32 * max(0.0'f32, r))
  j("arm_l", armPitch + 38.0'f32 * y, 0.0'f32, 24.0'f32 + 24.0'f32 * fall + 26.0'f32 * max(0.0'f32, -r))
  j("elbow_r", -28.0'f32 - 18.0'f32 * abs(p), 0.0'f32, 0.0'f32)
  j("elbow_l", -36.0'f32 - 18.0'f32 * abs(y), 0.0'f32, 0.0'f32)

# ---------------------------------------------------------------------------
# 3. Forward Kinematics & Ground-Locking
# ---------------------------------------------------------------------------

proc jointTransform*(rig: Svg3dRig, poses: openArray[JointPose], jointIdx: int, rootTransform: Matrix = Matrix(m0: 1, m5: 1, m10: 1, m15: 1)): Matrix =
  if jointIdx < 0 or jointIdx >= rig.joints.len:
    return rootTransform

  var chain: array[32, int]
  var count = 0
  var curr = jointIdx
  while curr >= 0 and curr < rig.joints.len and count < 32:
    chain[count] = curr
    inc count
    curr = rig.joints[curr].parent

  result = rootTransform
  for k in countdown(count - 1, 0):
    let idx = chain[k]
    let j = rig.joints[idx]
    let p = if idx < poses.len: poses[idx] else: JointPose()
    let radX = degToRad(p.rot.x)
    let radY = degToRad(p.rot.y)
    let radZ = degToRad(p.rot.z)
    let cx = cos(radX); let sx = sin(radX)
    let cy = cos(radY); let sy = sin(radY)
    let cz = cos(radZ); let sz = sin(radZ)

    let r00 = cy * cz
    let r01 = cz * sx * sy - cx * sz
    let r02 = cx * cz * sy + sx * sz
    let r10 = cy * sz
    let r11 = cx * cz + sx * sy * sz
    let r12 = -cz * sx + cx * sy * sz
    let r20 = -sy
    let r21 = cy * sx
    let r22 = cx * cy

    let tx = j.pivot.x + p.offset.x - (r00 * j.pivot.x + r01 * j.pivot.y + r02 * j.pivot.z)
    let ty = j.pivot.y + p.offset.y - (r10 * j.pivot.x + r11 * j.pivot.y + r12 * j.pivot.z)
    let tz = j.pivot.z + p.offset.z - (r20 * j.pivot.x + r21 * j.pivot.y + r22 * j.pivot.z)

    let m = Matrix(
      m0: r00, m4: r01, m8:  r02, m12: tx,
      m1: r10, m5: r11, m9:  r12, m13: ty,
      m2: r20, m6: r21, m10: r22, m14: tz,
      m3: 0,               m7: 0,               m11: 0,               m15: 1
    )
    result = Matrix(
      m0: result.m0*m.m0 + result.m4*m.m1 + result.m8*m.m2,
      m4: result.m0*m.m4 + result.m4*m.m5 + result.m8*m.m6,
      m8: result.m0*m.m8 + result.m4*m.m9 + result.m8*m.m10,
      m12: result.m0*m.m12 + result.m4*m.m13 + result.m8*m.m14 + result.m12,
      m1: result.m1*m.m0 + result.m5*m.m1 + result.m9*m.m2,
      m5: result.m1*m.m4 + result.m5*m.m5 + result.m9*m.m6,
      m9: result.m1*m.m8 + result.m5*m.m9 + result.m9*m.m10,
      m13: result.m1*m.m12 + result.m5*m.m13 + result.m9*m.m14 + result.m13,
      m2: result.m2*m.m0 + result.m6*m.m1 + result.m10*m.m2,
      m6: result.m2*m.m4 + result.m6*m.m5 + result.m10*m.m6,
      m10: result.m2*m.m8 + result.m6*m.m9 + result.m10*m.m10,
      m14: result.m2*m.m12 + result.m6*m.m13 + result.m10*m.m14 + result.m14,
      m3: 0, m7: 0, m11: 0, m15: 1
    )

proc jointWorldPoint*(rig: Svg3dRig, poses: openArray[JointPose], jointIdx: int, localOffset: Vector3 = Vector3(), rootTransform: Matrix = Matrix(m0: 1, m5: 1, m10: 1, m15: 1)): Vector3 =
  let m = jointTransform(rig, poses, jointIdx, rootTransform)
  let p = if jointIdx >= 0 and jointIdx < rig.joints.len:
    Vector3(
      x: rig.joints[jointIdx].pivot.x + localOffset.x,
      y: rig.joints[jointIdx].pivot.y + localOffset.y,
      z: rig.joints[jointIdx].pivot.z + localOffset.z
    )
  else:
    localOffset
  result = Vector3(
    x: m.m0 * p.x + m.m4 * p.y + m.m8 * p.z + m.m12,
    y: m.m1 * p.x + m.m5 * p.y + m.m9 * p.z + m.m13,
    z: m.m2 * p.x + m.m6 * p.y + m.m10 * p.z + m.m14
  )

proc solveGroundLock*(buf: var PoseBuffer, rig: Svg3dRig, rootIdx: int, contactJoints: openArray[int], soleDrop: float32 = 0.0'f32, groundY: float32 = 0.0'f32) =
  ## Shifts `rootIdx` vertically so the lowest contact joint rests flush at `groundY`.
  if rootIdx < 0 or rootIdx >= buf.current.len or contactJoints.len == 0: return
  var lowestY = 1e9'f32
  for jIdx in contactJoints:
    if jIdx >= 0 and jIdx < rig.joints.len:
      let worldPos = jointWorldPoint(rig, buf.current, jIdx, Vector3(y: -soleDrop))
      if worldPos.y < lowestY:
        lowestY = worldPos.y
  if lowestY < 1e8'f32:
    buf.current[rootIdx].offset.y += (groundY - lowestY)

# ---------------------------------------------------------------------------
# 4. Hierarchical Rig Renderer (Cel-Shaded + Inverted-Hull Outlines)
# ---------------------------------------------------------------------------

proc drawJointNode(rig: Svg3dRig, idx: int, poses: openArray[JointPose], opts: RigRenderOpts) =
  let joint = rig.joints[idx]
  let pose = if idx < poses.len: poses[idx] else: JointPose()

  pushMatrix()
  translatef(joint.pivot.x + pose.offset.x, joint.pivot.y + pose.offset.y, joint.pivot.z + pose.offset.z)
  rotatef(pose.rot.z, 0, 0, 1)
  rotatef(pose.rot.y, 0, 1, 0)
  rotatef(pose.rot.x, 1, 0, 0)
  translatef(-joint.pivot.x, -joint.pivot.y, -joint.pivot.z)

  if joint.model.meshes.len > 0:
    let ident = Matrix(m0: 1, m5: 1, m10: 1, m15: 1)
    var mat = loadMaterialDefault()
    if opts.litShader != nil and opts.litShader[].id > 0:
      beginShaderMode(opts.litShader[])
    for m in joint.model.meshes:
      drawMesh(m, mat, ident)
    if opts.litShader != nil and opts.litShader[].id > 0:
      endShaderMode()

  for childIdx in 0 ..< rig.joints.len:
    if rig.joints[childIdx].parent == idx:
      drawJointNode(rig, childIdx, poses, opts)

  popMatrix()

proc drawRig*(rig: Svg3dRig, poses: openArray[JointPose], pos: Vector3, yawDeg: float32 = 0, pitchDeg: float32 = 0, rollDeg: float32 = 0, scale: float32 = 1.0'f32, opts: RigRenderOpts = RigRenderOpts()) =
  pushMatrix()
  translatef(pos.x, pos.y, pos.z)
  rotatef(yawDeg, 0, 1, 0)
  rotatef(pitchDeg, 1, 0, 0)
  rotatef(rollDeg, 0, 0, 1)
  scalef(scale, scale, scale)

  for i in 0 ..< rig.joints.len:
    if rig.joints[i].parent < 0:
      drawJointNode(rig, i, poses, opts)

  popMatrix()
