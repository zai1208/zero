# SPDX-License-Identifier: LicenseRef-ZEPSL-1.1
# This Source Code Form is subject to the terms of the Zero Engine Public Source
# License, v. 1.1. If a copy of the license was not distributed with this
# file, You can obtain one at https://zain-khan.dev/zeroengine/license/1.1/.

import raylib, rlgl, std/math

when defined(android):
  {.emit: """
  #include <jni.h>
  #include <android_native_app_glue.h>
  extern struct android_app *GetAndroidApp(void);
  """.}

  proc triggerHapticMs*(ms: cint) {.exportc.} =
    {.emit: """
    struct android_app *app = GetAndroidApp();
    if (!app || !app->activity) return;
    JNIEnv *env = NULL;
    JavaVM *vm = app->activity->vm;
    int attached = 0;
    if ((*vm)->GetEnv(vm, (void**)&env, JNI_VERSION_1_6) != JNI_OK) {
      if ((*vm)->AttachCurrentThread(vm, &env, NULL) != JNI_OK) return;
      attached = 1;
    }
    jclass ctxCls = (*env)->GetObjectClass(env, app->activity->clazz);
    jmethodID getSysSvc = (*env)->GetMethodID(env, ctxCls, "getSystemService", "(Ljava/lang/String;)Ljava/lang/Object;");
    jstring vibStr = (*env)->NewStringUTF(env, "vibrator");
    jobject vib = (*env)->CallObjectMethod(env, app->activity->clazz, getSysSvc, vibStr);
    if (vib) {
      jclass vibCls = (*env)->GetObjectClass(env, vib);
      jclass effCls = (*env)->FindClass(env, "android/os/VibrationEffect");
      jmethodID createOneShot = (*env)->GetStaticMethodID(env, effCls, "createOneShot", "(JI)Landroid/os/VibrationEffect;");
      jobject effect = (*env)->CallStaticObjectMethod(env, effCls, createOneShot, (jlong)`ms`, (jint)-1);
      jmethodID vibrateM = (*env)->GetMethodID(env, vibCls, "vibrate", "(Landroid/os/VibrationEffect;)V");
      (*env)->CallVoidMethod(env, vib, vibrateM, effect);
    }
    if (attached) (*vm)->DetachCurrentThread(vm);
    """.}
else:
  proc triggerHapticMs*(ms: cint) = discard

const IsMobileOrWeb* = defined(android) or defined(ios) or defined(emscripten)

type
  TouchAction* = enum
    ActPrimary   # Fire / Select (Left Click / F)
    ActSecondary # Boost / Jump (Space)
    ActDash      # Dash / Special (Left Shift)

  ActionState* = object
    down*: bool
    pressed*: bool

  VirtualButton* = object
    label*: string
    center*: Vector2
    radius*: float32
    color*: Color

  GameInput* = object
    move*: Vector2           # Normalized (-1..1) left stick / WASD
    lookDelta*: Vector2      # Camera orbit/pitch delta
    actions*: array[TouchAction, ActionState]
    # Internal touch tracking
    useTouchUi*: bool
    stickCenter*: Vector2
    stickKnob*: Vector2
    stickRadius*: float32
    stickTouchId: int32
    lookTouchId: int32
    lastLookPos: Vector2
    buttons*: array[TouchAction, VirtualButton]

# ---------------------------------------------------------------------------
# 1. Cross-Platform Window & Shader Helpers
# ---------------------------------------------------------------------------

proc initEngineWindow*(desktopW, desktopH: int32, title: string, targetFps: int32 = 60) =
  when IsMobileOrWeb:
    # Fullscreen / viewport-sized on Android & WebAssembly; avoid heavy 4x MSAA on mobile GPUs
    setConfigFlags(flags(WindowResizable))
    initWindow(0, 0, title)
  else:
    setConfigFlags(flags(Msaa4xHint, WindowResizable))
    initWindow(desktopW, desktopH, title)
  setTargetFPS(targetFps)

proc loadEngineShader*(vertBody, fragBody: string): Shader =
  ## Prepends the proper GLSL version & precision header for Desktop vs. Mobile/WebGL2.
  when IsMobileOrWeb:
    const VsHeader = "#version 300 es\nprecision highp float;\n"
    const FsHeader = "#version 300 es\nprecision highp float;\n"
  else:
    const VsHeader = "#version 330\n"
    const FsHeader = "#version 330\n"
  loadShaderFromMemory(VsHeader & vertBody, FsHeader & fragBody)

# ---------------------------------------------------------------------------
# 2. Unified Desktop + Multi-Touch Input
# ---------------------------------------------------------------------------

proc newGameInput*(): GameInput =
  result.stickTouchId = -1
  result.lookTouchId = -1
  result.useTouchUi = IsMobileOrWeb
  result.buttons = [
    VirtualButton(label: "FIRE",  color: Color(r: 235, g: 70,  b: 85,  a: 150)),
    VirtualButton(label: "BOOST", color: Color(r: 60,  g: 190, b: 255, a: 150)),
    VirtualButton(label: "DASH",  color: Color(r: 46,  g: 225, b: 145, a: 150))
  ]

