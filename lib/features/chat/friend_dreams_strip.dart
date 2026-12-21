import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../../core/services/chat_service.dart';
import '../../core/services/dream_cast_service.dart';
import '../../core/theme/app_theme.dart';
import 'chat_screen.dart';
import 'dream_viewer_screen.dart';

class FriendDreamsStrip extends StatefulWidget {
  const FriendDreamsStrip({super.key});
  @override
  State<FriendDreamsStrip> createState() => _FriendDreamsStripState();
}

class _FriendDreamsStripState extends State<FriendDreamsStrip> {
  final _service = ChatService();
  late final _friends = _service.watchFriends();
  late final _viewed = _service.db.collection('users').doc(_service.uid).collection('viewedDreams').snapshots();

  @override
  Widget build(BuildContext context) => StreamBuilder<List<CastUser>>(
    stream: _friends,
    builder: (context, snapshot) {
      final friends = snapshot.data ?? const [];
      if (friends.isEmpty) return const SizedBox.shrink();
      return StreamBuilder<ChatSnapshot>(
        stream: _viewed,
        builder: (context, views) {
          if (!views.hasData) return const SizedBox(height: 8);
          final receipts = <String, Timestamp>{
            for (final doc in views.data!.docs)
              if (doc.data()['publicationAt'] is Timestamp) doc.id: doc.data()['publicationAt'] as Timestamp,
          };
          return SizedBox(
            height: 104,
            child: ListView.separated(
              scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: friends.length,
              separatorBuilder: (_, __) => const SizedBox(width: 6),
              itemBuilder: (context, i) => _FriendDreamAvatar(
                key: ValueKey(friends[i].uid), friend: friends[i], receipts: receipts,
                db: _service.db,
              ),
            ),
          );
        },
      );
    },
  );
}

class _FriendDreamAvatar extends StatefulWidget {
  const _FriendDreamAvatar({super.key, required this.friend, required this.receipts, required this.db});
  final CastUser friend;
  final Map<String, Timestamp> receipts;
  final FirebaseFirestore db;

  @override
  State<_FriendDreamAvatar> createState() => _FriendDreamAvatarState();
}

class _FriendDreamAvatarState extends State<_FriendDreamAvatar> {
  late final _publicDreams = widget.db.collection('dreams')
    .where('ownerUid', isEqualTo: widget.friend.uid)
    .where('status', isEqualTo: 'completed')
    .where('visibility', isEqualTo: 'public').snapshots();

  @override
  Widget build(BuildContext context) => StreamBuilder<ChatSnapshot>(
    stream: _publicDreams,
    builder: (context, snapshot) {
      final docs = (snapshot.data?.docs ?? <ChatDoc>[]).toList()
        ..sort((a, b) => (publicationOf(b.data())?.millisecondsSinceEpoch ?? 0)
            .compareTo(publicationOf(a.data())?.millisecondsSinceEpoch ?? 0));
      final unread = docs.where((doc) {
        final publication = publicationOf(doc.data());
        return publication != null && widget.receipts[doc.id] != publication;
      }).toList();
      final hasNew = unread.isNotEmpty;
      return Semantics(
        button: true, label: '${widget.friend.displayName}${hasNew ? ', ${unread.length} unread public dreams' : ''}',
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () {
            if (docs.isEmpty) {
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${widget.friend.displayName} has no public dreams yet.')));
              return;
            }
            final selected = hasNew ? unread : docs;
            Navigator.of(context).push(MaterialPageRoute(builder: (_) => DreamViewerScreen(
              dreamIds: selected.map((d) => d.id).toList(), title: "${widget.friend.displayName}'s dreams")));
          },
          child: SizedBox(width: 86, child: Column(children: [
            SizedBox(width: 80, height: 76, child: Stack(
              alignment: Alignment.center,
              clipBehavior: Clip.none,
              children: [
                Container(padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: hasNew ? const LinearGradient(colors: [DreamColors.pink, DreamColors.violet, DreamColors.blue]) : null,
                    border: hasNew ? null : Border.all(color: DreamColors.surface2, width: 2),
                  ),
                  child: Container(padding: const EdgeInsets.all(2), decoration: const BoxDecoration(
                    color: DreamColors.surface, shape: BoxShape.circle),
                    child: FriendAvatar(friend: widget.friend, radius: 25))),
                if (hasNew)
                  Positioned(top: 6, right: 0, child: Transform.rotate(angle: -math.pi / 5,
                    child: Text('Zzzz', style: TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w900, fontStyle: FontStyle.italic,
                      color: DreamColors.pink, shadows: const [Shadow(color: Colors.black87, blurRadius: 4, offset: Offset(1, 1))],
                    )))),
              ],
            )),
            Text(widget.friend.displayName, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: hasNew ? DreamColors.text : DreamColors.muted)),
          ])),
        ),
      );
    },
  );
}
