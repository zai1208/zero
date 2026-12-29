# SPDX-License-Identifier: LicenseRef-ZEPSL-1.1
# This Source Code Form is subject to the terms of the Zero Engine Public Source
# License, v. 1.1. If a copy of the license was not distributed with this
# file, You can obtain one at https://zain-khan.dev/zeroengine/license/1.1/.

import std/[math, strutils]

type
  WarpLayer* = object
    freqCross*, ampCross*, freqSelf*, ampSelf*: float32

  WaveLayer* = object
    kx*, kz*, phase*, amp*: float32

  RidgeLayer* = object
    kx*, kz*, phase*, amp*, sharp*: float32

  PeakLayer* = object
    x0*, z0*, radius*, amp*, ridgeMix*: float32

  DetailLayer* = object
    kx*, kz*, phase*, amp*, fadeStart*, fadeEnd*: float32

  TerrainPreset* = object
    baseHeight*: float32
    warps*: seq[WarpLayer]
    waves*: seq[WaveLayer]
    ridges*: seq[RidgeLayer]
    peaks*: seq[PeakLayer]
    details*: seq[DetailLayer]

proc parseAngle*(tok: string): float32 =
  ## Parses symbolic pi/tau expressions (e.g. "pi", "-pi/2", "3*pi/4", "tau") or plain radian floats.
  var s = tok.toLowerAscii().replace(" ", "")
  var sign = 1.0'f32
  if s.startsWith("-"):
    sign = -1.0'f32
    s = s[1 .. ^1]
  elif s.startsWith("+"):
    s = s[1 .. ^1]

  var divisor = 1.0'f32
  let slashIdx = s.find('/')
  if slashIdx >= 0:
    divisor = parseFloat(s[slashIdx + 1 .. ^1]).float32
    s = s[0 ..< slashIdx]

  var mult = 1.0'f32
  if s == "pi":
    mult = PI.float32
  elif s == "tau":
    mult = TAU.float32
  elif s.endsWith("*pi"):
    mult = parseFloat(s[0 ..< ^3]).float32 * PI.float32
  elif s.endsWith("pi"):
    mult = parseFloat(s[0 ..< ^2]).float32 * PI.float32
  elif s.endsWith("*tau"):
    mult = parseFloat(s[0 ..< ^4]).float32 * TAU.float32
  elif s.endsWith("tau"):
    mult = parseFloat(s[0 ..< ^3]).float32 * TAU.float32
  else:
    mult = parseFloat(s).float32

  result = sign * (mult / divisor)

proc parseTerrain*(text: string): TerrainPreset =
  for rawLine in text.splitLines():
    let line = rawLine.split("#")[0].strip()
    if line.len == 0: continue
    let t = line.splitWhitespace()
    template f(i: int): float32 = parseFloat(t[i]).float32

    case t[0].toLowerAscii()
    of "base":
      result.baseHeight = f(1)
    of "warp":
      result.warps.add(WarpLayer(
        freqCross: f(1), ampCross: f(2),
        freqSelf: f(3), ampSelf: f(4)
      ))
    of "wave":
      result.waves.add(WaveLayer(
        kx: f(1), kz: f(2),
        phase: parseAngle(t[3]), amp: f(4)
      ))
    of "ridge":
      result.ridges.add(RidgeLayer(
        kx: f(1), kz: f(2),
        phase: parseAngle(t[3]), amp: f(4), sharp: f(5)
      ))
    of "peak":
      result.peaks.add(PeakLayer(
        x0: f(1), z0: f(2),
        radius: f(3), amp: f(4),
        ridgeMix: if t.len >= 6: f(5) else: 0.0'f32
      ))
    of "detail":
      result.details.add(DetailLayer(
        kx: f(1), kz: f(2),
        phase: parseAngle(t[3]), amp: f(4),
        fadeStart: if t.len >= 6: f(5) else: 180.0'f32,
        fadeEnd: if t.len >= 7: f(6) else: 280.0'f32
      ))
    else:
      raise newException(ValueError, "Unknown .terrain op: " & t[0])

proc loadTerrain*(path: string): TerrainPreset =
  parseTerrain(readFile(path))

const FacetSize* = 8.0'f32 # edge length of one low-poly ground facet

