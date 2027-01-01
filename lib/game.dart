import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';

const palette = [0xFFFF8A80, 0xFF82B1FF, 0xFFB9F6CA, 0xFFFFE57F, 0xFFEA80FC, 0xFFFFAB40, 0xFF84FFFF, 0xFFF48FB1,
  0xFFCCFF90, 0xFFB388FF, 0xFFA7FFEB, 0xFFD7CCC8, 0xFFFF6E40, 0xFF8C9EFF, 0xFFF4FF81, 0xFFCFD8DC];

const mafiaRoles = {'parrain', 'mafioso', 'faussaire', 'nettoyeur', 'libraire', 'chanteur'};
const villageRoles = {'civil', 'medecin', 'sherif', 'adjoint', 'bagarreur', 'enqueteur', 'commere', 'grandmere',
  'martyr', 'dormeur', 'receptionniste'};

bool isMafia(String role) => mafiaRoles.contains(role);
bool isKiller(String role) => isMafia(role) || role == 'tueur';
// Vus comme tueurs par l'Enquêteur : seulement les rôles qui tuent eux-mêmes, pas toute la mafia.
const seenAsKiller = {'parrain', 'mafioso', 'sherif', 'tueur'};

class Player {
  Player(this.id, this.name);
  final String id, name;
  WebSocket? socket;
  String role = 'civil';
  String? wanted; // rôle imposé par l'hôte, null = aléatoire
  bool alive = true;
  String? choice;
  String info = ''; // message privé
  String? mark; // cible du bourreau
  int charges = 0; // tir du sergent, gilets ou silence du libraire
  bool bruised = false, exeWon = false;
  int color = palette.first;
}

// La clé 'sherif' est le rôle affiché « Sergent ».
const roles = {'parrain': 'Parrain', 'mafioso': 'Mafioso', 'faussaire': 'Faussaire', 'nettoyeur': 'Nettoyeur',
  'libraire': 'Libraire', 'chanteur': 'Maître chanteur', 'medecin': 'Médecin', 'sherif': 'Sergent',
  'adjoint': 'Adjoint', 'bagarreur': 'Bagarreur', 'enqueteur': 'Enquêteur', 'commere': 'Commère',
  'grandmere': 'Grand-Mère', 'martyr': 'Martyr', 'dormeur': 'Dormeur nerveux', 'receptionniste': 'Réceptionniste',
  'tueur': 'Tueur en série', 'survivant': 'Survivant', 'bourreau': 'Bourreau', 'fou': 'Fou',
  'manipulateur': 'Manipulateur', 'civil': 'Civil'};

// Rôles présents une fois dans la composition proposée au départ.
const defaultRoles = {'parrain', 'medecin', 'sherif', 'adjoint', 'bagarreur', 'enqueteur', 'tueur', 'survivant', 'bourreau'};

class Game extends ChangeNotifier {
  final players = <String, Player>{};
  String phase = 'lobby'; // lobby, night, day, martyr, end
  final _rng = Random.secure();
  bool hush = false; // silence général imposé par le Libraire
  final silenced = <String>{}; // cibles du Maître chanteur
  String martyr = ''; // Martyr condamné qui choisit qui emporter
  String news = '';
  HttpServer? _server;
  final prison = <String, String>{}; // adjoint -> prisonnier
  final banned = <String, WebSocket?>{};
  int dawn = 0; // numéro de l’aube, pour l’animation
  List<Map<String, String>> deaths = [];
  int verdict = 0; // numéro de la condamnation, pour l’animation
  String condemned = '', condemnedRole = '', sentence = '';
  bool anonymousVote = true;

  void setAnonymousVote(bool value) {
    anonymousVote = value;
    notifyListeners();
  }

  void kick(String id) {
    final p = players.remove(id);
    if (p == null) return;
    banned[id] = p.socket;
    p.socket?.add(jsonEncode({'kicked': true}));
    prison.removeWhere((adjoint, prisoner) => adjoint == id || prisoner == id);
    silenced.remove(id);
    for (final x in players.values) {
      if (x.choice == id) x.choice = null;
    }
    // Pendant la dernière volonté du Martyr, la partie ne reprend que s'il est exclu lui-même.
    if (running && (phase != 'martyr' || id == martyr)) {
      if (phase == 'martyr') _nightfall();
      _promote();
      _checkEnd();
      final actors = players.values.where(_acts);
      if (running && actors.isNotEmpty && actors.every((x) => x.choice != null)) _resolve();
    }
    _send();
  }

  // Les places non pourvues deviennent des Civils.
  final counts = {for (final r in roles.keys) if (r != 'civil') r: defaultRoles.contains(r) ? 1 : 0};

