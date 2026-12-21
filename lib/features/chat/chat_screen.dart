import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import '../../core/services/chat_service.dart';
import '../../core/services/dream_cast_service.dart';
import '../../core/theme/app_theme.dart';
import 'dream_viewer_screen.dart';

String chatError(Object error) => error is FirebaseFunctionsException
    ? (error.message ?? 'Please try again.') : 'Something went wrong. Please try again.';

class FriendAvatar extends StatelessWidget {
  const FriendAvatar({super.key, required this.friend, this.radius = 22});
  final CastUser friend;
  final double radius;

  @override
  Widget build(BuildContext context) => CircleAvatar(
    radius: radius, backgroundColor: DreamColors.surface2,
    foregroundImage: friend.photoUrl?.isNotEmpty == true ? NetworkImage(friend.photoUrl!) : null,
    child: Text(friend.displayName.isNotEmpty ? friend.displayName[0].toUpperCase() : '?',
      style: TextStyle(fontSize: radius * .65, fontWeight: FontWeight.w600)),
  );
}

Future<void> openFriendChat(BuildContext context, String peerUid) async {
  final chat = ChatService();
  try {
    final id = await chat.openChat(peerUid);
    if (context.mounted) await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ChatRoomScreen(conversationId: id, peerUid: peerUid)));
  } catch (error) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(chatError(error))));
  }
}

Future<void> openConversation(BuildContext context, String id) async {
  final chat = ChatService();
  try {
    final snapshot = await chat.db.collection('conversations').doc(id).get();
    final participants = List<String>.from(snapshot.data()?['participants'] ?? const []);
    if (!participants.contains(chat.uid) || participants.length != 2) return;
    final peer = participants.firstWhere((uid) => uid != chat.uid);
    if (context.mounted) await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ChatRoomScreen(conversationId: id, peerUid: peer)));
  } catch (error) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('This conversation is unavailable.')));
  }
}

class ChatInboxScreen extends StatefulWidget {
  const ChatInboxScreen({super.key});
  @override
  State<ChatInboxScreen> createState() => _ChatInboxScreenState();
}

class _ChatInboxScreenState extends State<ChatInboxScreen> {
  final _service = ChatService();
  late final _conversations = _service.watchConversations();
  late final _unread = _service.watchUnread();
  final _profiles = <String, Future<CastUser>>{};
  bool _choosing = false;

  Future<void> _newChat() async {
    if (_choosing) return;
    setState(() => _choosing = true);
    try {
      final friends = await _service.loadFriends();
      if (!mounted) return;
      final peer = await showModalBottomSheet<CastUser>(context: context, showDragHandle: true,
        builder: (modalContext) => SafeArea(child: SizedBox(
          height: 380,
          child: Column(children: [
            Text('New message', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            Expanded(child: friends.isEmpty ? const Center(child: Text('Add a friend in Dream Cast first.')) :
              ListView.builder(itemCount: friends.length, itemBuilder: (_, i) {
                final friend = friends[i];
                return ListTile(leading: FriendAvatar(friend: friend), title: Text(friend.displayName),
                  subtitle: friend.username.isEmpty ? null : Text('@${friend.username}'),
                  onTap: () => Navigator.pop(modalContext, friend));
              })),
          ]),
        )));
      if (peer != null && mounted) await openFriendChat(context, peer.uid);
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(chatError(error))));
    } finally {
      if (mounted) setState(() => _choosing = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Inbox'), actions: [
      IconButton(tooltip: 'New message', onPressed: _choosing ? null : _newChat, icon: const Icon(Icons.edit_outlined)),
    ]),
    body: StreamBuilder<ChatSnapshot>(
      stream: _conversations,
      builder: (context, snapshot) {
        if (snapshot.hasError) return const Center(child: Padding(
          padding: EdgeInsets.all(24), child: Text('Could not load your conversations.')));
        if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
        final docs = snapshot.data!.docs;
        if (docs.isEmpty) return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.chat_bubble_outline, size: 50, color: DreamColors.muted),
          const SizedBox(height: 16),
          const Text('No conversations yet.'),
          const SizedBox(height: 12),
          FilledButton.icon(onPressed: _choosing ? null : _newChat,
            icon: const Icon(Icons.add_comment_outlined), label: const Text('Message a friend')),
        ]));
        return StreamBuilder<ChatSnapshot>(
          stream: _unread,
          builder: (context, unread) {
            final counts = <String, int>{};
            for (final doc in unread.data?.docs ?? <ChatDoc>[]) {
              final id = doc.data()['conversationId'] as String?;
              if (id != null) counts[id] = (counts[id] ?? 0) + 1;
            }
            return ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
              itemCount: docs.length,
              separatorBuilder: (_, __) => const Divider(height: 1, indent: 76),
              itemBuilder: (context, i) {
                final doc = docs[i];
                final d = doc.data();
                final peers = List<String>.from(d['participants'] ?? const []);
                final peer = peers.firstWhere((id) => id != _service.uid, orElse: () => '');
                if (peer.isEmpty) return const SizedBox.shrink();
                final count = counts[doc.id] ?? 0;
                final preview = (d['lastMessageText'] as String? ?? '').trim();
                return FutureBuilder<CastUser>(
                  future: _profiles.putIfAbsent(peer, () => _service.profile(peer)),
                  builder: (context, user) {
                    final friend = user.data ?? CastUser(uid: peer, username: '', displayName: 'Dream Logs friend');
                    return ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                      leading: FriendAvatar(friend: friend, radius: 25),
                      title: Text(friend.displayName, style: TextStyle(fontWeight: count > 0 ? FontWeight.bold : FontWeight.w500)),
                      subtitle: Text(preview.isEmpty ? 'Start a conversation' :
                        '${d['lastSenderUid'] == _service.uid ? 'You: ' : ''}$preview',
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: count > 0 ? Badge(label: Text('$count')) : const Icon(Icons.chevron_right),
                      onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) =>
                        ChatRoomScreen(conversationId: doc.id, peerUid: peer))),
                    );
                  },
                );
              },
            );
          },
        );
      },
    ),
  );
}

