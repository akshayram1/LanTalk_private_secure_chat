import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:open_filex/open_filex.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'core.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final svc = LanService();
  await svc.init();
  runApp(MaterialApp(
    title: 'LanTalk',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(colorSchemeSeed: Colors.teal, useMaterial3: true),
    home: Home(svc),
  ));
}

IconData platformIcon(String p) => switch (p) {
      'android' => Icons.phone_android,
      'windows' => Icons.laptop_windows,
      'macos' => Icons.laptop_mac,
      _ => Icons.devices,
    };

String platformLabel(String p) => switch (p) {
      'android' => 'Android',
      'windows' => 'Windows',
      'macos' => 'Mac',
      _ => 'Device',
    };

class Home extends StatelessWidget {
  final LanService svc;
  const Home(this.svc, {super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: svc,
      builder: (context, _) {
        final peers = svc.peers.values.toList()
          ..sort((a, b) {
            if (a.online != b.online) return a.online ? -1 : 1;
            return a.name.compareTo(b.name);
          });
        return Scaffold(
          appBar: AppBar(
            title: const Text('LanTalk'),
            actions: [
              if (Platform.isAndroid)
                IconButton(tooltip: 'Scan QR', icon: const Icon(Icons.qr_code_scanner), onPressed: () => _scan(context)),
              IconButton(tooltip: 'Show my QR', icon: const Icon(Icons.qr_code), onPressed: () => _showQr(context)),
              IconButton(tooltip: 'Connect by IP', icon: const Icon(Icons.lan), onPressed: () => _connectIp(context)),
              IconButton(icon: const Icon(Icons.settings), onPressed: () => _settings(context)),
            ],
          ),
          body: Column(children: [
            ListTile(
              leading: Icon(platformIcon(svc.platform)),
              title: Text('This device: ${svc.myName}'),
              subtitle: Text('${platformLabel(svc.platform)} • ${svc.localIps.isEmpty ? "no network" : svc.localIps.join(", ")}'),
            ),
            if (svc.error != null) Padding(padding: const EdgeInsets.all(8), child: Text(svc.error!, style: const TextStyle(color: Colors.red))),
            const Divider(height: 1),
            Expanded(
              child: peers.isEmpty
                  ? const Center(
                      child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text('Looking for devices…\nOpen LanTalk on your other device and connect to the same WiFi/hotspot.\n\nNot showing up? Tap the QR icon on one device and scan it from the other, or use "Connect by IP".', textAlign: TextAlign.center),
                    ))
                  : ListView(
                      children: [
                        for (final p in peers)
                          ListTile(
                            leading: Stack(children: [
                              CircleAvatar(child: Icon(platformIcon(p.platform))),
                              Positioned(
                                right: 0, bottom: 0,
                                child: CircleAvatar(radius: 6, backgroundColor: p.online ? Colors.green : Colors.grey),
                              ),
                            ]),
                            title: Text(p.name),
                            subtitle: Text(p.online ? 'Connected • ${platformLabel(p.platform)}' : 'Offline • ${platformLabel(p.platform)}'),
                            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ChatPage(svc, p))),
                          ),
                      ],
                    ),
            ),
          ]),
        );
      },
    );
  }

  void _showQr(BuildContext context) {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Scan to connect'),
        content: SizedBox(
          width: 260,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              color: Colors.white,
              padding: const EdgeInsets.all(8),
              child: QrImageView(data: svc.pairPayload, size: 240),
            ),
            const SizedBox(height: 8),
            Text('Or type this IP on the other device:\n${svc.localIps.isEmpty ? "no network" : svc.localIps.join("\n")}  (port ${svc.port})',
                textAlign: TextAlign.center),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
      ),
    );
  }

  Future<void> _scan(BuildContext context) async {
    final code = await Navigator.push<String>(context, MaterialPageRoute(builder: (_) => const ScanPage()));
    if (code == null || !context.mounted) return;
    final msg = ScaffoldMessenger.of(context);
    msg.showSnackBar(const SnackBar(content: Text('Connecting…')));
    final err = await svc.connectFromQr(code);
    msg.hideCurrentSnackBar();
    msg.showSnackBar(SnackBar(content: Text(err ?? 'Connected!')));
  }

  void _connectIp(BuildContext context) {
    final ip = TextEditingController();
    showDialog(
      context: context,
      builder: (dctx) => AlertDialog(
        title: const Text('Connect by IP'),
        content: TextField(
          controller: ip,
          autofocus: true,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(labelText: 'Other device IP (e.g. 192.168.43.1)', hintText: 'optional :port'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dctx), child: const Text('Cancel')),
          TextButton(
            onPressed: () async {
              final parts = ip.text.trim().split(':');
              final port = parts.length > 1 ? int.tryParse(parts[1]) ?? httpPort : httpPort;
              final msg = ScaffoldMessenger.of(context);
              Navigator.pop(dctx);
              msg.showSnackBar(const SnackBar(content: Text('Connecting…')));
              final err = await svc.connectTo([parts[0]], port);
              msg.hideCurrentSnackBar();
              msg.showSnackBar(SnackBar(content: Text(err ?? 'Connected!')));
            },
            child: const Text('Connect'),
          ),
        ],
      ),
    );
  }

  void _settings(BuildContext context) {
    final name = TextEditingController(text: svc.myName);
    final pin = TextEditingController(text: svc.pin);
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Settings'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, decoration: const InputDecoration(labelText: 'Device name')),
          TextField(controller: pin, decoration: const InputDecoration(labelText: 'PIN (same on all devices, optional)')),
          const SizedBox(height: 12),
          SelectableText('Stored at:\n${svc.storagePath}', style: const TextStyle(fontSize: 11)),
        ]),
        actions: [
          TextButton(
            onPressed: () {
              svc.setName(name.text);
              svc.setPin(pin.text);
              Navigator.pop(context);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }
}

class ChatPage extends StatefulWidget {
  final LanService svc;
  final Peer peer;
  const ChatPage(this.svc, this.peer, {super.key});
  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final ctrl = TextEditingController();

  LanService get svc => widget.svc;
  Peer get peer => widget.peer;

  void _sendText() {
    final t = ctrl.text.trim();
    if (t.isEmpty) return;
    ctrl.clear();
    svc.sendText(peer, t);
  }

  Future<void> _attach() async {
    final r = await FilePicker.platform.pickFiles(allowMultiple: true);
    if (r == null) return;
    for (final f in r.files) {
      if (f.path != null) await svc.sendFile(peer, f.path!);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: svc,
      builder: (context, _) {
        final msgs = (svc.chats[peer.id] ?? []).reversed.toList();
        return Scaffold(
          appBar: AppBar(
            title: Row(children: [
              Icon(platformIcon(peer.platform)),
              const SizedBox(width: 8),
              Expanded(child: Text(peer.name, overflow: TextOverflow.ellipsis)),
            ]),
            bottom: PreferredSize(
              preferredSize: const Size.fromHeight(22),
              child: Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(peer.online ? 'Connected' : 'Offline – messages will sync when connected',
                    style: TextStyle(fontSize: 12, color: peer.online ? Colors.green : Colors.orange)),
              ),
            ),
          ),
          body: Column(children: [
            Expanded(
              child: ListView.builder(
                reverse: true,
                padding: const EdgeInsets.all(8),
                itemCount: msgs.length,
                itemBuilder: (_, i) => _bubble(msgs[i]),
              ),
            ),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Row(children: [
                  IconButton(icon: const Icon(Icons.attach_file), onPressed: _attach),
                  Expanded(
                    child: TextField(
                      controller: ctrl,
                      minLines: 1,
                      maxLines: 5,
                      onSubmitted: (_) => _sendText(),
                      decoration: const InputDecoration(hintText: 'Message', border: OutlineInputBorder()),
                    ),
                  ),
                  IconButton(icon: const Icon(Icons.send), onPressed: _sendText),
                ]),
              ),
            ),
          ]),
        );
      },
    );
  }

  Widget _bubble(Msg m) {
    final mine = m.from == svc.myId;
    final cs = Theme.of(context).colorScheme;
    final t = DateTime.fromMillisecondsSinceEpoch(m.ts);
    final time = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    Widget content;
    if (m.fileName != null) {
      final ok = svc.hasFile(m);
      final isImg = RegExp(r'\.(png|jpe?g|gif|webp|bmp)$', caseSensitive: false).hasMatch(m.fileName!);
      content = InkWell(
        onTap: ok ? () => OpenFilex.open(svc.mediaPath(m)) : null,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (ok && isImg) Image.file(File(svc.mediaPath(m)), width: 220, errorBuilder: (_, __, ___) => const Icon(Icons.broken_image)),
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(ok ? Icons.insert_drive_file : Icons.downloading, size: 18),
            const SizedBox(width: 6),
            Flexible(child: Text('${m.fileName}${ok ? '' : '  (receiving…)'}')),
          ]),
        ]),
      );
    } else {
      content = SelectableText(m.text ?? '');
    }
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 420),
        margin: const EdgeInsets.symmetric(vertical: 3),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: mine ? cs.primaryContainer : cs.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
          Align(alignment: Alignment.centerLeft, child: content),
          Text(time, style: const TextStyle(fontSize: 10, color: Colors.black54)),
        ]),
      ),
    );
  }
}

class ScanPage extends StatefulWidget {
  const ScanPage({super.key});
  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> {
  bool _done = false;
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Scan LanTalk QR')),
      body: MobileScanner(
        onDetect: (cap) {
          if (_done) return;
          final v = cap.barcodes.map((b) => b.rawValue).whereType<String>().firstOrNull;
          if (v == null) return;
          _done = true;
          Navigator.pop(context, v);
        },
      ),
    );
  }
}