proc rawHeight*(p: TerrainPreset, x, z: float32): float32 =
  var wx = x
  var wz = z
  for w in p.warps:
    wx += sin(z * w.freqCross) * w.ampCross + cos(x * w.freqSelf) * w.ampSelf
    wz += cos(x * w.freqCross) * w.ampCross + sin(z * w.freqSelf) * w.ampSelf

  result = p.baseHeight
  for w in p.waves:
    result += sin(wx * w.kx + wz * w.kz + w.phase) * w.amp

  for r in p.ridges:
    let s = sin(wx * r.kx + wz * r.kz + r.phase)
    result += (1.0'f32 - sqrt(s * s + r.sharp)) * r.amp

  for pk in p.peaks:
    let dx = x - pk.x0
    let dz = z - pk.z0
    let env = exp(-(dx * dx + dz * dz) / max(pk.radius * pk.radius, 1.0'f32))
    let modWave = 1.0'f32 + pk.ridgeMix * sin(wx * 0.02'f32 + wz * 0.017'f32)
    result += pk.amp * env * modWave

  if p.details.len > 0:
    let dist = sqrt(x * x + z * z)
    for d in p.details:
      let span = max(d.fadeEnd - d.fadeStart, 1.0'f32)
      let fade = clamp(1.0'f32 - (dist - d.fadeStart) / span, 0.0'f32, 1.0'f32)
      result += sin(x * d.kx + z * d.kz + d.phase) * d.amp * fade

proc evalHeight*(p: TerrainPreset, x, z: float32): float32 =
  ## Height on the flat triangle actually drawn near the player, so physics and feet match the facets.
  let gx = floor(x / FacetSize); let gz = floor(z / FacetSize)
  let u = x / FacetSize - gx;    let v = z / FacetSize - gz
  let x0 = gx * FacetSize;       let z0 = gz * FacetSize
  let h00 = rawHeight(p, x0, z0)
  let h11 = rawHeight(p, x0 + FacetSize, z0 + FacetSize)
  if v >= u:
    let h01 = rawHeight(p, x0, z0 + FacetSize)
    h00 + (h11 - h01) * u + (h01 - h00) * v
  else:
    let h10 = rawHeight(p, x0 + FacetSize, z0)
    h00 + (h10 - h00) * u + (h11 - h10) * v


import raylib, std/tables
proc cCalloc(nmemb, size: csize_t): pointer {.importc: "calloc", header: "<stdlib.h>".}

const
  TerrainChunkSize* = 64.0'f32
  LodSteps* = [8, 8, 8, 4] # 8m, 8m, 8m, 16m vertex spacing

type
  TerrainRawMesh = object
    vertexCount: int32
    triangleCount: int32
    vertices: ptr UncheckedArray[float32]
    texcoords: ptr UncheckedArray[float32]
    texcoords2: ptr UncheckedArray[float32]
    normals: ptr UncheckedArray[float32]
    tangents: ptr UncheckedArray[float32]
    colors: ptr UncheckedArray[uint8]
    indices: ptr UncheckedArray[uint16]
    animVertices: ptr UncheckedArray[float32]
    animNormals: ptr UncheckedArray[float32]
    boneIds: ptr UncheckedArray[uint8]
    boneWeights: ptr UncheckedArray[float32]
    boneMatrices: ptr Matrix
    boneCount: int32
    vaoId: uint32
    vboId: ptr uint32

  ChunkKey* = tuple[cx, cz: int32]

  TerrainChunk* = object
    key*: ChunkKey
    lod*: int
    mesh*: Mesh
    ready*: bool

  TerrainStreamer* = object
    preset*: TerrainPreset
    chunks*: Table[ChunkKey, TerrainChunk]
    mat*: Material
    viewRadiusChunks*: int32

proc evalNormal*(p: TerrainPreset, x, z: float32, eps = 0.5'f32): Vector3 =
  let hL = evalHeight(p, x - eps, z)
  let hR = evalHeight(p, x + eps, z)
  let hD = evalHeight(p, x, z - eps)
  let hU = evalHeight(p, x, z + eps)
  let nx = hL - hR
  let ny = 2.0'f32 * eps
  let nz = hD - hU
  let invLen = 1.0'f32 / sqrt(nx * nx + ny * ny + nz * nz)
  Vector3(x: nx * invLen, y: ny * invLen, z: nz * invLen)

proc smoothStepF(edge0, edge1, x: float32): float32 =
  let t = clamp((x - edge0) / max(edge1 - edge0, 0.0001'f32), 0.0'f32, 1.0'f32)
  t * t * (3.0'f32 - 2.0'f32 * t)

proc lerpCol(a, b: Color, t: float32): Color =
  let k = clamp(t, 0.0'f32, 1.0'f32)
  Color(
    r: uint8(float32(a.r) + (float32(b.r) - float32(a.r)) * k),
    g: uint8(float32(a.g) + (float32(b.g) - float32(a.g)) * k),
    b: uint8(float32(a.b) + (float32(b.b) - float32(a.b)) * k),
    a: 255
  )

proc evalBiomeColor*(p: TerrainPreset, y: float32, ny: float32): Color =
  var maxAmp = 12.0'f32
  for w in p.waves: maxAmp += abs(w.amp)
  for r in p.ridges: maxAmp += abs(r.amp)
  let hNorm = clamp((y - p.baseHeight) / max(maxAmp * 0.75'f32, 1.0'f32), -1.0'f32, 1.0'f32)

  let valleyCol = Color(r: 74, g: 150, b: 138, a: 255)
  let grassCol  = Color(r: 108, g: 180, b: 112, a: 255)
  let highlandCol = Color(r: 190, g: 196, b: 112, a: 255)
  let snowCol   = Color(r: 232, g: 222, b: 240, a: 255)
  let rockCol   = Color(r: 156, g: 122, b: 138, a: 255)

  var col = lerpCol(valleyCol, grassCol, smoothStepF(-0.45'f32, 0.05'f32, hNorm))
  col = lerpCol(col, highlandCol, smoothStepF(0.25'f32, 0.55'f32, hNorm))
  col = lerpCol(col, snowCol, smoothStepF(0.58'f32, 0.85'f32, hNorm))
  let rockBlend = 1.0'f32 - smoothStepF(0.62'f32, 0.84'f32, ny)
  lerpCol(col, rockCol, rockBlend)

proc chooseChunkLod*(focusPos: Vector3, cx, cz: int32): int =
  let chunkCenterX = (float32(cx) + 0.5'f32) * TerrainChunkSize
  let chunkCenterZ = (float32(cz) + 0.5'f32) * TerrainChunkSize
  let dx = chunkCenterX - focusPos.x
  let dz = chunkCenterZ - focusPos.z
  let dist = sqrt(dx * dx + dz * dz)
  if dist <= 115.0'f32: 0
  elif dist <= 190.0'f32: 1
  elif dist <= 280.0'f32: 2
  else: 3

proc buildChunkMesh*(dst: var Mesh, p: TerrainPreset, cx, cz: int32, lod: int) =
  ## Flat-shaded chunk: one normal and one colour per triangle, plus a skirt that hides LOD seams.
  let steps = LodSteps[clamp(lod, 0, LodSteps.high)]
  let stepSize = TerrainChunkSize / float32(steps)
  let x0 = float32(cx) * TerrainChunkSize
  let z0 = float32(cz) * TerrainChunkSize

  let totalTris = steps * steps * 2 + steps * 4 * 2
  let vCount = totalTris * 3

  var raw = TerrainRawMesh(
    vertexCount: int32(vCount),
    triangleCount: int32(totalTris),
    vertices: cast[ptr UncheckedArray[float32]](cCalloc(csize_t(vCount * 3), sizeof(float32).csize_t)),
    normals: cast[ptr UncheckedArray[float32]](cCalloc(csize_t(vCount * 3), sizeof(float32).csize_t)),
    colors: cast[ptr UncheckedArray[uint8]](cCalloc(csize_t(vCount * 4), sizeof(uint8).csize_t))
  )

  var vi = 0
  template pushVert(v: Vector3, n: Vector3, c: Color) =
    raw.vertices[vi * 3 + 0] = v.x
    raw.vertices[vi * 3 + 1] = v.y
    raw.vertices[vi * 3 + 2] = v.z
    raw.normals[vi * 3 + 0] = n.x
    raw.normals[vi * 3 + 1] = n.y
    raw.normals[vi * 3 + 2] = n.z
    raw.colors[vi * 4 + 0] = c.r
    raw.colors[vi * 4 + 1] = c.g
    raw.colors[vi * 4 + 2] = c.b
    raw.colors[vi * 4 + 3] = c.a
    inc vi

  proc smoothNormal(v: Vector3): Vector3 =
    # sampled from the height field, so neighbouring chunks agree at their shared edge
    let e = FacetSize * 2.0'f32 # wide sample = broad, clean light bands
    let nx = rawHeight(p, v.x - e, v.z) - rawHeight(p, v.x + e, v.z)
    let nz = rawHeight(p, v.x, v.z - e) - rawHeight(p, v.x, v.z + e)
    let inv = 1.0'f32 / sqrt(nx * nx + 4.0'f32 * e * e + nz * nz)
    Vector3(x: nx * inv, y: 2.0'f32 * e * inv, z: nz * inv)

  template pushTri(a, b, c: Vector3) =
    for v in [a, b, c]:
      let n = smoothNormal(v)
      pushVert(v, n, evalBiomeColor(p, v.y, n.y))

  let stride = steps + 1
  var pts = newSeq[Vector3](stride * stride)
  for gz in 0 .. steps:
    let wz = z0 + float32(gz) * stepSize
    for gx in 0 .. steps:
      let wx = x0 + float32(gx) * stepSize
      pts[gz * stride + gx] = Vector3(x: wx, y: rawHeight(p, wx, wz), z: wz)

  for gz in 0 ..< steps:
    for gx in 0 ..< steps:
      let i00 = gz * stride + gx
      let i01 = i00 + stride
      pushTri(pts[i00], pts[i01], pts[i01 + 1])
      pushTri(pts[i00], pts[i01 + 1], pts[i00 + 1])

  # Skirts: drop each border edge 7m so neighbouring LODs never show a crack
  template skirt(a, b: Vector3) =
    let up = Vector3(y: 1.0'f32)
    let col = evalBiomeColor(p, (a.y + b.y) * 0.5'f32, 1.0'f32)
    let al = Vector3(x: a.x, y: a.y - 7.0'f32, z: a.z)
    let bl = Vector3(x: b.x, y: b.y - 7.0'f32, z: b.z)
    pushVert(a, up, col); pushVert(b, up, col); pushVert(bl, up, col)
    pushVert(a, up, col); pushVert(bl, up, col); pushVert(al, up, col)

  for i in 0 ..< steps:
    skirt(pts[i + 1], pts[i])                                        # north
    skirt(pts[steps * stride + i], pts[steps * stride + i + 1])      # south
    skirt(pts[i * stride], pts[(i + 1) * stride])                    # west
    skirt(pts[(i + 1) * stride + steps], pts[i * stride + steps])    # east

  cast[ptr TerrainRawMesh](addr dst)[] = raw
  uploadMesh(dst, false)

proc initTerrainStreamer*(preset: TerrainPreset, viewRadiusChunks: int32 = 6): TerrainStreamer =
  result.preset = preset
  result.chunks = initTable[ChunkKey, TerrainChunk]()
  result.mat = loadMaterialDefault()
  result.viewRadiusChunks = viewRadiusChunks

proc update*(ts: var TerrainStreamer, focusPos: Vector3, maxBuildsPerFrame: int = 2) =
  let ccx = int32(floor(focusPos.x / TerrainChunkSize))
  let ccz = int32(floor(focusPos.z / TerrainChunkSize))
  let r = ts.viewRadiusChunks

  var toRemove: seq[ChunkKey]
  for k in ts.chunks.keys:
    if abs(k.cx - ccx) > r + 1 or abs(k.cz - ccz) > r + 1:
      toRemove.add(k)
  for k in toRemove:
    ts.chunks.del(k)

  var built = 0
  for ring in 0'i32 .. r:
    for dz in -ring .. ring:
      for dx in -ring .. ring:
        if max(abs(dx), abs(dz)) != ring: continue
        let key: ChunkKey = (ccx + dx, ccz + dz)
        let wantLod = chooseChunkLod(focusPos, key.cx, key.cz)
        let needsBuild = if key in ts.chunks: ts.chunks[key].lod != wantLod else: true
        if needsBuild:
          if key in ts.chunks and ts.chunks[key].ready:
            reset(ts.chunks[key].mesh)
          ts.chunks[key] = TerrainChunk(key: key, lod: wantLod, ready: true)
          buildChunkMesh(ts.chunks[key].mesh, ts.preset, key.cx, key.cz, wantLod)
          inc built
          if built >= maxBuildsPerFrame:
            return

proc draw*(ts: var TerrainStreamer) =
  let ident = Matrix(m0: 1, m5: 1, m10: 1, m15: 1)
  for ch in ts.chunks.mvalues:
    if ch.ready:
      drawMesh(ch.mesh, ts.mat, ident)
