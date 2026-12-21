import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../dreams/widgets/dream_video_player.dart';

Timestamp? publicationOf(Map<String, dynamic> data) {
  final value = data['publishedAt'] ?? data['createdAt'];
  return value is Timestamp ? value : null;
}

class DreamViewerScreen extends StatefulWidget {
  const DreamViewerScreen({super.key, required this.dreamIds, this.title = 'Shared dream'});
  final List<String> dreamIds;
  final String title;

  @override
  State<DreamViewerScreen> createState() => _DreamViewerScreenState();
}

class _DreamViewerScreenState extends State<DreamViewerScreen> {
  int _index = 0;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.title)),
    body: widget.dreamIds.isEmpty
      ? const Center(child: Text('No dreams to view.'))
      : Column(children: [
          if (widget.dreamIds.length > 1)
            Padding(padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(children: List.generate(widget.dreamIds.length, (i) => Expanded(
                child: Container(height: 3, margin: const EdgeInsets.symmetric(horizontal: 2),
                  decoration: BoxDecoration(color: i <= _index ? DreamColors.violet : DreamColors.surface2,
                    borderRadius: BorderRadius.circular(4))),
              )))),
          Expanded(child: _DreamPage(key: ValueKey(widget.dreamIds[_index]), dreamId: widget.dreamIds[_index])),
          if (widget.dreamIds.length > 1)
            SafeArea(top: false, child: Padding(
              padding: const EdgeInsets.all(12), child: Row(children: [
                OutlinedButton.icon(onPressed: _index == 0 ? null : () => setState(() => _index--),
                  icon: const Icon(Icons.chevron_left), label: const Text('Previous')),
                const Spacer(),
                Text('${_index + 1} / ${widget.dreamIds.length}'),
                const Spacer(),
                FilledButton.icon(
                  onPressed: _index == widget.dreamIds.length - 1
                      ? () => Navigator.pop(context) : () => setState(() => _index++),
                  icon: Icon(_index == widget.dreamIds.length - 1 ? Icons.check : Icons.chevron_right),
                  label: Text(_index == widget.dreamIds.length - 1 ? 'Done' : 'Next')),
              ]),
            )),
        ]),
  );
}

class _DreamPage extends StatefulWidget {
  const _DreamPage({super.key, required this.dreamId});
  final String dreamId;

  @override
  State<_DreamPage> createState() => _DreamPageState();
}

class _DreamPageState extends State<_DreamPage> {
  final _db = FirebaseFirestore.instance;
  late final _dream = _db.collection('dreams').doc(widget.dreamId).snapshots();
  final _images = <String, Future<Uint8List?>>{};
  Timestamp? _marked;
  bool _marking = false;

  Future<void> _markViewed(Map<String, dynamic> data) async {
    final me = FirebaseAuth.instance.currentUser?.uid;
    final publication = publicationOf(data);
    if (!mounted || me == null || data['ownerUid'] == me || data['visibility'] != 'public' ||
        publication == null || _marked == publication || _marking) return;
    _marking = true;
    try {
      await _db.collection('users').doc(me).collection('viewedDreams').doc(widget.dreamId).set({
        'publicationAt': publication, 'viewedAt': FieldValue.serverTimestamp(),
      });
      _marked = publication;
    } catch (_) {
      // The user can still view a public dream when a receipt cannot sync.
    } finally {
      _marking = false;
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
    stream: _dream,
    builder: (context, snapshot) {
      if (snapshot.hasError) return const Center(child: Padding(
        padding: EdgeInsets.all(24), child: Text('This dream is no longer available.', textAlign: TextAlign.center)));
      if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
      final data = snapshot.data!.data();
      if (data == null || data['status'] != 'completed') {
        return const Center(child: Text('This dream is no longer available.'));
      }
      final scenes = (data['scenes'] as List? ?? const []).whereType<Map>().toList();
      final title = (data['title'] as String? ?? '').trim();
      final movie = data['type'] == 'movie';
      final path = data['videoStoragePath'] as String?;
      return ListView(padding: const EdgeInsets.all(18), children: [
        if (title.isNotEmpty) Text(title, style: Theme.of(context).textTheme.headlineSmall),
        if (movie && path != null) DreamVideoPlayer(key: ValueKey(path), path: path, onViewed: () => _markViewed(data)),
        if (movie && path == null) const Text('This dream movie is unavailable.'),
        if (!movie) for (final scene in scenes)
          if (scene['storagePath'] is String) Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: FutureBuilder<Uint8List?>(
              future: _images.putIfAbsent(scene['storagePath'] as String, () =>
                FirebaseStorage.instance.ref(scene['storagePath'] as String).getData(15 * 1024 * 1024)),
              builder: (context, photo) {
                if (photo.hasError || (photo.connectionState == ConnectionState.done && !photo.hasData)) {
                  return const Text('Dream image unavailable.');
                }
                if (!photo.hasData) return const SizedBox(height: 230, child: Center(child: CircularProgressIndicator()));
                return ClipRRect(borderRadius: BorderRadius.circular(20),
                  child: Image.memory(photo.data!, fit: BoxFit.contain, gaplessPlayback: true,
                    frameBuilder: (context, child, frame, synchronous) {
                      if (frame != null || synchronous) {
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted && ModalRoute.of(context)?.isCurrent == true) _markViewed(data);
                        });
                      }
                      return child;
                    },
                    errorBuilder: (_, __, ___) => const Text('Dream image unavailable.')));
              },
            ),
          ),
        Text(data['description'] as String? ?? '', style: Theme.of(context).textTheme.bodyLarge),
      ]);
    },
  );
}
