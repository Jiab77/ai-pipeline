// ==============================================================================
// plugins/desktop/worker.js — Desktop portal and PipeWire worker
// ==============================================================================
// Owns the D-Bus connection, RemoteDesktop session and PipeWire stream.
// Handles local socket requests, input events and screen capture through GJS.
//
// Author: Jiab77
// Collaborators: Jarvis / Claude
// Version: 0.2.0
//
// Experimental Linux backend; no shell execution, network or permission restore.
// ==============================================================================

'use strict';

imports.gi.versions.Gst = '1.0';
imports.gi.versions.GstApp = '1.0';

const {Gio, GLib, Gst, GstApp} = imports.gi;
const ByteArray = imports.byteArray;
const ROOT = '/org/freedesktop/portal/desktop';
const DEST = 'org.freedesktop.portal.Desktop';
const PORTAL = 'org.freedesktop.portal';
const RD = PORTAL + '.RemoteDesktop', SC = PORTAL + '.ScreenCast';
const MAX_INPUT = 32768;

// V(type, value): builds a GLib.Variant. unpack(x): turns nested Variants into plain JS values.
const V = (t, x) => new GLib.Variant(t, x);
const unpack = x => x instanceof GLib.Variant ? unpack(x.deep_unpack()) :
  Array.isArray(x) ? x.map(unpack) : x && typeof x === 'object' ?
  Object.fromEntries(Object.entries(x).map(([k, v]) => [k, unpack(v)])) : x;

// Throws Error(msg) when ok is false: every validation goes through it.
function check(ok, msg) { if (!ok) throw Error(msg); }

// True when n is an integer between lo and hi (inclusive).
function integer(n, lo, hi) { return Number.isInteger(n) && n >= lo && n <= hi; }

// True when n is a finite number (no NaN, no Infinity).
function number(n) { return typeof n === 'number' && Number.isFinite(n); }

// Validates one socket request: known op, only its own fields, values in bounds.
// Returns the request, or throws with the reason.
function validate(o) {
  check(o && typeof o === 'object' && !Array.isArray(o), 'Expected JSON object');
  const fields = {
    status: [], stop: [], capture: [], move: ['x', 'y'], relative: ['dx', 'dy'],
    click: ['button'], chord: ['keys'], text: ['text'], stroke: ['points'],
    scroll: ['axis', 'steps']
  };
  check(Object.hasOwn(fields, o.op), 'Unknown operation');
  check(Object.keys(o).every(k => k === 'op' || fields[o.op].includes(k)), 'Unknown field');
  switch (o.op) {
    case 'move': check(number(o.x) && number(o.y) && o.x >= 0 && o.y >= 0, 'Invalid coordinates'); break;
    case 'relative': check(number(o.dx) && number(o.dy) && Math.abs(o.dx) <= 4096 && Math.abs(o.dy) <= 4096, 'Invalid delta'); break;
    case 'click': check(o.button === undefined || [272, 273, 274].includes(o.button), 'Invalid button'); break;
    case 'chord': check(Array.isArray(o.keys) && o.keys.length > 0 && o.keys.length <= 8 &&
      new Set(o.keys).size === o.keys.length && o.keys.every(k => integer(k, 1, 0x1fffffff)), 'Invalid keysyms'); break;
    case 'text': check(typeof o.text === 'string' && Array.from(o.text).length > 0 &&
      Array.from(o.text).length <= 200 && !/[\u0000-\u001f\u007f\ud800-\udfff]/u.test(o.text), 'Text: 1..200 printable characters'); break;
    case 'stroke': check(Array.isArray(o.points) && o.points.length >= 2 && o.points.length <= 200 &&
      o.points.every(p => Array.isArray(p) && p.length === 2 && p.every(n => number(n) && n >= 0)), 'Invalid stroke'); break;
    case 'scroll': check(integer(o.axis, 0, 1) && integer(o.steps, -20, 20) && o.steps !== 0, 'Invalid scroll'); break;
  }
  return o;
}

// First getter that yields a function. A missing module throws, but a missing
// member is merely undefined: test the type, not the import. GLib moved and
// renamed these APIs across releases (GLib 2.84: GLibUnix.signal_add_full;
// 2.90: GLibUnix.signal_add; older: GLib.unix_signal_add / Gio.UnixInputStream).
function firstFunction(...getters) {
  for (const get of getters) {
    try { const f = get(); if (typeof f === 'function') return f; } catch (_) {}
  }
  return null;
}

