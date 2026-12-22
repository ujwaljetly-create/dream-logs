import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import '../../core/theme/app_theme.dart';
import '../../widgets/dream_gradient.dart';
import '../../core/services/chat_service.dart';
import '../chat/chat_screen.dart';
import '../chat/friend_dreams_strip.dart';
import '../chat/dream_viewer_screen.dart';
import '../wallet/dream_wallet_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _db = FirebaseFirestore.instance;
  late final _uid = FirebaseAuth.instance.currentUser!.uid;
  late final _publicDreams = _db.collection('dreams')
      .where('status', isEqualTo: 'completed')
      .where('visibility', isEqualTo: 'public')
      .orderBy('createdAt', descending: true).limit(100).snapshots();
  late final _sharedDreams = _db.collection('dreams')
      .where('status', isEqualTo: 'completed')
      .where('visibility', isEqualTo: 'friends')
      .where('sharedWith', arrayContains: _uid)
      .orderBy('createdAt', descending: true).limit(100).snapshots();
  final _profiles = <String, Future<DocumentSnapshot<Map<String, dynamic>>>>{};
  late final _unread = ChatService().watchUnread();
  String _search = '';
  bool _sharedOnly = false;

  @override
  Widget build(BuildContext context) => DreamGradient(child: SafeArea(child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(padding: const EdgeInsets.fromLTRB(20, 18, 20, 12), child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Expanded(child: Text('Dream Logs', maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.headlineMedium)),
            const DreamWalletChip(),
            StreamBuilder<ChatSnapshot>(
              stream: _unread,
              builder: (context, snapshot) {
                final count = snapshot.data?.docs.length ?? 0;
                return IconButton(
                  tooltip: 'Chat inbox',
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ChatInboxScreen())),
                  icon: Badge(isLabelVisible: count > 0, label: Text(count > 99 ? '99+' : '$count'),
                    child: const Icon(Icons.chat_bubble_outline, size: 28)),
                );
              },
            ),
          ]),
          const SizedBox(height: 12),
          TextField(
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search dreams or themes'),
            onChanged: (value) => setState(() => _search = value.trim().toLowerCase()),
          ),
          const SizedBox(height: 10),
          Wrap(spacing: 8, children: [
            ChoiceChip(label: const Text('All dreams'), selected: !_sharedOnly,
              onSelected: (_) => setState(() => _sharedOnly = false)),
            ChoiceChip(label: const Text('Shared with me'), selected: _sharedOnly,
              onSelected: (_) => setState(() => _sharedOnly = true)),
          ]),
        ],
      )),
      const FriendDreamsStrip(),
      Expanded(child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _publicDreams,
        builder: (context, public) => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: _sharedDreams,
          builder: (context, shared) {
            if (shared.hasError || (!_sharedOnly && public.hasError)) {
              return const Center(child: Padding(padding: EdgeInsets.all(20),
                child: Text('Could not load the dream feed. Try again in a moment.')));
            }
            if (!shared.hasData || (!_sharedOnly && !public.hasData)) {
              return const Center(child: CircularProgressIndicator());
            }
            final docs = {
              if (!_sharedOnly) for (final doc in public.data!.docs) doc.id: doc,
              for (final doc in shared.data!.docs) doc.id: doc,
            }.values.where((doc) {
              final d = doc.data();
              return '${d['title'] ?? ''} ${d['description'] ?? ''} ${d['style'] ?? ''}'
                  .toLowerCase().contains(_search);
            }).toList()..sort((a, b) {
              final at = (a.data()['createdAt'] as Timestamp?)?.millisecondsSinceEpoch ?? 0;
              final bt = (b.data()['createdAt'] as Timestamp?)?.millisecondsSinceEpoch ?? 0;
              return bt.compareTo(at);
            });
            if (docs.isEmpty) return Center(child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(_search.isNotEmpty ? 'No matching dreams.' :
                _sharedOnly ? 'Dreams shared with you will appear here.' :
                'Public dreams and dreams shared with you will appear here.'),
            ));
            return ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              itemCount: docs.length,
              itemBuilder: (context, i) {
                final doc = docs[i];
                final data = doc.data();
                final author = data['ownerUid'] as String;
                return _FeedCard(key: ValueKey(doc.id), dreamId: doc.id, data: data,
                  author: _profiles.putIfAbsent(author, () => _db.collection('users').doc(author).get()));
              },
            );
          },
        ),
      )),
    ],
  )));
}

class _FeedCard extends StatelessWidget {
  const _FeedCard({super.key, required this.dreamId, required this.data, required this.author});
  final String dreamId;
  final Map<String, dynamic> data;
  final Future<DocumentSnapshot<Map<String, dynamic>>> author;

  @override
  Widget build(BuildContext context) {
    final title = (data['title'] as String? ?? '').trim();
    final narrative = data['description'] as String? ?? '';
    final scenes = data['scenes'] as List<dynamic>? ?? [];
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: const EdgeInsets.all(14), child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FutureBuilder<DocumentSnapshot<Map<String, dynamic>>>(
            future: author,
            builder: (context, snapshot) {
              final profile = snapshot.data?.data();
              final name = profile?['displayName'] as String? ?? 'Dream Logs user';
              final avatar = profile?['photoUrl'] as String?;
              return Row(children: [
                CircleAvatar(radius: 18, backgroundImage: avatar == null || avatar.isEmpty ? null : NetworkImage(avatar),
                  child: avatar == null || avatar.isEmpty ? const Icon(Icons.person_outline) : null),
                const SizedBox(width: 10),
                Expanded(child: Text(name, style: const TextStyle(fontWeight: FontWeight.bold))),
                Text(data['visibility'] == 'friends' ? 'Shared' : 'Public',
                  style: const TextStyle(color: DreamColors.muted, fontSize: 12)),
              ]);
            },
          ),
          const SizedBox(height: 12),
          if (title.isNotEmpty) Text(title, style: Theme.of(context).textTheme.titleLarge),
          for (final item in scenes)
            if (item is Map && item['storagePath'] is String)
              _FeedImage(key: ValueKey(item['storagePath']), path: item['storagePath'] as String),
          if (data['type'] == 'movie' && data['videoStoragePath'] is String)
            FilledButton.icon(onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) =>
              DreamViewerScreen(dreamIds: [dreamId], title: 'Dream Movie'))),
              icon: const Icon(Icons.play_circle_outline), label: const Text('Play dream movie')),
          const SizedBox(height: 10),
          Text(narrative),
        ],
      )),
    );
  }
}

class _FeedImage extends StatefulWidget {
  const _FeedImage({super.key, required this.path});
  final String path;
  @override
  State<_FeedImage> createState() => _FeedImageState();
}

class _FeedImageState extends State<_FeedImage> {
  late final _image = FirebaseStorage.instance.ref(widget.path).getData(15 * 1024 * 1024);
  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
    future: _image,
    builder: (context, snapshot) => snapshot.hasData
      ? ClipRRect(borderRadius: BorderRadius.circular(16),
          child: Image.memory(snapshot.data!, width: double.infinity, fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => const Text('Image unavailable')))
      : SizedBox(height: 180, child: Center(child: snapshot.hasError || snapshot.connectionState == ConnectionState.done
          ? const Text('Image unavailable') : const CircularProgressIndicator())),
  );
}

