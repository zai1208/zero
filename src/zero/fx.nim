# SPDX-License-Identifier: LicenseRef-ZEPSL-1.1
# This Source Code Form is subject to the terms of the Zero Engine Public Source
# License, v. 1.1. If a copy of the license was not distributed with this
# file, You can obtain one at https://zain-khan.dev/zeroengine/license/1.1/.

import raylib, rlgl, std/[math, random]

const
  MaxRibbons* = 16
  MaxRibbonPts* = 24
  MaxSparks* = 512
  MaxRings* = 32
  MaxBolts* = 64

type
  RibbonPoint* = object
    pos*: Vector3
    age*: float32

  Ribbon* = object
    active*: bool
    pts*: array[MaxRibbonPts, RibbonPoint]
    count*: int
    maxAge*: float32
    width*: float32
    color*: Color

  Spark* = object
    active*: bool
    pos*: Vector3
    vel*: Vector3
    age*: float32
    maxAge*: float32
    size*: float32
    color*: Color
    gravity*: float32
    soft*: bool # alpha-blended faceted puff (dust/smoke) instead of a glowing streak

  Ring* = object
    active*: bool
    pos*: Vector3
    age*, maxAge*, r0*, r1*: float32
    color*: Color

  Bolt* = object
    active*: bool
    pos*: Vector3
    vel*: Vector3
    age*: float32
    maxAge*: float32
    length*: float32
    color*: Color
    radius*: float32

  FxSystem* = object
    ribbons*: array[MaxRibbons, Ribbon]
    sparks*: array[MaxSparks, Spark]
    bolts*: array[MaxBolts, Bolt]
    rings*: array[MaxRings, Ring]

# ---------------------------------------------------------------------------
# Spawning & Ribbon Management
# ---------------------------------------------------------------------------

proc allocRibbon*(fx: var FxSystem, width: float32 = 0.25'f32, maxAge: float32 = 0.45'f32, color: Color = SkyBlue): int =
  for i in 0 ..< MaxRibbons:
    if not fx.ribbons[i].active:
      fx.ribbons[i] = Ribbon(active: true, width: width, maxAge: maxAge, color: color)
      return i
  return -1

