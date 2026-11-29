import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

const discoveryPort = 45454;
const httpPort = 45455;
final _sep = Platform.pathSeparator;

String _rid() {
  final r = Random.secure();
  return List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
}

String safeName(String n) => n.replaceAll(RegExp(r'[^\w.\- ]'), '_');
String baseName(String p) => p.split(RegExp(r'[\\/]')).last;

class Msg {
  final String id, from, to;
  final int ts;
  final String? text, fileName;
  final int? fileSize;
  Msg({required this.id, required this.from, required this.to, required this.ts, this.text, this.fileName, this.fileSize});

  factory Msg.fromJson(Map j) => Msg(
        id: j['id'], from: j['from'], to: j['to'], ts: j['ts'],
        text: j['text'], fileName: j['fileName'], fileSize: j['fileSize'],
      );
  Map<String, dynamic> toJson() => {
        'id': id, 'from': from, 'to': to, 'ts': ts,
        if (text != null) 'text': text,
        if (fileName != null) 'fileName': fileName,
        if (fileSize != null) 'fileSize': fileSize,
      };
}

class Peer {
  final String id;
  String name, platform;
  String ip = '';
  int port = httpPort;
  DateTime lastSeen = DateTime.fromMillisecondsSinceEpoch(0);
  Peer(this.id, this.name, this.platform);
  bool get online => DateTime.now().difference(lastSeen).inSeconds < 7;
  bool get recentlySeen => DateTime.now().difference(lastSeen).inSeconds < 4;
}

/// Everything: discovery (UDP broadcast), server (HTTP), local storage, sync.
class LanService extends ChangeNotifier {
  late Directory _root, _chatDir, mediaDir;
  String myId = '', myName = '', pin = '', myIp = '';
  final platform = Platform.isAndroid
      ? 'android'
      : Platform.isWindows
          ? 'windows'
          : Platform.isMacOS
              ? 'macos'
              : 'other';
  int port = httpPort;
  String? error;

  final peers = <String, Peer>{};
  final chats = <String, List<Msg>>{};
  final _ids = <String, Set<String>>{};
  final _syncing = <String>{};
  final _downloading = <String>{};
  final _pinging = <String>{};
  HttpServer? _http;
  RawDatagramSocket? _udp;
  Timer? _ticker;

  String get storagePath => _root.path;

