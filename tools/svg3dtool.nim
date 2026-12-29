# SPDX-License-Identifier: LicenseRef-ZEPSL-1.1
# This Source Code Form is subject to the terms of the Zero Engine Public Source
# License, v. 1.1. If a copy of the license was not distributed with this
# file, You can obtain one at https://zain-khan.dev/zeroengine/license/1.1/.

## svg3dtool - compile and decompile .3dsvg files. No graphics libraries needed.
##
##   svg3dtool compile   in.txt     out.3dsvg      text   -> binary
##   svg3dtool decompile in.3dsvg   out.txt        binary -> text   (add --no-fold to keep repeats expanded)
##   svg3dtool verify    file                      checks the round trip is exact (works on text or binary)
##
## Use "-" for stdin/stdout. The binary form needs no tool at runtime: the game and loaders read it directly.
{.define: noRaylib.}
import svg3d, std/[os, strutils, sequtils]

proc usage() =
  echo "usage: svg3dtool compile <in.txt> <out.3dsvg>\n       svg3dtool decompile <in.3dsvg> <out.txt> [--no-fold]\n       svg3dtool verify <file>"
  quit(2)

proc readAll(path: string): string =
  if path == "-": stdin.readAll() else: readFile(path)

proc isBinary(raw: string): bool =
  raw.len >= 4 and raw[0 .. 3] == "3DSV"

proc toBytes(raw: string): seq[uint8] =
  let off = if isBinary(raw): 5 else: 0
  result = newSeq[uint8](raw.len - off)
  for i in off ..< raw.len: result[i - off] = raw[i].uint8

proc main() =
  let args = commandLineParams()
  let fold = "--no-fold" notin args
  let pos = args.filterIt(not it.startsWith("--"))
  if pos.len < 2: usage()
  try:
    case pos[0]
    of "compile":
      if pos.len != 3: usage()
      let bin = textToBinarySvg3d(readAll(pos[1]))
      if pos[2] == "-":
        stdout.write("3DSV\x01"); stdout.write(cast[string](bin))
      else:
        saveSvg3d(pos[2], bin)
        echo pos[1], " -> ", pos[2], " (", bin.len + 5, " bytes)"
    of "decompile":
      if pos.len != 3: usage()
      let raw = readAll(pos[1])
      if not isBinary(raw): quit("input is not a binary .3dsvg (no 3DSV header)", 1)
      let txt = binaryToText(toBytes(raw), fold)
      if pos[2] == "-": stdout.write(txt) else:
        writeFile(pos[2], txt)
        echo pos[1], " -> ", pos[2], " (", txt.len, " bytes of text)"
    of "verify":
      let raw = readAll(pos[1])
      var bin: seq[uint8]
      if isBinary(raw): bin = toBytes(raw)
      else: bin = textToBinarySvg3d(raw)
      var ok = true
      for f in [true, false]:
        let txt = binaryToText(bin, f)
        let again = textToBinarySvg3d(txt)
        let stable = binaryToText(again, f) == txt
        let name = if f: "folded  " else: "unfolded"
        if again == bin and stable:
          echo "OK   ", name, ": ", bin.len, " bytes -> ", txt.len, " chars -> identical ", again.len, " bytes, text is a fixed point"
        else:
          echo "FAIL ", name, ": binary identical=", (again == bin), " text stable=", stable
          ok = false
      if not ok: quit(1)
    else: usage()
  except ValueError as e:
    quit("error: " & e.msg, 1)

main()