class ChatRoomScreen extends StatefulWidget {
  const ChatRoomScreen({super.key, required this.conversationId, required this.peerUid});
  final String conversationId;
  final String peerUid;

  @override
  State<ChatRoomScreen> createState() => _ChatRoomScreenState();
}

class _ChatRoomScreenState extends State<ChatRoomScreen> with WidgetsBindingObserver {
  final _service = ChatService();
  final _text = TextEditingController();
  final _focus = FocusNode();
  late final _peer = _service.profile(widget.peerUid);
  late Stream<ChatSnapshot> _messages;
  final _receiptInFlight = <String>{};
  int _limit = 60;
  bool _sending = false;
  Timer? _typingIdle;
  DateTime? _lastTyping;
  String? _nonce;
  String? _nonceText;
  bool _appActive = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _messages = _service.watchMessages(widget.conversationId, limit: _limit);
    _focus.addListener(_focusChanged);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    setState(() => _appActive = state == AppLifecycleState.resumed);
    if (!_appActive) _stopTyping();
  }

  void _focusChanged() {
    if (!_focus.hasFocus) _stopTyping();
  }

  void _typingChanged(String value) {
    if (value.trim().isEmpty) {
      _stopTyping();
      return;
    }
    final now = DateTime.now();
    if (_lastTyping == null || now.difference(_lastTyping!).inMilliseconds > 1500) {
      _lastTyping = now;
      unawaited(_setTyping(true));
    }
    _typingIdle?.cancel();
    _typingIdle = Timer(const Duration(seconds: 3), _stopTyping);
  }

  Future<void> _setTyping(bool value) async {
    try { await _service.setTyping(widget.conversationId, value); } catch (_) {}
  }

  void _stopTyping() {
    _typingIdle?.cancel();
    if (_lastTyping != null) {
      _lastTyping = null;
      unawaited(_setTyping(false));
    }
  }

  Future<void> _send() async {
    final value = _text.text.trim();
    if (value.isEmpty || _sending) return;
    if (_nonceText != value) {
      _nonce = _service.newMessageNonce();
      _nonceText = value;
    }
    setState(() => _sending = true);
    _stopTyping();
    try {
      await _service.sendMessage(widget.peerUid, value, _nonce!);
      _text.clear();
      _nonce = null;
      _nonceText = null;
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(chatError(error))));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _markRead(ChatDoc doc) async {
    if (!_receiptInFlight.add(doc.id)) return;
    try { await _service.acknowledge(doc, read: true); }
    catch (_) {} finally { _receiptInFlight.remove(doc.id); }
  }

  void _scheduleReads(List<ChatDoc> docs) {
    if (!_appActive || ModalRoute.of(context)?.isCurrent != true) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_appActive || ModalRoute.of(context)?.isCurrent != true) return;
      for (final doc in docs) {
        if (doc.data()['recipientUid'] == _service.uid && doc.data()['readAt'] == null) {
          unawaited(_markRead(doc));
        }
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopTyping();
    _text.dispose();
    _focus.removeListener(_focusChanged);
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: FutureBuilder<CastUser>(
      future: _peer,
      builder: (context, snapshot) {
        final friend = snapshot.data;
        return Row(children: [
          if (friend != null) ...[FriendAvatar(friend: friend, radius: 19), const SizedBox(width: 10)],
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(friend?.displayName ?? 'Chat', overflow: TextOverflow.ellipsis),
            _TypingIndicator(service: _service, conversationId: widget.conversationId, peerUid: widget.peerUid),
          ])),
        ]);
      },
    )),
    body: SafeArea(top: false, child: Column(children: [
      Expanded(child: StreamBuilder<ChatSnapshot>(
        stream: _messages,
        builder: (context, snapshot) {
          if (snapshot.hasError) return const Center(child: Text('Could not load messages.'));
          if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
          final docs = snapshot.data!.docs;
          _scheduleReads(docs);
          if (docs.isEmpty) return const Center(child: Text('Say hello!'));
          final showMore = docs.length == _limit;
          return ListView.builder(
            reverse: true, padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            itemCount: docs.length + (showMore ? 1 : 0),
            itemBuilder: (context, i) {
              if (i == docs.length) return Center(child: TextButton(
                onPressed: () => setState(() {
                  _limit += 60;
                  _messages = _service.watchMessages(widget.conversationId, limit: _limit);
                }), child: const Text('Load older messages')));
              return _MessageBubble(data: docs[i].data(), mine: docs[i].data()['senderUid'] == _service.uid);
            },
          );
        },
      )),
      const Divider(height: 1),
      Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 10), child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(child: TextField(controller: _text, focusNode: _focus,
            onChanged: _typingChanged, maxLength: 2000, minLines: 1, maxLines: 4,
            readOnly: _sending, textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(hintText: 'Write a message', counterText: ''))),
          const SizedBox(width: 8),
          IconButton.filled(tooltip: 'Send message', onPressed: _sending ? null : _send,
            icon: _sending ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.send_rounded)),
        ],
      )),
    ])),
  );
}

