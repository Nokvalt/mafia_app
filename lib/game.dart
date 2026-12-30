import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';

class Player {
  Player(this.id, this.name);
  final String id, name;
  WebSocket? socket;
  String role = 'civil';
  bool alive = true;
  String? choice;
}

class Game extends ChangeNotifier {
  final players = <String, Player>{};
  String phase = 'lobby'; // lobby, night, day, end
  String news = '';
  HttpServer? _server;

  Iterable<Player> get alive => players.values.where((p) => p.alive);

  Future<void> start(String page) async {
    _server = await HttpServer.bind(InternetAddress.anyIPv4, 8080);
    _server!.listen((req) async {
      if (req.uri.path == '/ws' && WebSocketTransformer.isUpgradeRequest(req)) {
        _connect(await WebSocketTransformer.upgrade(req));
      } else {
        req.response.headers.contentType = ContentType.html;
        req.response.write(page);
        await req.response.close();
      }
    });
  }

  void _connect(WebSocket ws) {
    ws.pingInterval = const Duration(seconds: 5);
    Player? me;
    ws.listen((raw) {
      try {
        final m = jsonDecode(raw as String) as Map<String, dynamic>;
        if (m['type'] == 'join') {
          final id = m['id'] as String;
          var name = (m['name'] as String).trim();
          if (name.length > 16) name = name.substring(0, 16);
          if (!players.containsKey(id)) {
            if (phase != 'lobby') return ws.add(jsonEncode({'error': 'Partie déjà commencée.'}));
            if (name.isEmpty) return;
            players[id] = Player(id, name);
          }
          me = players[id]!..socket = ws;
        } else if (m['type'] == 'choose' && me != null) {
          _choose(me!, m['target'] as String);
        }
        _send();
      } catch (e) {
        debugPrint('Message ignoré : $e');
      }
    }, onDone: () {
      if (me?.socket == ws) me!.socket = null;
      _send();
    });
  }

  void deal() {
    if (players.length < 4) return;
    final list = players.values.toList()..shuffle(Random.secure());
    final mafia = max(1, list.length ~/ 4);
    for (var i = 0; i < list.length; i++) {
      list[i]
        ..role = i < mafia ? 'mafia' : (i == mafia ? 'medecin' : 'civil')
        ..alive = true
        ..choice = null;
    }
    phase = 'night';
    news = 'La nuit tombe.';
    _send();
  }

  bool _acts(Player p) => p.alive && (phase == 'day' || (phase == 'night' && p.role != 'civil'));

  void _choose(Player p, String target) {
    final t = players[target];
    if (!_acts(p) || t == null || !t.alive) return;
    if (phase == 'day' && t == p) return;
    if (phase == 'night' && p.role == 'mafia' && t.role == 'mafia') return;
    p.choice = target;
    if (alive.where(_acts).every((x) => x.choice != null)) _resolve();
  }

  // Appelé aussi par le bouton « Forcer la suite » de l'hôte.
  void force() {
    if (phase == 'night' || phase == 'day') _resolve();
    _send();
  }

  String? _top(Iterable<Player> voters, {required bool randomTie}) {
    final count = <String, int>{};
    for (final v in voters) {
      if (v.choice != null) count[v.choice!] = (count[v.choice!] ?? 0) + 1;
    }
    if (count.isEmpty) return null;
    final best = count.values.reduce(max);
    final ids = count.keys.where((k) => count[k] == best).toList();
    if (ids.length > 1 && !randomTie) return null;
    return ids[Random.secure().nextInt(ids.length)];
  }

  void _resolve() {
    if (phase == 'night') {
      final victim = _top(alive.where((p) => p.role == 'mafia'), randomTie: true);
      final saved = alive.where((p) => p.role == 'medecin').map((p) => p.choice).firstOrNull;
      if (victim != null && victim != saved) {
        players[victim]!.alive = false;
        news = '${players[victim]!.name} a été éliminé cette nuit.';
      } else {
        news = 'Personne n’est mort cette nuit.';
      }
      phase = 'day';
    } else {
      final out = _top(alive, randomTie: false);
      if (out != null) {
        players[out]!.alive = false;
        news = 'Le village a éliminé ${players[out]!.name}.';
      } else {
        news = 'Égalité : personne n’est éliminé.';
      }
      phase = 'night';
    }
    for (final p in players.values) {
      p.choice = null;
    }
    final m = alive.where((p) => p.role == 'mafia').length;
    if (m == 0) {
      phase = 'end';
      news += ' Les civils gagnent !';
    } else if (m >= alive.length - m) {
      phase = 'end';
      news += ' La mafia gagne !';
    }
  }

  void reset() {
    players.removeWhere((_, p) => p.socket == null);
    for (final p in players.values) {
      p
        ..alive = true
        ..role = 'civil'
        ..choice = null;
    }
    phase = 'lobby';
    news = '';
    _send();
  }

  // Chaque joueur ne reçoit que ce qu'il a le droit de voir.
  void _send() {
    for (final me in players.values) {
      me.socket?.add(jsonEncode({
        'phase': phase,
        'news': news,
        'me': {'id': me.id, 'role': me.role, 'alive': me.alive, 'choice': me.choice, 'acts': _acts(me)},
        'players': [
          for (final p in players.values)
            {
              'id': p.id,
              'name': p.name,
              'alive': p.alive,
              'role': phase == 'end' || (me.role == 'mafia' && p.role == 'mafia' && phase != 'lobby') ? p.role : null,
            }
        ],
      }));
    }
    notifyListeners();
  }
}