// UNIX Signal handlers
const unixSignalAddApi = () => firstFunction(() => imports.gi.GLibUnix.signal_add,
  () => imports.gi.GLibUnix.signal_add_full, () => GLib.unix_signal_add);
const unixInputStreamApi = () => firstFunction(() => imports.gi.GioUnix.InputStream,
  () => Gio.UnixInputStream);

// Session lifetime in minutes from desktop.sh; 0 = no lifetime limit (the idle
// limit still applies). Absent = 30, the historical default.
function lifetimeMinutes(arg) {
  if (arg === undefined) return 30;
  check(/^[0-9]{1,5}$/.test(arg), 'Invalid lifetime (minutes, 0 = no lifetime limit)');
  return Number(arg);
}

// Character table written by desktop.sh at start (keymap.json): code point ->
// [[evdev keycode, modifier mask], ...] with mask 1 = Shift, 2 = level 3. Typed
// with NotifyKeyboardKeycode, so the real key of the real layout is pressed;
// characters outside the table keep the keysym path. Never throws: a missing
// or invalid table means keysyms, with the reason in status.
function validateKeymap(k) {
  check(k && typeof k === 'object' && !Array.isArray(k), 'Keymap: expected object');
  if (k.mode === 'keysym') return {mode:'keysym', reason:String(k.reason || 'no keymap').slice(0,128)};
  check(k.mode === 'keycode', 'Keymap: unknown mode');
  const key = n => n === null || integer(n, 1, 767);
  check(key(k.shift) && key(k.level3), 'Keymap: invalid modifier key');
  check(k.chars && typeof k.chars === 'object' && !Array.isArray(k.chars), 'Keymap: missing chars');
  const chars = new Map();
  for (const [cp, strokes] of Object.entries(k.chars)) {
    check(/^[0-9]{1,7}$/.test(cp) && Number(cp) <= 0x10ffff, 'Keymap: invalid code point');
    check(Array.isArray(strokes) && strokes.length >= 1 && strokes.length <= 2, 'Keymap: invalid strokes');
    for (const st of strokes) {
      check(Array.isArray(st) && st.length === 2 && integer(st[0], 1, 767) && integer(st[1], 0, 3), 'Keymap: invalid stroke');
      check(!(st[1] & 1) || k.shift !== null, 'Keymap: Shift needed but unknown');
      check(!(st[1] & 2) || k.level3 !== null, 'Keymap: level 3 needed but unknown');
    }
    chars.set(Number(cp), strokes);
  }
  check(chars.size <= 4096, 'Keymap: too many characters');
  const text = v => typeof v === 'string' ? v.slice(0,64) : '';
  return {mode:'keycode', source:text(k.source), layout:text(k.layout), variant:text(k.variant),
          shift:k.shift, level3:k.level3, chars};
}

// Reads keymap.json from the run directory. Any failure means keysym mode, with the reason.
function loadKeymap(dir) {
  try {
    const [, bytes] = GLib.file_get_contents(dir + '/keymap.json');
    check(bytes.length <= 262144, 'Keymap: file too large');
    return validateKeymap(JSON.parse(ByteArray.toString(bytes)));
  } catch (e) { return {mode:'keysym', reason:e.message.slice(0,128)}; }
}

// Checks the GStreamer elements and GJS/GLib APIs the worker needs; throws on the
// first one missing. Used by --doctor and --daemon.
function prerequisites() {
  Gst.init(null);
  for (const name of ['pipewiresrc', 'videoconvert', 'videorate', 'pngenc', 'appsink'])
    check(Gst.ElementFactory.find(name), 'Missing GStreamer element: ' + name);
  check(typeof GstApp.AppSink.prototype.try_pull_sample === 'function', 'Missing GstApp introspection');
  check(typeof Gio.DBusConnection.prototype.call_with_unix_fd_list_sync === 'function', 'Missing Gio Unix FD support');
  check(unixSignalAddApi(), 'Missing GLib Unix signal support');
  check(unixInputStreamApi(), 'Missing Gio Unix input stream support');
}