class _TypingIndicator extends StatefulWidget {
  const _TypingIndicator({required this.service, required this.conversationId, required this.peerUid});
  final ChatService service;
  final String conversationId;
  final String peerUid;

  @override
  State<_TypingIndicator> createState() => _TypingIndicatorState();
}

class _TypingIndicatorState extends State<_TypingIndicator> {
  late final _stream = widget.service.watchTyping(widget.conversationId, widget.peerUid);
  Timer? _timer;
  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
    stream: _stream,
    builder: (context, snapshot) {
      final data = snapshot.data?.data();
      final timestamp = data?['updatedAt'] as Timestamp?;
      final active = data?['typing'] == true && timestamp != null &&
        DateTime.now().difference(timestamp.toDate()).inSeconds < 7;
      return active ? const Text('typing…', style: TextStyle(fontSize: 12, color: DreamColors.pink))
        : const SizedBox.shrink();
    },
  );
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({required this.data, required this.mine});
  final Map<String, dynamic> data;
  final bool mine;

  @override
  Widget build(BuildContext context) {
    final dreamId = data['dreamId'] as String?;
    final dream = data['kind'] == 'dream' && dreamId != null;
    final seen = data['readAt'] != null;
    final delivered = data['deliveredAt'] != null;
    final receipt = seen ? 'Read' : delivered ? 'Delivered' : 'Sent';
    final timestamp = data['createdAt'] as Timestamp?;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .78),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(color: mine ? DreamColors.violet.withValues(alpha: .35) : DreamColors.surface,
            borderRadius: BorderRadius.circular(16)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            if (dream) InkWell(
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => DreamViewerScreen(dreamIds: [dreamId!]))),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.nights_stay_outlined, size: 32, color: DreamColors.pink),
                const SizedBox(width: 10),
                Flexible(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: const [
                  Text('Shared dream', style: TextStyle(fontWeight: FontWeight.bold)),
                  Text('Tap to view', style: TextStyle(fontSize: 12, color: DreamColors.muted)),
                ])),
                const SizedBox(width: 8),
                const Icon(Icons.chevron_right),
              ]),
            ) else Text(data['text'] as String? ?? '', style: const TextStyle(fontSize: 15)),
            const SizedBox(height: 4),
            Row(mainAxisSize: MainAxisSize.min, children: [
              if (timestamp != null) Text(TimeOfDay.fromDateTime(timestamp.toDate()).format(context),
                style: const TextStyle(fontSize: 10, color: DreamColors.muted)),
              if (mine) ...[
                const SizedBox(width: 5),
                Semantics(label: receipt, child: Icon(seen || delivered ? Icons.done_all : Icons.done,
                  size: 14, color: seen ? DreamColors.blue : DreamColors.muted)),
              ],
            ]),
          ]),
        ),
      ),
    );
  }
}