  Future<void> init() async {
    _root = await getApplicationSupportDirectory();
    _chatDir = Directory('${_root.path}${_sep}chats')..createSync(recursive: true);
    mediaDir = Directory('${_root.path}${_sep}media')..createSync(recursive: true);

    final idFile = File('${_root.path}${_sep}identity.json');
    if (idFile.existsSync()) {
      final j = jsonDecode(idFile.readAsStringSync());
      myId = j['id'];
      myName = j['name'];
      pin = j['pin'] ?? '';
    } else {
      myId = _rid();
      myName = Platform.localHostname;
      _saveIdentity();
    }

    final pf = File('${_root.path}${_sep}peers.json');
    if (pf.existsSync()) {
      (jsonDecode(pf.readAsStringSync()) as Map).forEach((id, v) {
        final p = Peer(id, v['name'], v['platform']);
        p.ip = v['ip'] ?? '';
        p.port = v['port'] ?? httpPort;
        peers[id] = p;
      });
    }
    for (final f in _chatDir.listSync().whereType<File>()) {
      if (!f.path.endsWith('.jsonl')) continue;
      final pid = baseName(f.path).replaceAll('.jsonl', '');
      final list = <Msg>[];
      for (final line in f.readAsLinesSync()) {
        if (line.trim().isEmpty) continue;
        try {
          list.add(Msg.fromJson(jsonDecode(line)));
        } catch (_) {}
      }
      list.sort((a, b) => a.ts.compareTo(b.ts));
      chats[pid] = list;
      _ids[pid] = list.map((m) => m.id).toSet();
      peers.putIfAbsent(pid, () => Peer(pid, 'Unknown device', 'other'));
    }

    try {
      try {
        _http = await HttpServer.bind(InternetAddress.anyIPv4, httpPort);
      } catch (_) {
        _http = await HttpServer.bind(InternetAddress.anyIPv4, 0);
      }
      port = _http!.port;
      _serve();
      _udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, discoveryPort, reuseAddress: true);
      _udp!.broadcastEnabled = true;
      _udp!.listen((e) {
        if (e != RawSocketEvent.read) return;
        Datagram? d;
        while ((d = _udp!.receive()) != null) {
          _onBeacon(d!);
        }
      });
      _announce();
    } catch (e) {
      error = 'Network start failed: $e';
    }
    _refreshIps();
    _ticker = Timer.periodic(const Duration(seconds: 2), (_) {
      _announce();
      // UDP broadcast is unreliable on hotspots/firewalls: also check known peers directly over HTTP.
      for (final p in peers.values) {
        if (p.ip.isNotEmpty && !p.recentlySeen) _ping(p);
      }
      notifyListeners();
    });
  }

  void _saveIdentity() => File('${_root.path}${_sep}identity.json')
      .writeAsStringSync(jsonEncode({'id': myId, 'name': myName, 'pin': pin}));

  void _savePeers() => File('${_root.path}${_sep}peers.json').writeAsStringSync(
      jsonEncode({for (final p in peers.values) p.id: {'name': p.name, 'platform': p.platform, 'ip': p.ip, 'port': p.port}}));

  void setName(String n) {
    if (n.trim().isEmpty) return;
    myName = n.trim();
    _saveIdentity();
    notifyListeners();
  }

  void setPin(String p) {
    pin = p.trim();
    _saveIdentity();
    notifyListeners();
  }

  // ---------------- discovery ----------------
  /// All usable private IPv4 addresses of this device (hotspot / WiFi / ethernet).
  List<String> localIps = [];

  Future<void> _refreshIps() async {
    final ips = <String>[];
    try {
      for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
        for (final a in i.addresses) {
          if (a.isLoopback || a.address.startsWith('169.254')) continue;
          ips.add(a.address);
        }
      }
    } catch (_) {}
    localIps = ips;
    myIp = ips.isEmpty ? '' : ips.first;
  }

  Future<void> _announce() async {
    final s = _udp;
    if (s == null) return;
    await _refreshIps();
    final data = utf8.encode(jsonEncode({'app': 'lantalk', 'id': myId, 'name': myName, 'platform': platform, 'port': port}));
    final targets = <String>{'255.255.255.255'};
    for (final ip in localIps) {
      final o = ip.split('.');
      targets.add('${o[0]}.${o[1]}.${o[2]}.255');
    }
    for (final t in targets) {
      try {
        s.send(data, InternetAddress(t), discoveryPort);
      } catch (_) {}
    }
  }

  /// Register/refresh a peer that we just heard from (UDP beacon, HTTP hello or ping reply).
  Peer _touch(String id, String name, String platform, String ip, int port) {
    final p = peers.putIfAbsent(id, () => Peer(id, name, platform));
    final wasOnline = p.online;
    final changed = p.name != name || p.platform != platform || p.ip != ip || p.port != port;
    p.name = name;
    p.platform = platform;
    p.ip = ip;
    p.port = port;
    p.lastSeen = DateTime.now();
    if (changed || !_ids.containsKey(id)) _savePeers();
    if (!wasOnline || changed) {
      notifyListeners();
      if (!wasOnline) Future.delayed(const Duration(milliseconds: 400), () => sync(p));
    }
    return p;
  }

  Map<String, dynamic> get _hello => {'id': myId, 'name': myName, 'platform': platform, 'port': port};

  Future<Map?> _helloTo(String ip, int port) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      final r = await c.postUrl(Uri.parse('http://$ip:$port/hello'));
      r.headers.contentType = ContentType.json;
      r.add(utf8.encode(jsonEncode(_hello)));
      final resp = await r.close().timeout(const Duration(seconds: 4));
      final s = await utf8.decoder.bind(resp).join();
      if (resp.statusCode != 200) return null;
      final j = jsonDecode(s);
      return (j is Map && j['app'] == 'lantalk') ? j : null;
    } catch (_) {
      return null;
    } finally {
      c.close(force: true);
    }
  }

  Future<void> _ping(Peer p) async {
    if (!_pinging.add(p.id)) return;
    try {
      final j = await _helloTo(p.ip, p.port);
      if (j != null && j['id'] == p.id) _touch(p.id, j['name'], j['platform'], p.ip, j['port']);
    } finally {
      _pinging.remove(p.id);
    }
  }

  /// QR payload other devices scan to connect to this one.
  String get pairPayload => jsonEncode({'app': 'lantalk', 'ips': localIps, 'port': port, 'pin': pin, 'id': myId, 'name': myName});

  /// Connect directly by IP (typed or scanned). Returns null on success, else an error message.
  Future<String?> connectTo(List<String> ips, int port, {String? pinFromPair}) async {
    for (final ip in ips) {
      final j = await _helloTo(ip.trim(), port);
      if (j == null) continue;
      if (j['id'] == myId) return 'That is this device.';
      if (pinFromPair != null && pinFromPair != pin) {
        pin = pinFromPair;
        _saveIdentity();
      }
      _touch(j['id'], j['name'], j['platform'], ip.trim(), j['port']);
      return null;
    }
    return 'Could not reach the device. Make sure both are on the same WiFi/hotspot and LanTalk is open.';
  }

  /// Handles scanned QR text. Returns null on success, else an error message.
  Future<String?> connectFromQr(String text) async {
    try {
      final j = jsonDecode(text);
      if (j is! Map || j['app'] != 'lantalk') return 'Not a LanTalk QR code.';
      return connectTo(List<String>.from(j['ips'] ?? []), j['port'] ?? httpPort, pinFromPair: (j['pin'] ?? '') as String);
    } catch (_) {
      return 'Not a LanTalk QR code.';
    }
  }

  void _onBeacon(Datagram d) {
    try {
      final j = jsonDecode(utf8.decode(d.data));
      if (j['app'] != 'lantalk' || j['id'] == myId) return;
      _touch(j['id'], j['name'], j['platform'], d.address.address, j['port']);
    } catch (_) {}
  }

  // ---------------- storage ----------------
  String peerOf(Msg m) => m.from == myId ? m.to : m.from;
  String mediaPath(Msg m) => '${mediaDir.path}$_sep${m.id}_${safeName(m.fileName!)}';
  bool hasFile(Msg m) => m.fileName != null && File(mediaPath(m)).existsSync();

  bool _valid(Msg m, String peerId) =>
      (m.from == peerId && m.to == myId) || (m.from == myId && m.to == peerId);

  Future<bool> _store(Msg m) async {
    final pid = peerOf(m);
    final ids = _ids.putIfAbsent(pid, () => {});
    if (!ids.add(m.id)) return false;
    final list = chats.putIfAbsent(pid, () => []);
    list.add(m);
    list.sort((a, b) => a.ts.compareTo(b.ts));
    peers.putIfAbsent(pid, () => Peer(pid, 'Unknown device', 'other'));
    await File('${_chatDir.path}$_sep$pid.jsonl')
        .writeAsString('${jsonEncode(m.toJson())}\n', mode: FileMode.append, flush: true);
    return true;
  }

  // ---------------- server ----------------
  void _serve() {
    _http!.listen((req) async {
      try {
        if (req.method == 'POST' && req.uri.path == '/hello') {
          final j = jsonDecode(await utf8.decoder.bind(req).join());
          final ip = req.connectionInfo?.remoteAddress.address;
          if (j is Map && j['id'] != null && ip != null && j['id'] != myId) {
            _touch(j['id'], j['name'], j['platform'], ip, j['port']);
          }
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'app': 'lantalk', ..._hello}));
          await req.response.close();
          return;
        }
        if (pin.isNotEmpty && req.headers.value('x-pin') != pin) {
          req.response.statusCode = 403;
          await req.response.close();
          return;
        }
        final from = req.headers.value('x-from') ?? '';
        final path = req.uri.path;
        if (req.method == 'POST' && path == '/msg') {
          final list = jsonDecode(await utf8.decoder.bind(req).join()) as List;
          var added = false;
          for (final j in list) {
            final m = Msg.fromJson(j);
            if (_valid(m, from) && await _store(m)) added = true;
          }
          await req.response.close();
          if (added) {
            notifyListeners();
            final p = peers[from];
            if (p != null) _fetchFiles(p);
          }
        } else if (req.method == 'POST' && path == '/sync') {
          final body = jsonDecode(await utf8.decoder.bind(req).join());
          final have = Set<String>.from(body['ids']);
          final mine = chats[from] ?? [];
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'ids': mine.map((m) => m.id).toList(),
            'messages': mine.where((m) => !have.contains(m.id)).map((m) => m.toJson()).toList(),
          }));
          await req.response.close();
        } else if (req.method == 'GET' && path.startsWith('/file/')) {
          final id = path.substring(6);
          final m = (chats[from] ?? []).where((m) => m.id == id && m.fileName != null).firstOrNull;
          final f = m == null ? null : File(mediaPath(m));
          if (f == null || !f.existsSync()) {
            req.response.statusCode = 404;
            await req.response.close();
          } else {
            req.response.headers.contentLength = f.lengthSync();
            await req.response.addStream(f.openRead());
            await req.response.close();
          }
        } else {
          req.response.statusCode = 404;
          await req.response.close();
        }
      } catch (_) {
        try {
          req.response.statusCode = 500;
          await req.response.close();
        } catch (_) {}
      }
    });
  }

  // ---------------- client ----------------
  Future<String?> _post(Peer p, String path, Object body) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final r = await c.postUrl(Uri.parse('http://${p.ip}:${p.port}$path'));
      r.headers.set('x-from', myId);
      r.headers.set('x-pin', pin);
      r.headers.contentType = ContentType.json;
      r.add(utf8.encode(jsonEncode(body)));
      final resp = await r.close();
      final s = await utf8.decoder.bind(resp).join();
      return resp.statusCode == 200 ? s : null;
    } catch (_) {
      return null;
    } finally {
      c.close(force: true);
    }
  }

  Future<void> _fetchFiles(Peer p) async {
    for (final m in List<Msg>.from(chats[p.id] ?? [])) {
      if (m.fileName == null || m.from != p.id || hasFile(m) || !_downloading.add(m.id)) continue;
      final c = HttpClient()..connectionTimeout = const Duration(seconds: 4);
      try {
        final r = await c.getUrl(Uri.parse('http://${p.ip}:${p.port}/file/${m.id}'));
        r.headers.set('x-from', myId);
        r.headers.set('x-pin', pin);
        final resp = await r.close();
        if (resp.statusCode == 200) {
          final part = File('${mediaPath(m)}.part');
          final sink = part.openWrite();
          await resp.pipe(sink);
          await part.rename(mediaPath(m));
          notifyListeners();
        } else {
          await resp.drain();
        }
      } catch (_) {
      } finally {
        c.close(force: true);
        _downloading.remove(m.id);
      }
    }
  }

  /// Exchange missing messages both ways, then pull missing media.
  Future<void> sync(Peer p) async {
    if (p.ip.isEmpty || !_syncing.add(p.id)) return;
    try {
      final mine = chats[p.id] ?? [];
      final r = await _post(p, '/sync', {'ids': mine.map((m) => m.id).toList()});
      if (r == null) return;
      final j = jsonDecode(r);
      final theirs = Set<String>.from(j['ids']);
      for (final mj in j['messages']) {
        final m = Msg.fromJson(mj);
        if (_valid(m, p.id)) await _store(m);
      }
      final push = (chats[p.id] ?? []).where((m) => !theirs.contains(m.id)).toList();
      for (var i = 0; i < push.length; i += 200) {
        await _post(p, '/msg', push.sublist(i, min(i + 200, push.length)).map((m) => m.toJson()).toList());
      }
      notifyListeners();
      await _fetchFiles(p);
    } finally {
      _syncing.remove(p.id);
    }
  }

  Future<void> _send(Peer p, {String? text, String? fileName, int? size, String? id, String? srcPath}) async {
    final m = Msg(id: id ?? _rid(), from: myId, to: p.id, ts: DateTime.now().millisecondsSinceEpoch,
        text: text, fileName: fileName, fileSize: size);
    if (srcPath != null) await File(srcPath).copy(mediaPath(m));
    await _store(m);
    notifyListeners();
    if (p.online) await _post(p, '/msg', [m.toJson()]);
  }

  Future<void> sendText(Peer p, String t) => _send(p, text: t);

  Future<void> sendFile(Peer p, String path) async {
    final f = File(path);
    await _send(p, fileName: baseName(path), size: await f.length(), srcPath: path);
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _udp?.close();
    _http?.close(force: true);
    super.dispose();
  }
}