// Read-only portal probe (no dialog, no session). Backends differ: GNOME and KDE
// implement RemoteDesktop; wlroots and Hyprland only ScreenCast; KDE refuses
// ScreenCast on X11. Fail early with the reason instead of mid-handshake.
function portalProbe(bus) {
  const get = iface => {
    try {
      return unpack(bus.call_sync(DEST,ROOT,'org.freedesktop.DBus.Properties','GetAll',
        V('(s)',[iface]),null,Gio.DBusCallFlags.NONE,3000,null))[0];
    } catch (_) { return null; }
  };
  const rd = get(RD), sc = get(SC);
  check(rd && sc, 'Portal backend lacks ' + (rd ? '' : 'RemoteDesktop ') + (sc ? '' : 'ScreenCast ') +
    '(wlroots, Hyprland and X11 sessions provide no RemoteDesktop portal)');
  const devices = rd.AvailableDeviceTypes || 0, sources = sc.AvailableSourceTypes || 0;
  check((devices & 3) === 3, 'Portal backend offers no keyboard AND pointer devices');
  check((sources & 1) === 1, 'Portal backend offers no monitor source');
  // Embedded cursor preferred (visible in captures); otherwise hidden, then
  // metadata (not drawn either). 0 = property absent (ScreenCast v1): option omitted.
  const modes = sc.AvailableCursorModes || 0;
  const cursor = [2, 1, 4].find(m => (modes & m) === m) || 0;
  return {remote_desktop:rd.version, screencast:sc.version, device_types:devices,
          source_types:sources, cursor_modes:modes, cursor_mode:cursor};
}

// --client: reads one JSON request on stdin, validates it, sends it to the
// daemon's control.sock and prints the reply. Returns 0 when the reply is ok.
function client(dir) {
  const UnixInputStream = unixInputStreamApi();
  check(UnixInputStream, 'Missing Gio Unix input stream support');
  const input = new Gio.DataInputStream({base_stream: new UnixInputStream({fd: 0, close_fd: false})});
  const [line] = input.read_line(null);
  check(line !== null && line.length <= MAX_INPUT, 'Missing/oversized JSON request');
  const text = ByteArray.toString(line);
  validate(JSON.parse(text));
  const socketClient = new Gio.SocketClient();
  socketClient.set_timeout(20);
  const connection = socketClient.connect(new Gio.UnixSocketAddress({path: dir + '/control.sock'}), null);
  try {
    connection.get_output_stream().write_all(ByteArray.fromString(text + '\n'), null);
    const reader = new Gio.DataInputStream({base_stream: connection.get_input_stream()});
    const [response] = reader.read_line(null);
    check(response !== null, 'Connection closed; outcome unknown, do not retry input automatically');
    const result = ByteArray.toString(response);
    print(result);
    return JSON.parse(result).ok ? 0 : 1;
  } finally { connection.close(null); }
}

// --selftest: runs validate() and validateKeymap() on valid and invalid samples.
// Never touches the desktop.
function selftest() {
  let count = 0;
  for (const o of [{op:'status'}, {op:'stop'}, {op:'capture'}, {op:'move',x:10,y:20},
                   {op:'relative',dx:-5,dy:2}, {op:'click'}, {op:'click',button:273},
                   {op:'chord',keys:[65507,110]}, {op:'text',text:'Été 🙂'},
                   {op:'stroke',points:[[1,2],[3,4]]}, {op:'scroll',axis:0,steps:-1}]) {
    validate(o); count++;
  }

  // Keymap: a valid table, a keysym fallback, then invalid tables
  check(validateKeymap({mode:'keycode',shift:42,level3:100,chars:{'60':[[44,3]],'94':[[13,0],[57,0]]}}).chars.size === 2,
    'Keymap validation rejected a valid table'); count++;
  check(validateKeymap({mode:'keysym',reason:'x'}).mode === 'keysym', 'Keymap keysym fallback'); count++;
  for (const k of [null, {mode:'other'}, {mode:'keycode',shift:42,level3:null,chars:{'60':[[44,2]]}},
    {mode:'keycode',shift:42,level3:100,chars:{'60':[[0,0]]}}, {mode:'keycode',shift:42,level3:100,chars:{'x':[[30,0]]}},
    {mode:'keycode',shift:42,level3:100,chars:{'60':[[30,0],[30,0],[30,0]]}}]) {
    let rejected = false;
    try { validateKeymap(k); } catch (_) { rejected = true; }
    check(rejected, 'Keymap validation accepted an invalid table'); count++;
  }
  for (const o of [null, {}, {op:'__proto__'}, {op:'capture',path:'/elsewhere'},
    {op:'move',x:NaN,y:2}, {op:'move',x:-1,y:0}, {op:'click',button:1},
    {op:'chord',keys:[]}, {op:'chord',keys:[1,1]}, {op:'text',text:'\n'},
    {op:'stroke',points:[[1,2]]}, {op:'scroll',axis:2,steps:1}]) {
    let rejected = false;
    try { validate(o); } catch (_) { rejected = true; }
    check(rejected, 'Validation accepted invalid input'); count++;
  }
  print(JSON.stringify({ok:true, validation_tests:count, desktop_tested:false}));
}