  void setCount(String role, int count) {
    counts[role] = max(0, count);
    notifyListeners();
  }

  void assign(String id, String? role) {
    players[id]?.wanted = role;
    notifyListeners();
  }

  // Rôles configurés restant à tirer, une fois les choix de l'hôte décomptés.
  Map<String, int> _remaining() {
    final left = Map.of(counts);
    for (final p in players.values) {
      final n = left[p.wanted] ?? 0;
      if (n > 0) left[p.wanted!] = n - 1;
    }
    return left;
  }

  int get _randomPlayers => players.values.where((p) => p.wanted == null).length;
  int get _randomRoles => _remaining().values.fold(0, (a, b) => a + b);
  bool get _imposedKiller => players.values.any((p) => isKiller(p.wanted ?? 'civil'));

  int get surplus => max(0, _randomRoles - _randomPlayers);
  int get civils => players.values.where((p) => p.wanted == 'civil').length + max(0, _randomPlayers - _randomRoles);
  bool get canDeal =>
      players.isNotEmpty &&
      (_imposedKiller || (_randomPlayers > 0 && _remaining().entries.any((e) => e.value > 0 && isKiller(e.key))));

  bool isJailed(String id) => prison.containsValue(id);

  Iterable<Player> get alive => players.values.where((p) => p.alive);

