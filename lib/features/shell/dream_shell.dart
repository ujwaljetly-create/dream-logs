import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../core/services/chat_service.dart';
import '../chat/chat_screen.dart';
import '../../core/theme/app_theme.dart';
import '../home/home_screen.dart';
import '../create/create_dream_screen.dart';
import '../cast/dream_cast_screen.dart';
import '../profile/profile_screen.dart';
import '../dreams/dream_library_screen.dart';

class DreamShell extends StatefulWidget {
  const DreamShell({super.key});
  @override
  State<DreamShell> createState() => _DreamShellState();
}

class _DreamShellState extends State<DreamShell> {
  int index = 0;
  final _chat = ChatService();
  final _deliveries = <String>{};
  StreamSubscription<ChatSnapshot>? _deliverySub;
  StreamSubscription<String>? _tokenSub;
  StreamSubscription<RemoteMessage>? _messageSub;
  StreamSubscription<RemoteMessage>? _openedSub;

  bool get _signedIn => mounted && FirebaseAuth.instance.currentUser?.uid == _chat.uid;

  @override
  void initState() {
    super.initState();
    // Bind to this account before starting any asynchronous work.
    final uid = _chat.uid;
    _deliverySub = _chat.watchPendingDelivery().listen((snapshot) {
      if (!_signedIn || snapshot.metadata.isFromCache) return;
      for (final doc in snapshot.docs) {
        if (!doc.metadata.hasPendingWrites && doc.data()['recipientUid'] == uid) {
          unawaited(_markDelivered(doc));
        }
      }
    }, onError: (Object error) { debugPrint('Could not sync chat delivery receipts.'); });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_signedIn) unawaited(_startNotifications());
    });
  }

  Future<void> _markDelivered(ChatDoc doc) async {
    if (!_deliveries.add(doc.id)) return;
    try { await _chat.acknowledge(doc, read: false); }
    catch (_) {} finally { _deliveries.remove(doc.id); }
  }

  Future<void> _registerToken(String token) async {
    if (!_signedIn) return;
    try { await _chat.registerDevice(token); }
    catch (_) { debugPrint('Could not register chat notifications.'); }
  }

  bool _isChatForMe(RemoteMessage message) => _signedIn &&
    message.data['type'] == 'chat' && message.data['recipientUid'] == _chat.uid;

  void _openNotification(RemoteMessage message) {
    if (!_isChatForMe(message)) return;
    final conversation = message.data['conversationId'];
    if (conversation is String) unawaited(openConversation(context, conversation));
  }

  Future<void> _startNotifications() async {
    // Web push requires a separately configured service worker and VAPID key.
    if (kIsWeb || (defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS)) return;
    final messaging = FirebaseMessaging.instance;
    _messageSub = FirebaseMessaging.onMessage.listen((message) {
      if (!_isChatForMe(message)) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(message.notification?.body ?? 'You have a new message.'),
        action: SnackBarAction(label: 'Open', onPressed: () => _openNotification(message)),
      ));
    });
    _openedSub = FirebaseMessaging.onMessageOpenedApp.listen(_openNotification);
    _tokenSub = messaging.onTokenRefresh.listen((token) => unawaited(_registerToken(token)),
      onError: (Object error) { debugPrint('Chat notification token refresh unavailable.'); });
    try {
      final settings = await messaging.requestPermission(alert: true, badge: true, sound: true);
      if (!_signedIn) return;
      if (settings.authorizationStatus == AuthorizationStatus.authorized ||
          settings.authorizationStatus == AuthorizationStatus.provisional) {
        final token = await messaging.getToken();
        if (token != null) await _registerToken(token);
      }
      final initial = await messaging.getInitialMessage();
      if (initial != null && _signedIn) _openNotification(initial);
    } catch (_) {
      // The realtime inbox still works even if push permissions or registration fail.
      debugPrint('Chat push notifications unavailable on this device.');
    }
  }

  @override
  void dispose() {
    _deliverySub?.cancel();
    _tokenSub?.cancel();
    _messageSub?.cancel();
    _openedSub?.cancel();
    super.dispose();
  }

  final pages = const [
    HomeScreen(),
    CreateDreamScreen(),
    DreamCastScreen(),
    DreamLibraryScreen(),
    ProfileScreen(),
  ];

  @override
  Widget build(BuildContext context) => Scaffold(
    body: IndexedStack(index: index, children: pages),
    bottomNavigationBar: DreamBottomNav(
      selectedIndex: index,
      onSelected: (value) => setState(() => index = value),
    ),
  );
}

class DreamBottomNav extends StatelessWidget {
  const DreamBottomNav({super.key, required this.selectedIndex, required this.onSelected});
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  static const destinations = [
    (Icons.home_outlined, Icons.home, 'Home'),
    (Icons.auto_awesome, Icons.auto_awesome, 'Dream'),
    (Icons.people_outline, Icons.people, 'Cast'),
    (Icons.collections_bookmark_outlined, Icons.collections_bookmark, 'My Dreams'),
    (Icons.person_outline, Icons.person, 'Profile'),
  ];

  @override
  Widget build(BuildContext context) => Material(
    color: DreamColors.surface,
    child: SafeArea(top: false, child: SizedBox(
      height: 72,
      child: Row(children: [
        for (var i = 0; i < destinations.length; i++)
          Expanded(child: Semantics(
            button: true, selected: selectedIndex == i,
            label: destinations[i].$3, onTap: () => onSelected(i),
            child: InkWell(
              onTap: () => onSelected(i),
              child: ExcludeSemantics(child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 8),
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Container(
                    width: 52, height: 32,
                    decoration: BoxDecoration(
                      color: selectedIndex == i ? DreamColors.violet.withValues(alpha: .25) : Colors.transparent,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Icon(selectedIndex == i ? destinations[i].$2 : destinations[i].$1,
                      color: selectedIndex == i ? DreamColors.text : DreamColors.muted),
                  ),
                  const SizedBox(height: 4),
                  SizedBox(height: 18, child: FittedBox(fit: BoxFit.scaleDown,
                    child: Text(destinations[i].$3, maxLines: 1, softWrap: false,
                      style: TextStyle(fontSize: 11, fontFamily: 'Arial',
                        color: selectedIndex == i ? DreamColors.text : DreamColors.muted)))),
                ]),
              )),
            ),
          )),
      ]),
    )),
  );
}

