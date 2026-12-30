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
    if (game.phase == 'night' || game.phase == 'day') {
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

  Widget _roleChoice(Player p) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (p.socket == null) const Text('déconnecté'),
        DropdownButton<String?>(
          value: p.wanted,
          isExpanded: true,
          items: [
            const DropdownMenuItem(value: null, child: Text('Rôle aléatoire')),
            for (final r in roles.entries) DropdownMenuItem(value: r.key, child: Text(r.value)),
          ],
          onChanged: (role) => game.assign(p.id, role),
        ),
      ]);

  List<Widget> _roleSettings() => [
        const SizedBox(height: 16),
        Text('Composition de la partie', style: Theme.of(context).textTheme.titleMedium),
        for (final e in game.counts.entries)
          Row(children: [
            Expanded(child: Text(roles[e.key]!)),
            IconButton(
                icon: const Icon(Icons.remove),
                tooltip: 'Retirer : ${roles[e.key]}',
                onPressed: e.value > 0 ? () => game.setCount(e.key, e.value - 1) : null),
            SizedBox(width: 32, child: Text('${e.value}', textAlign: TextAlign.center)),
            IconButton(
                icon: const Icon(Icons.add),
                tooltip: 'Ajouter : ${roles[e.key]}',
                onPressed: () => game.setCount(e.key, e.value + 1)),
          ]),
        Text('Civils (places restantes) : ${game.civils}'),
        if (game.players.isNotEmpty && game.surplus > 0)
          Text('${game.surplus} rôle(s) en trop : ils seront écartés au sort (Parrain et choix manuels prioritaires).'),
        if (game.players.isNotEmpty && !game.canDeal)
          const Text('Il faut au moins un Parrain, un Mafioso ou un Tueur en série.'),
        SwitchListTile(
            title: const Text('Votes anonymes'),
            subtitle: Text(game.anonymousVote ? 'Personne ne voit qui vote contre qui.' : 'Le nom des votants est visible.'),
            value: game.anonymousVote,
            onChanged: game.setAnonymousVote),
        FilledButton(onPressed: game.canDeal ? game.deal : null, child: const Text('Distribuer les rôles')),
      ];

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
                    subtitle: game.phase == 'lobby'
                        ? _roleChoice(p)
                        : !p.alive ? const Text('éliminé') : p.socket == null ? const Text('déconnecté') : null,
                    trailing: IconButton(icon: const Icon(Icons.close), tooltip: 'Exclure', onPressed: () => _confirmKick(p)),
                  ),
                ),
              if (game.phase == 'lobby') ..._roleSettings(),
              if (game.phase == 'night' || game.phase == 'day')
                OutlinedButton(onPressed: game.force, child: const Text('Forcer la suite')),
              OutlinedButton(onPressed: _confirmReset, child: const Text('Nouvelle partie')),
            ]);
          },
        ),
      );
}
