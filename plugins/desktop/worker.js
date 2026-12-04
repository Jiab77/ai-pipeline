// ==============================================================================
// plugins/desktop/worker.js — Desktop portal and PipeWire worker
// ==============================================================================
// Owns the D-Bus connection, RemoteDesktop session and PipeWire stream.
// Handles local socket requests, input events and screen capture through GJS.
//
// Author: Jiab77
// Collaborator: Jarvis
// Version: 0.1.0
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
const V = (t, x) => new GLib.Variant(t, x);
const unpack = x => x instanceof GLib.Variant ? unpack(x.deep_unpack()) :
  Array.isArray(x) ? x.map(unpack) : x && typeof x === 'object' ?
  Object.fromEntries(Object.entries(x).map(([k, v]) => [k, unpack(v)])) : x;
function check(ok, msg) { if (!ok) throw Error(msg); }
function integer(n, lo, hi) { return Number.isInteger(n) && n >= lo && n <= hi; }
function number(n) { return typeof n === 'number' && Number.isFinite(n); }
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
function prerequisites() {
  Gst.init(null);
  for (const name of ['pipewiresrc', 'videoconvert', 'videorate', 'pngenc', 'appsink'])
    check(Gst.ElementFactory.find(name), 'Missing GStreamer element: ' + name);
  check(typeof GstApp.AppSink.prototype.try_pull_sample === 'function', 'Missing GstApp introspection');
  check(typeof Gio.DBusConnection.prototype.call_with_unix_fd_list_sync === 'function', 'Missing Gio Unix FD support');
}
function client(dir) {
  // GioUnix is separate on recent GLib; older releases expose Gio.UnixInputStream.
  let UnixInputStream;
  try { UnixInputStream = imports.gi.GioUnix.InputStream; }
  catch (_) { UnixInputStream = Gio.UnixInputStream; }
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
function selftest() {
  let count = 0;
  for (const o of [{op:'status'}, {op:'stop'}, {op:'capture'}, {op:'move',x:10,y:20},
                   {op:'relative',dx:-5,dy:2}, {op:'click'}, {op:'click',button:273},
                   {op:'chord',keys:[65507,110]}, {op:'text',text:'Été 🙂'},
                   {op:'stroke',points:[[1,2],[3,4]]}, {op:'scroll',axis:0,steps:-1}]) {
    validate(o); count++;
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
function daemon(dir) {
  prerequisites();
  const loop = new GLib.MainLoop(null, false);
  const bus = Gio.bus_get_sync(Gio.BusType.SESSION, null);
  const requests = new Map(), timers = new Map(), peers = new Set();
  const heldKeys = new Set(), heldButtons = new Set();
  let session = null, pipeline = null, sink = null, fd = -1;
  let state = 'starting', closed = false, busy = false, node = null, logical = null;
  let frameSize = null, serial = 0, captureSerial = 0, lastActivity = GLib.get_monotonic_time();
  const startTime = lastActivity;
  const service = new Gio.SocketService();
  function log(event, info = {}) { print(JSON.stringify({time:new Date().toISOString(),event,...info})); }
  function status() {
    return {state, busy, connection:bus.get_unique_name(), session, node,
            logical_size:logical, frame_size:frameSize, coordinate_space:'stream logical coordinates'};
  }
  function call(path, iface, method, params) {
    return bus.call_sync(DEST,path,iface,method,params,null,Gio.DBusCallFlags.NONE,3000,null);
  }
  function notify(method, signature, args) {
    check(!closed && session, 'Session closed');
    call(ROOT,RD,method,V(signature,[session,{},...args]));
  }
  function key(k, pressed) {
    if (pressed) heldKeys.add(k);
    notify('NotifyKeyboardKeysym','(oa{sv}iu)',[k,pressed ? 1 : 0]);
    if (!pressed) heldKeys.delete(k);
  }
  function button(b, pressed) {
    if (pressed) heldButtons.add(b);
    notify('NotifyPointerButton','(oa{sv}iu)',[b,pressed ? 1 : 0]);
    if (!pressed) heldButtons.delete(b);
  }
  function releaseAll() {
    for (const k of [...heldKeys].reverse()) { try { key(k,false); } catch (e) { log('release-key-failed',{error:e.message}); } }
    for (const b of [...heldButtons]) { try { button(b,false); } catch (e) { log('release-button-failed',{error:e.message}); } }
  }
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
  function delay(ms) {
    return new Promise((resolve,reject) => {
      if (closed) { reject(Error('Session closed')); return; }
      const id = GLib.timeout_add(GLib.PRIORITY_DEFAULT,ms,() => {
        timers.delete(id); resolve(); return GLib.SOURCE_REMOVE;
      });
      timers.set(id,reject);
    });
  }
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
  bus.signal_subscribe(DEST,PORTAL+'.Request','Response',null,null,Gio.DBusSignalFlags.NONE,
    (c,s,path,i,n,params) => {
      const p = requests.get(path); if (!p) return;
      requests.delete(path); GLib.source_remove(p.timer);
      const [code,result] = unpack(params);
      log('portal-response',{code});
      if (code !== 0) p.reject(Error('Portal refused/cancelled: '+code)); else p.resolve(result);
    });
  bus.signal_subscribe(DEST,PORTAL+'.Session','Closed',null,null,Gio.DBusSignalFlags.NONE,
    (c,s,path) => { if (path === session) shutdown('revoked by portal'); });
  bus.connect('closed',() => shutdown('D-Bus connection closed'));
  function bounds(x,y) {
    check(logical && x < logical[0] && y < logical[1], 'Coordinates outside known logical stream size');
  }
  function move(x,y) { bounds(x,y); notify('NotifyPointerMotionAbsolute','(oa{sv}udd)',[node,x,y]); }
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
          const cp = ch.codePointAt(0), k = cp <= 255 ? cp : 0x01000000+cp;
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
  service.connect('incoming',(svc,connection) => {
    if (peers.size >= 8) { connection.close(null); return true; }
    peers.add(connection);
    const cancellable = new Gio.Cancellable();
    const deadline = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT,15,() => {
      cancellable.cancel(); return GLib.SOURCE_REMOVE;
    });
    let bytes = [], ended = false;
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
  async function bootstrap() {
    const props = unpack(call(ROOT,'org.freedesktop.DBus.Properties','GetAll',V('(s)',[SC])))[0];
    check((props.AvailableCursorModes & 2) === 2,'Embedded cursor mode unavailable');
    const opts = t => ({handle_token:V('s',t)});
    const created = await request(RD,'CreateSession',t => V('(a{sv})',[{
      ...opts(t),session_handle_token:V('s','desktop_'+GLib.get_monotonic_time()),
    }]));
    session = created.session_handle;
    await request(RD,'SelectDevices',t => V('(oa{sv})',[session,{...opts(t),types:V('u',3)}]));
    await request(SC,'SelectSources',t => V('(oa{sv})',[session,{
      ...opts(t),types:V('u',1),multiple:V('b',false),cursor_mode:V('u',2),
    }]));
    const started = await request(RD,'Start',t => V('(osa{sv})',[session,'',opts(t)]));
    check((started.devices & 3) === 3,'Keyboard AND pointer were not granted');
    check(started.streams && started.streams.length === 1,'Expected exactly one screen stream');
    const [id,meta] = started.streams[0]; node = id;
    logical = meta.logical_size || meta.size || null;
    check(logical && logical.length === 2 && logical.every(n => integer(n,1,32768)), 'Missing logical stream size');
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
    state = 'ready'; lastActivity = GLib.get_monotonic_time();
    log('ready',status());
  }
  // GLibUnix is separate on recent GLib; retain the pre-split fallback.
  let unixSignalAdd;
  try { unixSignalAdd = imports.gi.GLibUnix.signal_add; }
  catch (_) { unixSignalAdd = GLib.unix_signal_add; }
  unixSignalAdd(GLib.PRIORITY_DEFAULT,15,() => { shutdown('SIGTERM'); return GLib.SOURCE_REMOVE; });
  unixSignalAdd(GLib.PRIORITY_DEFAULT,2,() => { shutdown('SIGINT'); return GLib.SOURCE_REMOVE; });
  GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT,1,() => {
    const now = GLib.get_monotonic_time();
    if (now-startTime > 1800000000) shutdown('30 minute lifetime limit');
    else if (state === 'starting' && now-startTime > 90000000) shutdown('startup timeout');
    else if (now-lastActivity > 600000000) shutdown('10 minute idle limit');
    return closed ? GLib.SOURCE_REMOVE : GLib.SOURCE_CONTINUE;
  });
  bootstrap().catch(e => { log('startup-error',{error:e.message,stack:e.stack}); shutdown('startup failed: '+e.message); });
  log('listening');
  loop.run();
}
let exitCode = 0;
try {
    switch (ARGV[0]) {
    case '--doctor': prerequisites(); print(JSON.stringify({ok:true,dependencies:true,desktop_tested:false})); break;
    case '--selftest': selftest(); break;
    case '--client': check(ARGV[1],'Missing runtime directory'); exitCode = client(ARGV[1]); break;
    case '--daemon': check(ARGV[1],'Missing runtime directory'); daemon(ARGV[1]); break;
    default: throw Error('Use --doctor, --selftest, --client DIR or --daemon DIR');
    }
} catch (e) { printerr(JSON.stringify({ok:false,error:e.message})); exitCode = 1; }
imports.system.exit(exitCode);