proc layoutTouchControls(inp: var GameInput) =
  let w = getScreenWidth().float32
  let h = getScreenHeight().float32
  let unit = min(w, h)

  inp.stickRadius = clamp(unit * 0.16'f32, 64.0'f32, 220.0'f32)
  inp.stickCenter = Vector2(x: inp.stickRadius * 1.45'f32, y: h - inp.stickRadius * 1.45'f32)
  if inp.stickTouchId < 0:
    inp.stickKnob = inp.stickCenter

  let btnR = clamp(unit * 0.095'f32, 36.0'f32, 130.0'f32)
  let baseX = w - btnR * 1.5'f32
  let baseY = h - btnR * 1.5'f32
  inp.buttons[ActPrimary].center   = Vector2(x: baseX, y: baseY)
  inp.buttons[ActPrimary].radius   = btnR * 1.15'f32
  inp.buttons[ActSecondary].center = Vector2(x: baseX - btnR * 2.5'f32, y: baseY + btnR * 0.2'f32)
  inp.buttons[ActSecondary].radius = btnR * 0.95'f32
  inp.buttons[ActDash].center      = Vector2(x: baseX - btnR * 0.3'f32, y: baseY - btnR * 2.5'f32)
  inp.buttons[ActDash].radius      = btnR * 0.90'f32

proc dist2D(a, b: Vector2): float32 =
  let dx = a.x - b.x
  let dy = a.y - b.y
  sqrt(dx * dx + dy * dy)

proc update*(inp: var GameInput) =
  inp.layoutTouchControls()
  inp.move = Vector2()
  inp.lookDelta = Vector2()

  var prevDown: array[TouchAction, bool]
  for act in TouchAction:
    prevDown[act] = inp.actions[act].down
    inp.actions[act].down = false

  # --- A. Desktop Keyboard & Mouse ---
  if isKeyDown(KeyboardKey.W) or isKeyDown(KeyboardKey.Up):    inp.move.y -= 1.0'f32
  if isKeyDown(KeyboardKey.S) or isKeyDown(KeyboardKey.Down):  inp.move.y += 1.0'f32
  if isKeyDown(KeyboardKey.D) or isKeyDown(KeyboardKey.Right): inp.move.x += 1.0'f32
  if isKeyDown(KeyboardKey.A) or isKeyDown(KeyboardKey.Left):  inp.move.x -= 1.0'f32

  when not IsMobileOrWeb:
    if getTouchPointCount() == 0:
      if isMouseButtonDown(MouseButton.Right):
        let md = getMouseDelta()
        inp.lookDelta.x -= md.x * 0.007'f32
        inp.lookDelta.y += md.y * 0.007'f32
      if isMouseButtonDown(MouseButton.Left):
        inp.actions[ActPrimary].down = true
  if isKeyDown(KeyboardKey.F):
    inp.actions[ActPrimary].down = true
  if isKeyDown(KeyboardKey.Space):
    inp.actions[ActSecondary].down = true
  if isKeyDown(KeyboardKey.LeftShift):
    inp.actions[ActDash].down = true

  # --- B. Multi-Touch Virtual Stick, Action Buttons & Look Drag ---
  let tCount = getTouchPointCount()
  if tCount > 0:
    inp.useTouchUi = true

  var activeStickId: int32 = -1
  var activeLookId: int32 = -1
  let halfW = getScreenWidth().float32 * 0.45'f32

  for i in 0'i32 ..< tCount:
    let tid = getTouchPointId(i)
    let tp = getTouchPosition(i)

    # 1. Check virtual action buttons first
    var hitButton = false
    for act in TouchAction:
      if dist2D(tp, inp.buttons[act].center) <= inp.buttons[act].radius * 1.25'f32:
        inp.actions[act].down = true
        hitButton = true
    if hitButton: continue

    # 2. Left thumbstick (captures touches starting on the left side of screen)
    if tid == inp.stickTouchId or (inp.stickTouchId < 0 and tp.x < halfW):
      activeStickId = tid
      let dx = tp.x - inp.stickCenter.x
      let dy = tp.y - inp.stickCenter.y
      let d = sqrt(dx * dx + dy * dy)
      let clamped = min(d, inp.stickRadius)
      if d > 0.001'f32:
        let nx = dx / d
        let ny = dy / d
        inp.stickKnob = Vector2(x: inp.stickCenter.x + nx * clamped, y: inp.stickCenter.y + ny * clamped)
        inp.move.x = nx * (clamped / inp.stickRadius)
        inp.move.y = ny * (clamped / inp.stickRadius)
      continue

    # 3. Right-side drag for camera orbit/pitch
    if tid == inp.lookTouchId:
      activeLookId = tid
      inp.lookDelta.x -= (tp.x - inp.lastLookPos.x) * 0.008'f32
      inp.lookDelta.y += (tp.y - inp.lastLookPos.y) * 0.008'f32
      inp.lastLookPos = tp
    elif inp.lookTouchId < 0 and tp.x >= halfW:
      activeLookId = tid
      inp.lastLookPos = tp

  inp.stickTouchId = activeStickId
  inp.lookTouchId = activeLookId
  if activeStickId < 0:
    inp.stickKnob = inp.stickCenter

  # Normalize combined diagonal movement & compute edge-triggered `pressed`
  let mLen = sqrt(inp.move.x * inp.move.x + inp.move.y * inp.move.y)
  if mLen > 1.0'f32:
    inp.move.x /= mLen
    inp.move.y /= mLen

  for act in TouchAction:
    inp.actions[act].pressed = inp.actions[act].down and not prevDown[act]

proc drawTouchOverlay*(inp: GameInput) =
  ## Draws crisp vector-style virtual stick & buttons only when touch is active or on mobile/web.
  if not inp.useTouchUi: return

  # Left thumbstick
  drawCircle(inp.stickCenter, inp.stickRadius, Color(r: 255, g: 255, b: 255, a: 28))
  drawCircleLines(inp.stickCenter, inp.stickRadius, Color(r: 255, g: 255, b: 255, a: 90))
  drawCircle(inp.stickKnob, inp.stickRadius * 0.42'f32, Color(r: 255, g: 255, b: 255, a: 130))

  # Right action buttons
  for act in TouchAction:
    let b = inp.buttons[act]
    let fillA = if inp.actions[act].down: 220'u8 else: 110'u8
    let fill = Color(r: b.color.r, g: b.color.g, b: b.color.b, a: fillA)
    drawCircle(b.center, b.radius, fill)
    drawCircleLines(b.center, b.radius, Color(r: 255, g: 255, b: 255, a: 160))
    let fontSize = int32(b.radius * 0.36'f32)
    let tw = measureText(b.label, fontSize)
    drawText(b.label, int32(b.center.x) - tw div 2, int32(b.center.y) - fontSize div 2, fontSize, White)

proc triggerActionHaptics*(inp: GameInput) =
  when defined(android):
    if inp.actions[ActPrimary].pressed:   triggerHapticMs(18)
    elif inp.actions[ActDash].pressed:    triggerHapticMs(35)
    elif inp.actions[ActSecondary].pressed: triggerHapticMs(25)

when IsMobileOrWeb:
  {.emit: "#include <GLES3/gl3.h>".}
  proc upgradeDepth24*(rt: RenderTexture2D) =
    let fbo = rt.id
    let did = rt.depth.id
    let w = rt.texture.width
    let h = rt.texture.height
    {.emit: """
    if (`fbo` > 0 && `did` > 0) {
      glBindFramebuffer(GL_FRAMEBUFFER, `fbo`);
      if (glIsTexture(`did`)) {
        glBindTexture(GL_TEXTURE_2D, `did`);
        glTexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT24, `w`, `h`, 0, GL_DEPTH_COMPONENT, GL_UNSIGNED_INT, NULL);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        glFramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D, `did`, 0);
        glBindTexture(GL_TEXTURE_2D, 0);
      } else {
        glBindRenderbuffer(GL_RENDERBUFFER, `did`);
        glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH_COMPONENT24, `w`, `h`);
        glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, `did`);
        glBindRenderbuffer(GL_RENDERBUFFER, 0);
      }
      GLenum st = glCheckFramebufferStatus(GL_FRAMEBUFFER);
      GLint dbits = 0;
      glGetFramebufferAttachmentParameteriv(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_FRAMEBUFFER_ATTACHMENT_DEPTH_SIZE, &dbits);
      TraceLog(LOG_INFO, "FBO_CHECK status=0x%x depth_bits=%d isTex=%d", st, dbits, glIsTexture(`did`));
      glBindFramebuffer(GL_FRAMEBUFFER, 0);
    }
    """.}
else:
  proc upgradeDepth24*(rt: RenderTexture2D) = discard

when IsMobileOrWeb:
  proc debugTargetDepth*() =
    var db: cint = 0
    var dt: uint8 = 0
    var dw: uint8 = 0
    {.emit: "glGetFramebufferAttachmentParameteriv(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_FRAMEBUFFER_ATTACHMENT_DEPTH_SIZE, &`db`); `dt` = glIsEnabled(GL_DEPTH_TEST); glGetBooleanv(GL_DEPTH_WRITEMASK, &`dw`); TraceLog(LOG_INFO, \"IN_TARGET_FBO depth_bits=%d depth_test=%d depth_mask=%d\", `db`, `dt`, `dw`);".}
else:
  proc debugTargetDepth*() = discard
