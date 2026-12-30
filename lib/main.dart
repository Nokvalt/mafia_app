import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'game.dart';

void main() => runApp(MaterialApp(
    title: 'Nuit Mafia',
    theme: ThemeData(colorSchemeSeed: const Color(0xFF5B3A8E), brightness: Brightness.dark),
    home: const Host()));

class Host extends StatefulWidget {
  const Host({super.key});
  @override
  State<Host> createState() => _HostState();
}

class _HostState extends State<Host> {
  final game = Game();
  List<String> ips = [];
  int ip = 0;
  String? error;
  WebViewController? web;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      WakelockPlus.enable();
      await game.start(await rootBundle.loadString('assets/index.html'));
      await _findIps();
    } catch (e) {
      setState(() => error = 'Impossible de démarrer : $e. Fermez puis rouvrez l’application.');
    }
  }

  Future<void> _findIps() async {
    final found = <String>[];
    for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
      if (i.name.startsWith('rmnet') || i.name.startsWith('pdp_ip') || i.name.startsWith('tun')) continue;
      found.addAll(i.addresses.map((a) => a.address));
    }
    setState(() {
      ips = found;
      ip = 0;
    });
  }

  void _play() {
    web ??= WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..loadRequest(Uri.parse('http://127.0.0.1:8080'));
    Navigator.push(context, MaterialPageRoute(builder: (_) => Scaffold(
        appBar: AppBar(title: const Text('Ma carte')),
        body: SafeArea(child: WebViewWidget(controller: web!)))));
  }

  Future<void> _confirmReset() async {
    if (game.phase == 'night' || game.phase == 'reveal' || game.phase == 'day') {
      final ok = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(title: const Text('Abandonner la partie en cours ?'), actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuler')),
                TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Nouvelle partie')),
              ]));
      if (ok != true) return;
    }
    game.reset();
  }

  Future<void> _confirmKick(Player p) async {
    final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(title: Text('Exclure ${p.name} ?'), actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuler')),
              TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Exclure')),
            ]));
    if (ok == true) game.kick(p.id);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Nuit Mafia : hôte')),
        body: ListenableBuilder(
          listenable: game,
          builder: (_, __) {
            final url = ips.isEmpty ? null : 'http://${ips[ip % ips.length]}:8080';
            return ListView(padding: EdgeInsets.fromLTRB(20, 20, 20, 48 + MediaQuery.of(context).viewPadding.bottom), children: [
              if (error != null) Text(error!),
              if (url == null) const Text('Aucun réseau. Activez le Wi-Fi ou le partage de connexion, puis actualisez.'),
              if (url != null) ...[
                Center(child: QrImageView(data: url, size: 220, backgroundColor: Colors.white)),
                Center(child: SelectableText(url)),
              ],
              TextButton(onPressed: _findIps, child: const Text('Actualiser l’adresse')),
              if (ips.length > 1) TextButton(onPressed: () => setState(() => ip++), child: const Text('Essayer une autre adresse')),
              FilledButton(onPressed: _play, child: const Text('Jouer sur ce téléphone')),
              const SizedBox(height: 16),
              Text('${game.players.length} joueur(s). ${game.news}'),
              for (final p in [...game.alive, ...game.players.values.where((p) => !p.alive)])
                Opacity(
                  opacity: p.alive ? 1 : 0.4,
                  child: ListTile(
                    leading: CircleAvatar(radius: 10, backgroundColor: Color(p.alive ? p.color : 0xFF888888)),
                    title: Text(p.name),
                    subtitle: !p.alive ? const Text('éliminé') : p.socket == null ? const Text('déconnecté') : null,
                    trailing: IconButton(icon: const Icon(Icons.close), tooltip: 'Exclure', onPressed: () => _confirmKick(p)),
                  ),
                ),
              if (game.phase == 'lobby')
                Wrap(spacing: 8, children: [
                  for (final r in specials.entries)
                    FilterChip(label: Text(r.value), selected: game.enabled.contains(r.key), onSelected: (_) => game.toggle(r.key)),
                ]),
              if (game.phase == 'reveal') FilledButton(onPressed: game.force, child: const Text('Passer au jour')),
              if (game.phase == 'lobby')
                FilledButton(onPressed: game.players.length >= 4 ? game.deal : null, child: const Text('Distribuer les rôles (4 joueurs minimum)')),
              if (game.phase == 'night' || game.phase == 'day')
                OutlinedButton(onPressed: game.force, child: const Text('Forcer la suite')),
              OutlinedButton(onPressed: _confirmReset, child: const Text('Nouvelle partie')),
            ]);
          },
        ),
      );
}