proc pushRibbonPoint*(fx: var FxSystem, handle: int, pos: Vector3) =
  if handle < 0 or handle >= MaxRibbons or not fx.ribbons[handle].active: return
  var r = addr fx.ribbons[handle]
  if r.count > 0:
    let dx = pos.x - r.pts[0].pos.x
    let dy = pos.y - r.pts[0].pos.y
    let dz = pos.z - r.pts[0].pos.z
    if dx*dx + dy*dy + dz*dz < 0.0025'f32: return
  let top = min(r.count, MaxRibbonPts - 1)
  for i in countdown(top, 1):
    r.pts[i] = r.pts[i - 1]
  r.pts[0] = RibbonPoint(pos: pos, age: 0.0'f32)
  if r.count < MaxRibbonPts: inc r.count

proc clearRibbon*(fx: var FxSystem, handle: int) =
  if handle >= 0 and handle < MaxRibbons:
    fx.ribbons[handle].count = 0

proc spawnSpark*(fx: var FxSystem, pos, vel: Vector3, maxAge: float32 = 0.28'f32, size: float32 = 0.14'f32, color: Color = Orange, gravity: float32 = 0.0'f32, soft = false) =
  for i in 0 ..< MaxSparks:
    if not fx.sparks[i].active:
      fx.sparks[i] = Spark(
        active: true, pos: pos, vel: vel,
        age: 0.0'f32, maxAge: maxAge, size: size,
        color: color, gravity: gravity, soft: soft
      )
      return

proc spawnBolt*(fx: var FxSystem, pos, vel: Vector3, maxAge: float32 = 1.4'f32, length: float32 = 2.4'f32, radius: float32 = 0.22'f32, color: Color = Pink): int =
  for i in 0 ..< MaxBolts:
    if not fx.bolts[i].active:
      fx.bolts[i] = Bolt(
        active: true, pos: pos, vel: vel,
        age: 0.0'f32, maxAge: maxAge, length: length,
        radius: radius, color: color
      )
      return i
  return -1

proc spawnRing*(fx: var FxSystem, pos: Vector3, r0, r1, maxAge: float32, color: Color) =
  for i in 0 ..< MaxRings:
    if not fx.rings[i].active:
      fx.rings[i] = Ring(active: true, pos: pos, r0: r0, r1: r1, maxAge: maxAge, color: color)
      return

proc spawnStreaks*(fx: var FxSystem, pos: Vector3, color: Color, count: int, speed: float32, maxAge = 0.45'f32) =
  for _ in 0 ..< count:
    let a = rand(TAU.float32)
    let y = rand(-0.4'f32 .. 1.0'f32)
    let h = sqrt(max(0.0'f32, 1.0'f32 - y * y))
    let v = rand(speed * 0.4'f32 .. speed)
    fx.spawnSpark(pos, Vector3(x: cos(a) * h * v, y: y * v, z: sin(a) * h * v),
                  maxAge * rand(0.6'f32 .. 1.2'f32), rand(0.06'f32 .. 0.13'f32), color, 16.0'f32)

proc spawnExplosion*(fx: var FxSystem, pos: Vector3, color: Color, scale = 1.0'f32) =
  # white flash, coloured fireball, shockwave, debris streaks, lingering smoke
  fx.spawnSpark(pos, Vector3(), 0.10'f32, 3.2'f32 * scale, Color(r: 255, g: 250, b: 230, a: 255))
  fx.spawnSpark(pos, Vector3(), 0.32'f32, 2.4'f32 * scale, color)
  fx.spawnRing(pos, 0.4'f32 * scale, 6.5'f32 * scale, 0.38'f32, color)
  fx.spawnStreaks(pos, Color(r: 255, g: 214, b: 110, a: 255), int(26.0'f32 * scale), 17.0'f32 * scale, 0.6'f32)
  for _ in 0 ..< int(10.0'f32 * scale):
    fx.spawnSpark(pos, Vector3(x: rand(-3.0'f32..3.0'f32), y: rand(1.0'f32..4.0'f32), z: rand(-3.0'f32..3.0'f32)),
                  rand(0.6'f32..1.1'f32), rand(0.8'f32..1.5'f32) * scale,
                  Color(r: 92, g: 80, b: 108, a: 190), -0.5'f32, soft = true)

# ---------------------------------------------------------------------------
# Simulation Update
# ---------------------------------------------------------------------------

proc update*(fx: var FxSystem, dt: float32) =
  for i in 0 ..< MaxRibbons:
    if fx.ribbons[i].active and fx.ribbons[i].count > 0:
      var alive = 0
      for j in 0 ..< fx.ribbons[i].count:
        fx.ribbons[i].pts[j].age += dt
        if fx.ribbons[i].pts[j].age < fx.ribbons[i].maxAge:
          fx.ribbons[i].pts[alive] = fx.ribbons[i].pts[j]
          inc alive
      fx.ribbons[i].count = alive

  for i in 0 ..< MaxSparks:
    if fx.sparks[i].active:
      fx.sparks[i].age += dt
      if fx.sparks[i].age >= fx.sparks[i].maxAge:
        fx.sparks[i].active = false
      else:
        fx.sparks[i].vel.y -= fx.sparks[i].gravity * dt
        fx.sparks[i].pos.x += fx.sparks[i].vel.x * dt
        fx.sparks[i].pos.y += fx.sparks[i].vel.y * dt
        fx.sparks[i].pos.z += fx.sparks[i].vel.z * dt

  for i in 0 ..< MaxBolts:
    if fx.bolts[i].active:
      fx.bolts[i].age += dt
      if fx.bolts[i].age >= fx.bolts[i].maxAge:
        fx.bolts[i].active = false
      else:
        fx.bolts[i].pos.x += fx.bolts[i].vel.x * dt
        fx.bolts[i].pos.y += fx.bolts[i].vel.y * dt
        fx.bolts[i].pos.z += fx.bolts[i].vel.z * dt

  for i in 0 ..< MaxRings:
    if fx.rings[i].active:
      fx.rings[i].age += dt
      if fx.rings[i].age >= fx.rings[i].maxAge: fx.rings[i].active = false

# ---------------------------------------------------------------------------
# Additive 3D Rendering
# ---------------------------------------------------------------------------

proc offs(p, d: Vector3, k: float32): Vector3 =
  Vector3(x: p.x + d.x * k, y: p.y + d.y * k, z: p.z + d.z * k)

proc beginGlow*() =
  beginBlendMode(BlendMode.Alpha) # alpha keeps colours saturated against a bright sky
  disableBackfaceCulling()
  disableDepthMask()

proc endGlow*() =
  drawRenderBatchActive()
  enableDepthMask()
  enableBackfaceCulling()
  endBlendMode()

proc drawFlame*(nozzle, dir: Vector3, power, time, phase: float32) =
  ## Layered plume with shock diamonds. Call between beginGlow/endGlow.
  if power <= 0.01'f32: return
  let flicker = 0.86'f32 + 0.14'f32 * sin(time * 47.0'f32 + phase) * sin(time * 19.0'f32 + phase * 2.3'f32)
  let p = min(power * flicker, 1.6'f32)
  let len = 0.75'f32 * p * p * 0.6'f32 + 0.25'f32 * p
  # Solid nested cones, drawn outer to inner (depth writes are off, so inner layers stay visible)
  drawCylinder(nozzle, offs(nozzle, dir, len * 1.25'f32), 0.075'f32 * p, 0.0'f32, 10, Color(r: 40, g: 120, b: 255, a: 255))
  drawCylinder(nozzle, offs(nozzle, dir, len * 0.95'f32), 0.052'f32 * p, 0.0'f32, 10, Color(r: 90, g: 200, b: 255, a: 255))
  drawCylinder(nozzle, offs(nozzle, dir, len * 0.60'f32), 0.030'f32 * p, 0.0'f32, 8, Color(r: 235, g: 250, b: 255, a: 255))
  for k in 0 .. 1:
    let t = 0.35'f32 + float32(k) * 0.28'f32 + ((time * 2.4'f32 + phase) mod 0.2'f32)
    drawSphere(offs(nozzle, dir, len * t), 0.040'f32 * p * (1.0'f32 - t * 0.6'f32), 4, 6, Color(r: 255, g: 200, b: 130, a: 255))
  drawSphere(nozzle, 0.075'f32 * p, 6, 8, Color(r: 150, g: 220, b: 255, a: 255))

proc drawBeam*(pos, vel: Vector3, color: Color, radius, length: float32) =
  ## Stretched beam shot with halo and white-hot core. Call between beginGlow/endGlow.
  let spd = sqrt(vel.x * vel.x + vel.y * vel.y + vel.z * vel.z)
  if spd < 0.001'f32: return
  let d = Vector3(x: vel.x / spd, y: vel.y / spd, z: vel.z / spd)
  let tail = offs(pos, d, -length)
  drawCylinder(tail, pos, 0.0'f32, radius * 1.9'f32, 8, Color(r: color.r, g: color.g, b: color.b, a: 80))
  drawCylinder(tail, pos, 0.0'f32, radius, 8, color)
  drawCylinder(offs(pos, d, -length * 0.55'f32), offs(pos, d, radius), 0.0'f32, radius * 0.5'f32, 6, White)
  drawSphere(pos, radius * 2.2'f32, 6, 8, Color(r: color.r, g: color.g, b: color.b, a: 60))

proc draw*(fx: FxSystem, camPos: Vector3) =
  # 0. Dust & smoke puffs (normal alpha blending so they read against a bright sky)
  drawRenderBatchActive()
  disableDepthMask()
  for i in 0 ..< MaxSparks:
    let s = fx.sparks[i]
    if not s.active or not s.soft: continue
    let t = s.age / s.maxAge
    drawSphere(s.pos, s.size * (0.35'f32 + 0.65'f32 * t), 4, 6,
               Color(r: s.color.r, g: s.color.g, b: s.color.b, a: uint8(float32(s.color.a) * (1.0'f32 - t))))
  beginGlow()

  # 1. Camera-facing quad-strip ribbons
  for i in 0 ..< MaxRibbons:
    let r = fx.ribbons[i]
    if not r.active or r.count < 2: continue
    rlBegin(Triangles)
    for j in 0 ..< r.count - 1:
      let p0 = r.pts[j].pos
      let p1 = r.pts[j + 1].pos
      let t0 = 1.0'f32 - (r.pts[j].age / r.maxAge)
      let t1 = 1.0'f32 - (r.pts[j + 1].age / r.maxAge)

      var seg = Vector3(x: p1.x - p0.x, y: p1.y - p0.y, z: p1.z - p0.z)
      var toCam = Vector3(x: camPos.x - p0.x, y: camPos.y - p0.y, z: camPos.z - p0.z)
      var side = Vector3(
        x: seg.y * toCam.z - seg.z * toCam.y,
        y: seg.z * toCam.x - seg.x * toCam.z,
        z: seg.x * toCam.y - seg.y * toCam.x
      )
      let slen = sqrt(side.x*side.x + side.y*side.y + side.z*side.z)
      if slen < 0.0001'f32: continue
      side.x /= slen; side.y /= slen; side.z /= slen

      let w0 = r.width * t0
      let w1 = r.width * t1
      let a0 = uint8(float32(r.color.a) * t0 * 0.85'f32)
      let a1 = uint8(float32(r.color.a) * t1 * 0.85'f32)

      let v0L = Vector3(x: p0.x - side.x*w0, y: p0.y - side.y*w0, z: p0.z - side.z*w0)
      let v0R = Vector3(x: p0.x + side.x*w0, y: p0.y + side.y*w0, z: p0.z + side.z*w0)
      let v1L = Vector3(x: p1.x - side.x*w1, y: p1.y - side.y*w1, z: p1.z - side.z*w1)
      let v1R = Vector3(x: p1.x + side.x*w1, y: p1.y + side.y*w1, z: p1.z + side.z*w1)

      color4ub(r.color.r, r.color.g, r.color.b, a0)
      vertex3f(v0L.x, v0L.y, v0L.z)
      vertex3f(v0R.x, v0R.y, v0R.z)
      color4ub(r.color.r, r.color.g, r.color.b, a1)
      vertex3f(v1R.x, v1R.y, v1R.z)

      color4ub(r.color.r, r.color.g, r.color.b, a0)
      vertex3f(v0L.x, v0L.y, v0L.z)
      color4ub(r.color.r, r.color.g, r.color.b, a1)
      vertex3f(v1R.x, v1R.y, v1R.z)
      vertex3f(v1L.x, v1L.y, v1L.z)
    rlEnd()

  # 2. Glow particles: fast ones stretch into streaks, still ones are flashes
  for i in 0 ..< MaxSparks:
    let s = fx.sparks[i]
    if not s.active or s.soft: continue
    let life = 1.0'f32 - (s.age / s.maxAge)
    let c = Color(r: s.color.r, g: s.color.g, b: s.color.b, a: uint8(float32(s.color.a) * life))
    let spd = sqrt(s.vel.x * s.vel.x + s.vel.y * s.vel.y + s.vel.z * s.vel.z)
    if spd > 0.5'f32:
      let tail = offs(s.pos, s.vel, -0.055'f32)
      drawCylinder(tail, s.pos, 0.0'f32, s.size * (0.2'f32 + 0.35'f32 * life), 4, c)
    else:
      let r = s.size * 0.5'f32 * (1.3'f32 - 0.6'f32 * life)
      drawSphere(s.pos, r, 6, 8, c)
      drawSphere(Vector3(x: s.pos.x, y: s.pos.y + r * 0.2'f32, z: s.pos.z), r * 0.9'f32, 5, 6,
                 Color(r: 255, g: 222, b: 130, a: c.a div 2))
      # four-point glint
      for ax in [Vector3(x: 1), Vector3(y: 1), Vector3(z: 1)]:
        drawCylinder(s.pos, offs(s.pos, ax, r * 2.4'f32 * life), r * 0.14'f32, 0.0'f32, 4, c)
        drawCylinder(s.pos, offs(s.pos, ax, -r * 2.4'f32 * life), r * 0.14'f32, 0.0'f32, 4, c)

  # 3. Shockwave rings (flat on the ground plane, thinning as they expand)
  for i in 0 ..< MaxRings:
    let g = fx.rings[i]
    if not g.active: continue
    let t = g.age / g.maxAge
    let ease = 1.0'f32 - (1.0'f32 - t) * (1.0'f32 - t)
    let outer = g.r0 + (g.r1 - g.r0) * ease
    let inner = outer * (0.55'f32 + 0.45'f32 * t)
    let a = uint8(float32(g.color.a) * (1.0'f32 - t))
    rlBegin(Triangles)
    for k in 0 ..< 28:
      let a0 = float32(k) * TAU.float32 / 28.0'f32
      let a1 = float32(k + 1) * TAU.float32 / 28.0'f32
      template vert(ang, rad: float32, alpha: uint8) =
        color4ub(g.color.r, g.color.g, g.color.b, alpha)
        vertex3f(g.pos.x + cos(ang) * rad, g.pos.y, g.pos.z + sin(ang) * rad)
      vert(a0, inner, 0'u8); vert(a0, outer, a); vert(a1, outer, a)
      vert(a0, inner, 0'u8); vert(a1, outer, a); vert(a1, inner, 0'u8)
    rlEnd()

  # 4. Energy bolts
  for i in 0 ..< MaxBolts:
    let b = fx.bolts[i]
    if b.active: drawBeam(b.pos, b.vel, b.color, b.radius, b.length)

  endGlow()