  bool get running => phase == 'night' || phase == 'day' || phase == 'martyr';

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
          if (banned.containsKey(id)) {
            banned[id] = ws;
            return ws.add(jsonEncode({'kicked': true}));
          }
          if (phase == 'lobby' && name.isNotEmpty) {
            final old = players[id];
            if (old != null && old.name != name) {
              players[id] = Player(id, name)
                ..color = old.color
                ..wanted = old.wanted;
            }
          }
          if (!players.containsKey(id)) {
            if (phase != 'lobby') return ws.add(jsonEncode({'error': 'Partie déjà commencée.'}));
            if (name.isEmpty) return;
            final used = players.values.map((p) => p.color).toSet();
            players[id] = Player(id, name)
              ..color = palette.firstWhere((c) => !used.contains(c), orElse: () => palette[players.length % palette.length]);
          }
          me = players[id]!..socket = ws;
        } else if (m['type'] == 'choose' && me != null && players[me!.id] == me) {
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
    if (!canDeal) return;
    final rng = Random.secure();
    final list = players.values.toList();
    final free = list.where((p) => p.wanted == null).toList()..shuffle(rng);
    final left = _remaining();
    final pool = [
      for (final e in left.entries)
        if (e.key != 'parrain') ...List.filled(e.value, e.key)
    ]..shuffle(rng);
    // Sans Parrain ni tueur imposé, le tirage garantit au moins un tueur.
    if (left['parrain'] == 0 && !_imposedKiller) {
      final k = pool.indexWhere(isKiller);
      if (k > 0) pool.insert(0, pool.removeAt(k));
    }
    // Les Parrains passent avant le tirage au sort des autres rôles.
    final deck = [...List.filled(left['parrain']!, 'parrain'), ...pool];
    _clear();
    for (var i = 0; i < free.length; i++) {
      free[i].role = i < deck.length ? deck[i] : 'civil';
    }
    for (final p in list) {
      p.role = p.wanted ?? p.role;
      p.charges = p.role == 'sherif' || p.role == 'libraire' ? 1 : (p.role == 'survivant' ? 2 : 0);
    }
    _promote();
    for (final p in list) {
      p.info = '';
    }
    for (final p in list.where((p) => p.role == 'bourreau')) {
      final others = list.where((x) => x != p).toList();
      if (others.isEmpty) continue;
      final t = others[rng.nextInt(others.length)];
      p.mark = t.id;
      p.info = 'Votre cible : ${t.name}. Faites-la condamner de jour.';
    }
    final mafia = [for (final p in list) if (isMafia(p.role)) p.name].join(', ');
    for (final p in list.where((p) => p.role == 'manipulateur')) {
      p.info = mafia.isEmpty ? 'Personne n’est dans la mafia.' : 'Membres de la mafia : $mafia.';
    }
    phase = 'night';
    news = 'La nuit tombe.';
    _send();
  }

  void _clear() {
    prison.clear();
    silenced.clear();
    hush = false;
    martyr = '';
    deaths = [];
    for (final p in players.values) {
      p
        ..role = 'civil'
        ..alive = true
        ..choice = null
        ..info = ''
        ..mark = null
        ..charges = 0
        ..bruised = false
        ..exeWon = false;
    }
  }

  bool _acts(Player p) {
    if (phase == 'martyr') return p.id == martyr;
    if (!p.alive) return false;
    if (phase == 'day') return true;
    if (phase != 'night' || isJailed(p.id)) return false;
    if (const ['sherif', 'survivant', 'libraire'].contains(p.role)) return p.charges > 0;
    return const ['parrain', 'medecin', 'adjoint', 'enqueteur', 'tueur', 'commere', 'faussaire', 'nettoyeur', 'chanteur']
        .contains(p.role);
  }

  List<String> _targets(Player p) {
    if (!_acts(p) || (phase == 'night' && p.role == 'libraire')) return [];
    return [
      for (final t in alive)
        if (phase != 'night'
            ? t != p
            : p.role == 'survivant'
                ? t == p
                : p.role == 'parrain'
                    ? !isMafia(t.role)
                    : t != p)
          t.id
    ];
  }

  void _choose(Player p, String target) {
    if (!_acts(p)) return;
    final special = target == 'pass' ||
        (phase == 'night' &&
            ((target == 'free' && p.role == 'adjoint') || (target == 'silence' && p.role == 'libraire')));
    if (!special && !_targets(p).contains(target)) return;
    p.choice = target;
    if (players.values.where(_acts).every((x) => x.choice != null)) _resolve();
  }

  // Appelé aussi par les boutons de l'hôte.
  void force() {
    if (running) {
      _resolve();
    }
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

  // Sans Parrain, un Mafioso prend sa place ; à défaut, un autre mafieux qui perd alors son pouvoir.
  void _promote() {
    final mafia = alive.where((p) => isMafia(p.role)).toList();
    if (mafia.any((p) => p.role == 'parrain')) return;
    var heirs = mafia.where((p) => p.role == 'mafioso').toList();
    if (heirs.isEmpty) heirs = mafia;
    if (heirs.isEmpty) return;
    heirs[_rng.nextInt(heirs.length)]
      ..role = 'parrain'
      ..choice = null
      ..charges = 0
      ..info = 'Vous êtes le nouveau {parrain}.';
  }

  void _resolve() {
    if (phase == 'night') {
      _night();
    } else if (phase == 'day') {
      _vote();
    } else {
      final target = players[players[martyr]?.choice];
      if (target != null && target.alive) {
        _condemn(target, 's’en est allé, dévoré par le remords');
        news += '\n$sentence';
      }
      _nightfall();
    }
    for (final p in players.values) {
      p.choice = null;
    }
    // La fin de partie attend la dernière volonté du Martyr.
    if (phase == 'martyr') return;
    // La prison s'ouvre si l'adjoint ou le prisonnier meurt.
    prison.removeWhere((adjoint, prisoner) => !(players[adjoint]?.alive ?? false) || !(players[prisoner]?.alive ?? false));
    _promote();
    _checkEnd();
  }

  void _vote() {
    hush = false;
    silenced.clear();
    // « Ne rien faire » ('pass') est un choix comme un autre : à égalité ou en tête, personne n'est condamné.
    final top = _top(alive, randomTie: false);
    final out = players[top];
    if (out == null) {
      news = top == 'pass' ? 'Le village a choisi de ne condamner personne.' : 'Égalité : personne n’est éliminé.';
      return _nightfall();
    }
    _condemn(out, 'a été condamné à mort par le village');
    news = sentence;
    if (!anonymousVote) {
      news += '\nVotes contre : ${alive.where((p) => p.choice == top).map((p) => p.name).join(', ')}.';
    }
    if (out.role == 'martyr' && alive.isNotEmpty) {
      martyr = out.id;
      phase = 'martyr';
    } else {
      _nightfall();
    }
  }

  void _condemn(Player out, String fate) {
    for (final p in alive.where((p) => p.role == 'bourreau' && p.mark == out.id)) {
      p.exeWon = true;
    }
    if (out.role == 'fou') out.exeWon = true;
    out.alive = false;
    condemned = out.name;
    condemnedRole = out.role;
    sentence = '${out.name} $fate.';
    verdict++;
  }

  void _nightfall() {
    martyr = '';
    phase = 'night';
    for (final p in players.values) {
      p.bruised = false;
    }
  }

  void _night() {
    // 1. La prison agit en premier. Un Adjoint enfermé cette nuit n'agit plus,
    // sinon deux Adjoints pourraient s'emprisonner mutuellement pour toujours.
    for (final d in alive.where((p) => p.role == 'adjoint').toList()..shuffle(Random.secure())) {
      if (isJailed(d.id)) continue;
      if (d.choice == 'free') {
        prison.remove(d.id);
      } else if (players.containsKey(d.choice)) {
        prison[d.id] = d.choice!;
      }
    }
    hush = false;
    silenced.clear();
    for (final p in alive) {
      // Les renseignements de la nuit précédente sont périmés.
      if (const ['enqueteur', 'commere', 'receptionniste'].contains(p.role)) p.info = '';
      if (p.role == 'libraire' && p.choice == 'silence' && !isJailed(p.id)) {
        p.charges = 0;
        hush = true;
      }
    }
    final actors = alive.where((p) => !isJailed(p.id) && players.containsKey(p.choice)).toList();
    final visits = <String, Set<Player>>{}; // cible -> visiteurs
    final attackers = <String, List<Player>>{}; // cible -> ceux venus la tuer
    final kills = <String, Set<String>>{}; // cible -> causes
    final saved = <String>{}, framed = <String>{}, cleaned = <String>{};
    void attack(Player killer, String target, String cause) {
      (attackers[target] ??= []).add(killer);
      (kills[target] ??= {}).add(cause);
    }

    for (final p in actors) {
      final t = p.choice!;
      switch (p.role) {
        case 'parrain':
          continue; // il donne l'ordre, traité ensuite
        case 'survivant':
          p.charges--;
          saved.add(p.id);
          continue; // le gilet n'est pas une visite
        case 'sherif':
          p.charges = 0;
          attack(p, t, 'abattu de sang-froid');
        case 'tueur':
          if (!isJailed(t)) attack(p, t, 'le corps lacéré de coups de couteau');
        case 'medecin':
          saved.add(t);
        case 'faussaire':
          framed.add(t);
        case 'nettoyeur':
          cleaned.add(t);
        case 'chanteur':
          silenced.add(t);
      }
      if (t != p.id) (visits[t] ??= {}).add(p);
    }
    // Les Parrains libres votent la cible, au sort en cas d'égalité.
    final bosses = actors.where((p) => p.role == 'parrain').toList();
    final target = _top(bosses, randomTie: true);
    if (target != null) {
      // Un seul exécutant : un Mafioso libre, ou le Parrain s'il n'y a aucun Mafioso en vie.
      final mafiosos = alive.where((p) => p.role == 'mafioso').toList();
      final senders = mafiosos.isEmpty
          ? bosses.where((p) => p.choice == target).toList()
          : mafiosos.where((p) => !isJailed(p.id)).toList();
      if (senders.isNotEmpty) {
        final hitman = senders[_rng.nextInt(senders.length)];
        (visits[target] ??= {}).add(hitman);
        if (!isJailed(target)) attack(hitman, target, 'une balle dans la tête');
      }
    }

    // Grand-Mère et Dormeur nerveux : pouvoirs passifs, bloqués par la prison.
    for (final p in alive.where((p) => !isJailed(p.id))) {
      if (p.role == 'grandmere') {
        for (final v in visits[p.id] ?? <Player>{}) {
          (kills[v.id] ??= {}).add('mort, le corps sans vie');
        }
      } else if (p.role == 'dormeur' && attackers.containsKey(p.id)) {
        const blast = 'le corps explosé et calciné';
        final camps = <String, List<Player>>{};
        for (final k in attackers[p.id]!) {
          (camps[isMafia(k.role) ? 'mafia' : k.role] ??= []).add(k);
        }
        // Un seul assaillant de chaque camp saute avec le Dormeur.
        for (final camp in camps.values) {
          (kills[camp[_rng.nextInt(camp.length)].id] ??= {}).add(blast);
        }
        kills[p.id] = {blast};
      }
    }

    for (final p in actors) {
      final t = players[p.choice]!;
      if (p.role == 'enqueteur') {
        final killer = framed.contains(t.id) || seenAsKiller.contains(t.role);
        p.info = '${t.name} ${killer ? 'a' : 'n’a pas'} un rôle de tueur.';
      } else if (p.role == 'commere') {
        final seen = <Player>{
          ...?visits[t.id]?.where((v) => v != p),
          for (final e in visits.entries)
            if (e.value.contains(t)) players[e.key]!,
        };
        // Mélangés pour ne pas révéler le sens des visites.
        final names = [for (final x in seen) x.name]..shuffle(_rng);
        p.info = names.isEmpty
            ? 'Aucune visite autour de ${t.name} cette nuit.'
            : 'Autour de ${t.name} cette nuit : ${names.join(', ')}.';
      }
    }
    // La Réceptionniste n'est pas bloquée par la prison.
    for (final p in alive.where((p) => p.role == 'receptionniste')) {
      final seen = [
        for (final v in visits[p.id] ?? <Player>{}) '${v.name} ({${framed.contains(v.id) ? 'mafioso' : v.role}})'
      ];
      p.info = seen.isEmpty
          ? 'Personne ne vous a rendu visite cette nuit.'
          : 'Vos visiteurs cette nuit : ${seen.join(', ')}.';
    }
    for (final b in alive.where((p) => p.role == 'bagarreur' && !isJailed(p.id))) {
      for (final v in visits[b.id] ?? <Player>{}) {
        v.bruised = true;
      }
    }
    deaths = [];
    kills.forEach((id, causes) {
      final p = players[id]!;
      // La Grand-Mère ne meurt que condamnée par le village.
      if (saved.contains(id) || p.role == 'grandmere') return;
      p.alive = false;
      deaths.add({'name': p.name, 'cause': causes.join(' et '), 'role': cleaned.contains(id) ? 'indetermine' : p.role});
    });
    dawn++;
    news = deaths.isEmpty
        ? 'Personne n’est mort cette nuit.'
        : deaths.map((d) => 'Le joueur ${d['name']} a été retrouvé ${d['cause']}.').join('\n');
    phase = 'day';
  }

  void _checkEnd() {
    // Le Fou ne compte dans aucun camp.
    final left = alive.where((p) => p.role != 'fou').toList();
    final m = left.where((p) => isMafia(p.role)).length;
    final serial = left.any((p) => p.role == 'tueur');
    String? camp;
    if (left.isEmpty) {
      camp = 'aucun';
    } else if (serial) {
      if (left.length <= 2) camp = 'tueur';
    } else if (m == 0) {
      camp = 'village';
    } else if (m >= left.length - m) {
      camp = 'mafia';
    }
    if (camp == null) return;
    // Le Manipulateur en vie prend la victoire à la place de la mafia.
    if (camp == 'mafia' && alive.any((p) => p.role == 'manipulateur')) camp = 'manipulateur';
    final winners = players.values.where((p) =>
        (camp == 'village' && villageRoles.contains(p.role)) ||
        (camp == 'mafia' && isMafia(p.role)) ||
        (camp == 'tueur' && p.role == 'tueur' && p.alive) ||
        (camp == 'manipulateur' && p.role == 'manipulateur' && p.alive) ||
        (p.role == 'survivant' && p.alive && camp != 'tueur' && camp != 'aucun') ||
        p.exeWon);
    phase = 'end';
    news += '\nPartie terminée. Vainqueurs : ${winners.isEmpty ? 'personne' : winners.map((p) => p.name).join(', ')}.';
  }

  void reset() {
    players.removeWhere((_, p) => p.socket == null);
    _clear();
    for (final p in players.values) {
      p.wanted = null;
    }
    for (final s in banned.values) {
      s?.add(jsonEncode({'rejoin': true}));
    }
    banned.clear();
    phase = 'lobby';
    news = '';
    _send();
  }

  // Chaque joueur ne reçoit que ce qu'il a le droit de voir.
  void _send() {
    // Noms des votants pour un choix, uniquement quand les votes sont publics.
    List<String> voters(String choice) => [
          if (phase == 'day' && !anonymousVote)
            for (final v in alive)
              if (v.choice == choice) v.name
        ];
    for (final me in players.values) {
      me.socket?.add(jsonEncode({
        'phase': phase,
        'news': news,
        'dawn': dawn,
        'deaths': deaths,
        'verdict': verdict,
        'condemned': condemned,
        'condemnedRole': condemnedRole,
        'sentence': sentence,
        'passers': voters('pass'),
        'hush': phase == 'day' && (hush || silenced.contains(me.id)),
        // Le Martyr se croit simple Civil tant qu'il est en vie.
        'me': {'id': me.id, 'role': me.role == 'martyr' && me.alive && phase != 'end' ? 'civil' : me.role, 'alive': me.alive, 'choice': me.choice, 'acts': _acts(me), 'targets': _targets(me), 'info': me.info, 'charges': me.charges, 'jailed': isJailed(me.id)},
        'players': [
          for (final p in players.values)
            {
              'id': p.id,
              'name': p.name,
              'color': '#${(p.color & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}',
              'alive': p.alive,
              'voters': voters(p.id),
              'bruised': p.alive && p.bruised && phase == 'day',
              'jailed': isJailed(p.id) && (phase == 'day' || me.role == 'adjoint'),
              'role': phase == 'end' || (isMafia(me.role) && isMafia(p.role) && phase != 'lobby') ? p.role : null,
            }
        ],
      }));
    }
    notifyListeners();
  }
}