// --daemon: the long-running worker. Opens the portal session and the PipeWire
// stream, serves requests on control.sock, and shuts down on stop, revocation,
// signals or time limits.
function daemon(dir, lifetime) {
  prerequisites();
  // Resolved BEFORE the control socket exists: a startup throw after
  // add_address() exits without shutdown() and leaves a stale socket that
  // desktop.sh (deliberately) refuses to remove.
  const unixSignalAdd = unixSignalAddApi();
  check(unixSignalAdd, 'Missing GLib Unix signal support');
  const loop = new GLib.MainLoop(null, false);
  const bus = Gio.bus_get_sync(Gio.BusType.SESSION, null);
  const requests = new Map(), timers = new Map(), peers = new Set();
  const heldKeys = new Set(), heldCodes = new Set(), heldButtons = new Set();
  const keymap = loadKeymap(dir);
  let session = null, pipeline = null, sink = null, fd = -1;
  let state = 'starting', closed = false, busy = false, node = null, logical = null;
  let frameSize = null, serial = 0, captureSerial = 0, lastActivity = GLib.get_monotonic_time();
  let cursor = 0, logicalSource = null;
  const startTime = lastActivity;
  const service = new Gio.SocketService();

  // One JSON line on stdout (the run's lifecycle log). Never typed text or images.
  function log(event, info = {}) { print(JSON.stringify({time:new Date().toISOString(),event,...info})); }

  // State returned by the status operation and logged once ready.
  function status() {
    return {state, busy, connection:bus.get_unique_name(), session, node,
            logical_size:logical, logical_source:logicalSource, frame_size:frameSize,
            coordinate_space:'stream logical coordinates', cursor_mode:cursor, cursor_visible:cursor === 2,
            keyboard:keymap.mode === 'keycode' ? {mode:'keycode', source:keymap.source, layout:keymap.layout,
              variant:keymap.variant, characters:keymap.chars.size} : {mode:'keysym', reason:keymap.reason},
            lifetime_min:lifetime, lifetime_remaining_s:lifetime > 0 ?
              Math.max(0, Math.round((startTime+lifetime*60000000-GLib.get_monotonic_time())/1000000)) : null};
  }

  // Synchronous D-Bus call to the portal, 3-second timeout.
  function call(path, iface, method, params) {
    return bus.call_sync(DEST,path,iface,method,params,null,Gio.DBusCallFlags.NONE,3000,null);
  }

  // One RemoteDesktop Notify* input call on the open session.
  function notify(method, signature, args) {
    check(!closed && session, 'Session closed');
    call(ROOT,RD,method,V(signature,[session,{},...args]));
  }

  // Presses or releases a keysym, tracking it so releaseAll() can let it go.
  function key(k, pressed) {
    if (pressed) heldKeys.add(k);
    notify('NotifyKeyboardKeysym','(oa{sv}iu)',[k,pressed ? 1 : 0]);
    if (!pressed) heldKeys.delete(k);
  }

  // Same as key() for an evdev keycode (layout-correct typing).
  function keycode(c, pressed) {
    if (pressed) heldCodes.add(c);
    notify('NotifyKeyboardKeycode','(oa{sv}iu)',[c,pressed ? 1 : 0]);
    if (!pressed) heldCodes.delete(c);
  }

  // One stroke of the table: modifiers down, key, then everything up in reverse
  async function stroke(code, mask) {
    const mods = [];
    if (mask & 1) mods.push(keymap.shift);
    if (mask & 2) mods.push(keymap.level3);
    for (const m of mods) keycode(m,true);
    keycode(code,true); await delay(15); keycode(code,false);
    for (const m of mods.reverse()) keycode(m,false);
    await delay(15);
  }

  // Presses or releases a pointer button, tracking it like key().
  function button(b, pressed) {
    if (pressed) heldButtons.add(b);
    notify('NotifyPointerButton','(oa{sv}iu)',[b,pressed ? 1 : 0]);
    if (!pressed) heldButtons.delete(b);
  }

  // Releases every key, keycode and button still held, so nothing stays stuck
  // after a failure.
  function releaseAll() {
    for (const k of [...heldKeys].reverse()) { try { key(k,false); } catch (e) { log('release-key-failed',{error:e.message}); } }
    for (const c of [...heldCodes].reverse()) { try { keycode(c,false); } catch (e) { log('release-key-failed',{error:e.message}); } }
    for (const b of [...heldButtons]) { try { button(b,false); } catch (e) { log('release-button-failed',{error:e.message}); } }
  }

  // The single exit path, run once: releases input, cancels timers and portal
  // requests, stops the stream, closes the session and the socket, ends the loop.
  function shutdown(reason) {
    if (closed) return;
    log('closing',{reason});
    state = 'closed';
    releaseAll();
    closed = true;
    for (const [id, reject] of timers) { GLib.source_remove(id); reject(Error('Session closed')); }
    timers.clear();
    for (const [path, p] of requests) {
      GLib.source_remove(p.timer);
      try { call(path,PORTAL+'.Request','Close',null); } catch (_) {}
      p.reject(Error('Session closed'));
    }
    requests.clear();
    if (pipeline) pipeline.set_state(Gst.State.NULL);
    if (fd >= 0) { GLib.close(fd); fd = -1; }
    if (session) { try { call(session,PORTAL+'.Session','Close',null); } catch (e) { log('close-session',{error:e.message}); } }
    service.stop(); service.close();
    for (const connection of peers) { try { connection.close(null); } catch (_) {} }
    try { Gio.File.new_for_path(dir+'/control.sock').delete(null); } catch (_) {}
    log('closed',{reason});
    loop.quit();
  }

  // Promise resolved after ms milliseconds; rejected if the session closes first.
  function delay(ms) {
    return new Promise((resolve,reject) => {
      if (closed) { reject(Error('Session closed')); return; }
      const id = GLib.timeout_add(GLib.PRIORITY_DEFAULT,ms,() => {
        timers.delete(id); resolve(); return GLib.SOURCE_REMOVE;
      });
      timers.set(id,reject);
    });
  }

  // Portal request: calls method with a fresh handle token, then resolves when
  // the matching Request.Response signal arrives (60-second timeout).
  function request(iface, method, params) {
    return new Promise((resolve,reject) => {
      const token = 'desktop_'+(++serial)+'_'+GLib.get_monotonic_time();
      const sender = bus.get_unique_name().slice(1).replace(/\./g,'_');
      const path = ROOT+'/request/'+sender+'/'+token;
      const timer = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT,60,() => {
        requests.delete(path);
        try { call(path,PORTAL+'.Request','Close',null); } catch (_) {}
        reject(Error(method+' timed out')); return GLib.SOURCE_REMOVE;
      });
      requests.set(path,{resolve,reject,timer});
      log('portal-request',{method});
      try {
        const actual = call(ROOT,iface,method,params(token)).deep_unpack()[0];
        check(actual === path, 'Unexpected portal request path');
      } catch (e) { GLib.source_remove(timer); requests.delete(path); reject(e); }
    });
  }

  // Portal answers: resolve or reject the matching pending request.
  bus.signal_subscribe(DEST,PORTAL+'.Request','Response',null,null,Gio.DBusSignalFlags.NONE,
    (c,s,path,i,n,params) => {
      const p = requests.get(path); if (!p) return;
      requests.delete(path); GLib.source_remove(p.timer);
      const [code,result] = unpack(params);
      log('portal-response',{code});
      if (code !== 0) p.reject(Error('Portal refused/cancelled: '+code)); else p.resolve(result);
    });

  // Session closed by the portal (user revoked access): shut down.
  bus.signal_subscribe(DEST,PORTAL+'.Session','Closed',null,null,Gio.DBusSignalFlags.NONE,
    (c,s,path) => { if (path === session) shutdown('revoked by portal'); });
  bus.connect('closed',() => shutdown('D-Bus connection closed'));

  // Throws when a point is outside the stream's logical size.
  function bounds(x,y) {
    check(logical && x < logical[0] && y < logical[1], 'Coordinates outside known logical stream size');
  }

  // Absolute pointer move, bounds-checked.
  function move(x,y) { bounds(x,y); notify('NotifyPointerMotionAbsolute','(oa{sv}udd)',[node,x,y]); }

  // Saves a fresh frame as a PNG in captures/ and returns its path and sizes.
  async function capture() {
    // Discard queued old frame. Wait for a new frame, including PipeWire keepalive.
    while (sink.try_pull_sample(0) !== null) {}
    const deadline = GLib.get_monotonic_time()+5000000;
    let sample = null;
    while (!sample && GLib.get_monotonic_time() < deadline) {
      await delay(50);
      sample = sink.try_pull_sample(0);
    }
    check(sample, 'No fresh PipeWire frame within 5 seconds');
    const caps = sample.get_caps().get_structure(0);
    const [,w] = caps.get_int('width'), [,h] = caps.get_int('height');
    frameSize = [w,h];
    const buffer = sample.get_buffer();
    const [ok,map] = buffer.map(Gst.MapFlags.READ);
    check(ok,'Cannot map PNG buffer');
    const path = dir+'/captures/frame-'+(++captureSerial)+'.png';
    try {
      check(map.data.length > 8 && map.data[0] === 137 && map.data[1] === 80, 'Not a PNG frame');
      const file = Gio.File.new_for_path(path);
      const out = file.create(Gio.FileCreateFlags.PRIVATE,null);
      try { out.write_all(map.data,null); } finally { out.close(null); }
    } finally { buffer.unmap(map); }
    return {path,frame_size:frameSize,logical_size:logical,node};
  }

  // Performs one validated input or capture operation.
  async function execute(o) {
    switch (o.op) {
      case 'capture': return await capture();
      case 'move': move(o.x,o.y); return {};
      case 'relative': notify('NotifyPointerMotion','(oa{sv}dd)',[o.dx,o.dy]); return {};
      case 'click': {
        const b = o.button === undefined ? 272 : o.button;
        button(b,true); await delay(60); button(b,false); return {};
      }
      case 'chord':
        for (const k of o.keys) key(k,true);
        await delay(60);
        for (const k of [...o.keys].reverse()) key(k,false);
        return {};
      case 'text':
        for (const ch of Array.from(o.text)) {
          const cp = ch.codePointAt(0);
          const strokes = keymap.mode === 'keycode' ? keymap.chars.get(cp) : undefined;
          if (strokes) { for (const [code,mask] of strokes) await stroke(code,mask); continue; }
          const k = cp <= 255 ? cp : 0x01000000+cp;
          key(k,true); await delay(15); key(k,false); await delay(15);
        }
        return {};
      case 'stroke':
        for (const [x,y] of o.points) bounds(x,y); // Validate whole path BEFORE pressing.
        move(...o.points[0]); await delay(60); button(272,true); await delay(60);
        for (const p of o.points.slice(1)) { move(...p); await delay(15); }
        button(272,false); return {};
      case 'scroll': notify('NotifyPointerAxisDiscrete','(oa{sv}ui)',[o.axis,o.steps]); return {};
      default: throw Error('Operation not executable');
    }
  }

  // Handles one request: status and stop at any time, the rest only when ready
  // and not busy. Held input is always released afterwards.
  async function dispatch(o) {
    validate(o);
    lastActivity = GLib.get_monotonic_time();
    if (o.op === 'status') return status();
    if (o.op === 'stop') return {stopping:true};
    check(state === 'ready','Desktop is not ready: '+state);
    check(!busy,'Busy: wait for the outstanding request; no commands queued');
    busy = true;
    log('command-begin',{op:o.op}); // Never log typed text, keysyms or image content.
    try {
      const result = await execute(o);
      log('command-done',{op:o.op});
      return {...result,session};
    } finally { releaseAll(); busy = false; }
  }

  service.add_address(new Gio.UnixSocketAddress({path:dir+'/control.sock'}),
    Gio.SocketType.STREAM,Gio.SocketProtocol.DEFAULT,null);

  // One client connection (at most 8): read one JSON line within 15 seconds,
  // dispatch it, send one reply, close.
  service.connect('incoming',(svc,connection) => {
    if (peers.size >= 8) { connection.close(null); return true; }
    peers.add(connection);
    const cancellable = new Gio.Cancellable();
    const deadline = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT,15,() => {
      cancellable.cancel(); return GLib.SOURCE_REMOVE;
    });
    let bytes = [], ended = false;

    // Writes the single reply, closes the connection, shuts down after a stop.
    function finish(response,stop) {
      if (ended) return; ended = true;
      if (GLib.MainContext.default().find_source_by_id(deadline)) GLib.source_remove(deadline);
      const output = ByteArray.fromString(JSON.stringify(response)+'\n');
      connection.get_output_stream().write_all_async(output,GLib.PRIORITY_DEFAULT,cancellable,(stream,res) => {
        try { stream.write_all_finish(res); } catch (e) { log('reply-failed',{error:e.message}); }
        try { connection.close(null); } catch (_) {}
        peers.delete(connection);
        if (stop) shutdown('explicit stop');
      });
    }

    // Reads chunks up to the newline (32 KiB max), then parses and dispatches.
    function read() {
      connection.get_input_stream().read_bytes_async(1024,GLib.PRIORITY_DEFAULT,cancellable,(stream,res) => {
        try {
          const chunk = stream.read_bytes_finish(res).get_data();
          check(chunk && chunk.length,'Empty request');
          let complete = false;
          for (const b of chunk) {
            if (b === 10) { complete = true; break; }
            bytes.push(b); check(bytes.length <= MAX_INPUT,'Request too large');
          }
          if (!complete) { read(); return; }
          const o = JSON.parse(ByteArray.toString(Uint8Array.from(bytes)));
          dispatch(o).then(result => finish({ok:true,...result},o.op === 'stop'),
            e => finish({ok:false,error:e.message},false));
        } catch (e) { finish({ok:false,error:e.message},false); }
      });
    }
    read(); return true;
  });

  service.start();

  // Startup: probe the portal, create the session, select devices and source,
  // start (the user approves), open the PipeWire stream, and wait for a real
  // frame before reporting ready.
  async function bootstrap() {
    const probe = portalProbe(bus);
    cursor = probe.cursor_mode;
    log('portal',probe);
    log('keyboard',keymap.mode === 'keycode' ? {mode:'keycode',source:keymap.source,layout:keymap.layout,
      variant:keymap.variant,characters:keymap.chars.size} : {mode:'keysym',reason:keymap.reason});
    if (cursor !== 2) log('cursor-not-embedded',{cursor_mode:cursor}); // Captures will not show the pointer.
    const opts = t => ({handle_token:V('s',t)});
    const created = await request(RD,'CreateSession',t => V('(a{sv})',[{
      ...opts(t),session_handle_token:V('s','desktop_'+GLib.get_monotonic_time()),
    }]));
    session = created.session_handle;
    await request(RD,'SelectDevices',t => V('(oa{sv})',[session,{...opts(t),types:V('u',3)}]));
    await request(SC,'SelectSources',t => V('(oa{sv})',[session,{
      ...opts(t),types:V('u',1),multiple:V('b',false),...(cursor ? {cursor_mode:V('u',cursor)} : {}),
    }]));
    const started = await request(RD,'Start',t => V('(osa{sv})',[session,'',opts(t)]));
    check((started.devices & 3) === 3,'Keyboard AND pointer were not granted');
    check(started.streams && started.streams.length === 1,'Expected exactly one screen stream');
    const [id,meta] = started.streams[0]; node = id;

    // Stream metadata keys vary by backend: logical_size, else size, else (after
    // the first frame) the frame size, reported as logical_source in status.
    logical = meta.logical_size || meta.size || null;
    logicalSource = meta.logical_size ? 'logical_size' : meta.size ? 'size' : null;
    if (logical) check(logical.length === 2 && logical.every(n => integer(n,1,32768)), 'Invalid logical stream size');
    const [reply,fds] = bus.call_with_unix_fd_list_sync(DEST,ROOT,SC,'OpenPipeWireRemote',
      V('(oa{sv})',[session,{}]),new GLib.VariantType('(h)'),Gio.DBusCallFlags.NONE,3000,null,null);
    fd = fds.get(reply.deep_unpack()[0]);
    pipeline = Gst.parse_launch('pipewiresrc name=source keepalive-time=250 ! videoconvert ! videorate ! video/x-raw,framerate=2/1 ! pngenc ! appsink name=frames max-buffers=1 drop=true sync=false');
    const source = pipeline.get_by_name('source');
    source.set_property('fd',fd);
    if (meta['pipewire-serial'] !== undefined && source.constructor.find_property('target-object'))
      source.set_property('target-object',String(meta['pipewire-serial']));
    else source.set_property('path',String(node));
    sink = pipeline.get_by_name('frames');
    const gstBus = pipeline.get_bus(); gstBus.add_signal_watch();
    gstBus.connect('message',(b,message) => {
      if (message.type === Gst.MessageType.ERROR) {
        const [error] = message.parse_error(); shutdown('GStreamer: '+error.message);
      } else if (message.type === Gst.MessageType.EOS) shutdown('PipeWire end of stream');
    });
    check(pipeline.set_state(Gst.State.PLAYING) !== Gst.StateChangeReturn.FAILURE,'Cannot start capture stream');
    // Readiness requires a real frame, not merely an accepted D-Bus call.
    const deadline = GLib.get_monotonic_time()+8000000;
    let sample = null;
    while (!sample && GLib.get_monotonic_time() < deadline) { await delay(50); sample = sink.try_pull_sample(0); }
    check(sample,'PipeWire produced no frame');
    const caps = sample.get_caps().get_structure(0);
    frameSize = [caps.get_int('width')[1],caps.get_int('height')[1]];
    if (!logical) {
      check(frameSize.every(n => integer(n,1,32768)), 'Missing logical stream size');
      logical = frameSize; logicalSource = 'frame';
      log('logical-size-fallback',{frame_size:frameSize}); // Wrong under fractional scaling: verify.
    }
    state = 'ready'; lastActivity = GLib.get_monotonic_time();
    log('ready',status());
  }

  // SIGTERM and SIGINT: clean shutdown.
  unixSignalAdd(GLib.PRIORITY_DEFAULT,15,() => { shutdown('SIGTERM'); return GLib.SOURCE_REMOVE; });
  unixSignalAdd(GLib.PRIORITY_DEFAULT,2,() => { shutdown('SIGINT'); return GLib.SOURCE_REMOVE; });

  // Once per second: lifetime, startup and idle limits.
  GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT,1,() => {
    const now = GLib.get_monotonic_time();
    if (lifetime > 0 && now-startTime > lifetime*60000000) shutdown(lifetime+' minute lifetime limit');
    else if (state === 'starting' && now-startTime > 90000000) shutdown('startup timeout');
    else if (now-lastActivity > 600000000) shutdown('10 minute idle limit');
    return closed ? GLib.SOURCE_REMOVE : GLib.SOURCE_CONTINUE;
  });
  bootstrap().catch(e => { log('startup-error',{error:e.message,stack:e.stack}); shutdown('startup failed: '+e.message); });
  log('listening');
  loop.run();
}

// Entry point: --doctor, --selftest, --client DIR, --daemon DIR [lifetime minutes].
let exitCode = 0;
try {
    switch (ARGV[0]) {
    case '--doctor': {
      prerequisites();
      const portal = portalProbe(Gio.bus_get_sync(Gio.BusType.SESSION, null));
      print(JSON.stringify({ok:true,dependencies:true,portal,desktop_tested:false}));
      break;
    }
    case '--selftest': selftest(); break;
    case '--client': check(ARGV[1],'Missing runtime directory'); exitCode = client(ARGV[1]); break;
    case '--daemon': check(ARGV[1],'Missing runtime directory'); daemon(ARGV[1], lifetimeMinutes(ARGV[2])); break;
    default: throw Error('Use --doctor, --selftest, --client DIR or --daemon DIR');
    }
} catch (e) { printerr(JSON.stringify({ok:false,error:e.message})); exitCode = 1; }
imports.system.exit(exitCode);
