import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import '../../core/services/chat_service.dart';
import '../../core/services/dream_cast_service.dart';
import '../chat/chat_screen.dart';
import '../chat/dream_viewer_screen.dart';
import '../../core/services/dream_wallet_service.dart';

class DreamLibraryScreen extends StatelessWidget {
  const DreamLibraryScreen({super.key, this.initialDreamId});
  final String? initialDreamId;
  String get uid => FirebaseAuth.instance.currentUser!.uid;

  Future<void> _export(BuildContext context, Map<String, dynamic> data) async {
    try {
      final scenes = data['scenes'] as List<dynamic>? ?? [];
      final movie = data['type'] == 'movie';
      final path = movie ? data['videoStoragePath'] as String? :
        (scenes.isNotEmpty ? (scenes.first as Map)['storagePath'] as String? : null);
      if (path == null) throw StateError('Generation is not finished yet');
      final name = movie ? 'dream.mp4' : 'dream.png';
      final bytes = await FirebaseStorage.instance.ref(path).getData((movie ? 50 : 15) * 1024 * 1024);
      if (bytes == null) throw StateError('Could not download dream media');
      await Share.shareXFiles(
        [XFile.fromData(bytes, mimeType: movie ? 'video/mp4' : 'image/png', name: name)],
        text: data['description'] as String? ?? 'My Dream',
        fileNameOverrides: [name],
      );
    } catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not export: $e')));
    }
  }

  Future<void> _regenerate(BuildContext context, Map<String, dynamic> data) async {
    final movie = data['type'] == 'movie';
    final controller = TextEditingController(text: data['description'] as String? ?? '');
    var style = data['style'] as String? ?? 'Cinematic';
    final submit = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) => AlertDialog(
        title: Text(movie ? 'Regenerate dream movie' : 'Regenerate dream'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: controller, minLines: 3, maxLines: 7, decoration: const InputDecoration(labelText: 'Revise dream details')),
          Text(movie
            ? 'Reserve ${DreamWalletService.movieTokens} tokens. The opening scene will be sent to Runway for a new 5-second movie.'
            : 'Reserve ${DreamWalletService.storyTokens} tokens for a new image. Tokens return if generation fails.'),
          const SizedBox(height: 12),
          DropdownButton<String>(value: style, isExpanded: true,
            items: ['Cinematic', 'Fantasy', 'Realistic', 'Animated'].map((s) => DropdownMenuItem(value: s, child: Text(s))).toList(),
            onChanged: (v) => update(() => style = v!)),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(movie ? 'Generate new movie' : 'Generate new image')),
        ],
      )));
    final prompt = controller.text.trim();
    controller.dispose();
    if (submit != true || prompt.isEmpty) return;
    try {
      await DreamWalletService().generate({
        'description': prompt, 'type': movie ? 'movie' : 'story',
        'style': style, 'castIds': List<String>.from(data['castIds'] ?? const []),
        'photoIds': List<String>.from(data['photoIds'] ?? const []),
        if (data.containsKey('referencePhotoIds'))
          'referencePhotoIds': Map<String, dynamic>.from(data['referencePhotoIds'] as Map),
        if (movie) 'videoConsent': true,
      });
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('New version queued. It will appear in My Dreams.')));
    } catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(DreamWalletService.errorMessage(e))));
    }
  }

  Future<void> _edit(BuildContext context, DocumentReference<Map<String, dynamic>> ref,
      Map<String, dynamic> data) async {
    final title = TextEditingController(text: data['title'] as String? ?? '');
    final description = TextEditingController(text: data['description'] as String? ?? '');
    final save = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Edit dream'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: title, maxLength: 100, decoration: const InputDecoration(labelText: 'Title')),
        TextField(controller: description, maxLines: 4, maxLength: 10000,
            decoration: const InputDecoration(labelText: 'Description')),
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
      ],
    ));
    if (save == true) {
      await ref.update({'title': title.text.trim(), 'description': description.text.trim()});
    }
    title.dispose();
    description.dispose();
  }

  Future<void> _sharing(BuildContext context, DocumentReference<Map<String, dynamic>> ref,
      Map<String, dynamic> data) async {
    if (data['status'] != 'completed') {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Wait for dream generation to finish before sharing.')));
      return;
    }
    final service = ChatService();
    List<CastUser> friends;
    try {
      friends = await service.loadFriends();
    } catch (error) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(chatError(error))));
      return;
    }
    if (!context.mounted) return;
    var visibility = data['visibility'] as String? ?? 'private';
    final allowed = friends.map((f) => f.uid).toSet();
    final shared = List<String>.from(data['sharedWith'] ?? const []).where(allowed.contains).toSet();
    final save = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) => AlertDialog(
        title: const Text('Share dream'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          RadioListTile<String>(title: const Text('Private'), value: 'private',
              groupValue: visibility, onChanged: (v) => update(() => visibility = v!)),
          RadioListTile<String>(title: const Text('Selected friends'), value: 'friends',
              groupValue: visibility, onChanged: (v) => update(() => visibility = v!)),
          RadioListTile<String>(title: const Text('Public'), value: 'public',
              groupValue: visibility, onChanged: (v) => update(() => visibility = v!)),
          if (visibility == 'friends') ...[
            const Text('Choose who can see this dream:'),
            ...friends.map((friend) => CheckboxListTile(
              secondary: FriendAvatar(friend: friend, radius: 18),
              title: Text(friend.displayName),
              subtitle: friend.username.isEmpty ? null : Text('@${friend.username}'),
              value: shared.contains(friend.uid),
              onChanged: (v) => update(() => v == true ? shared.add(friend.uid) : shared.remove(friend.uid)),
            )),
            if (friends.isEmpty) const Text('No accepted friends yet.'),
          ],
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: visibility == 'friends' && shared.isEmpty ? null : () => Navigator.pop(ctx, true),
            child: Text(visibility == 'friends' ? 'Share to inbox' : visibility == 'public' ? 'Publish' : 'Save')),
        ],
      ),
    ));
    if (save != true) return;
    try {
      final sent = await service.shareDream(ref.id, visibility, visibility == 'friends' ? shared.toList() : []);
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
        visibility == 'friends' ? (sent == 0 ? 'Sharing settings updated.' : 'Dream sent to $sent friend(s).') :
        visibility == 'public' ? 'Dream published to your public dreams.' : 'Dream is now private.')));
    } catch (error) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(chatError(error))));
    }
  }

  Future<void> _delete(BuildContext context, DocumentReference<Map<String, dynamic>> ref,
      Map<String, dynamic> data) async {
    final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Delete dream?'),
      content: const Text('This removes the dream from your library. Generation already submitted may still incur provider charges; stored media cleanup may take longer.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
      ],
    ));
    if (confirmed != true) return;
    // The Firestore document is deleted first; orphaned blobs can be cleaned by a trusted backend.
    await ref.delete();
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Dream deleted from your library.')));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('My Dream Library')),
    body: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance.collection('dreams')
          .where('ownerUid', isEqualTo: uid).snapshots(),
      builder: (context, snapshot) {
        if (snapshot.hasError) return Center(child: Text('Could not load dreams: ${snapshot.error}'));
        if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
        final docs = snapshot.data!.docs.toList()
          ..sort((a, b) {
            final at = (a.data()['createdAt'] as Timestamp?)?.millisecondsSinceEpoch ?? 0;
            final bt = (b.data()['createdAt'] as Timestamp?)?.millisecondsSinceEpoch ?? 0;
            return bt.compareTo(at);
          });
        if (docs.isEmpty) return const Center(child: Text('Your generated dreams will appear here.'));
        if (initialDreamId != null) {
          docs.sort((a, b) => a.id == initialDreamId ? -1 : b.id == initialDreamId ? 1 : 0);
        }
        return ListView.builder(
          padding: const EdgeInsets.all(16), itemCount: docs.length,
          itemBuilder: (context, index) {
            final doc = docs[index];
            final d = doc.data();
            final scenes = d['scenes'] as List<dynamic>? ?? const [];
            final title = (d['title'] as String? ?? '').trim();
            final movie = d['type'] == 'movie';
            final ready = d['status'] == 'completed';
            final status = switch (d['status']) {
              'processing' => movie ? 'Creating opening scene' : 'Creating image',
              'video_ready' => d['videoWaitingReason'] == 'capacity' ? 'Waiting for video capacity' : 'Preparing movie',
              'video_submitting' => 'Preparing movie',
              'video_rendering' => 'Rendering video',
              _ => d['status'] ?? 'queued',
            };
            return Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(
              crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title.isNotEmpty ? title : (d['description'] as String? ?? 'Untitled dream'),
                  maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 6),
                Text('${movie ? 'Movie · ' : ''}$status · ${d['visibility'] ?? 'private'}'),
                if (d['status'] == 'failed') Text(d['error'] as String? ?? 'Generation failed.'),
                if (d['tokenCost'] is num)
                  Text('${d['tokenCost']} tokens · ${d['tokenStatus'] ?? 'pending'}', style: const TextStyle(fontSize: 12)),
                if (movie && ready && d['videoStoragePath'] is String)
                  FilledButton.icon(onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) =>
                    DreamViewerScreen(dreamIds: [doc.id], title: 'Dream Movie'))),
                    icon: const Icon(Icons.play_circle_outline), label: const Text('Play movie')),
                const SizedBox(height: 10),
                ...scenes.map((scene) {
                  final path = (scene as Map)['storagePath'] as String?;
                  if (path == null) return const SizedBox.shrink();
                  return FutureBuilder<String>(
                    future: FirebaseStorage.instance.ref(path).getDownloadURL(),
                    builder: (context, image) => image.hasError ? Text('Image unavailable: ${image.error}') : image.hasData
                        ? Padding(padding: const EdgeInsets.only(bottom: 8),
                            child: Image.network(image.data!, height: 220, width: double.infinity, fit: BoxFit.cover))
                        : const SizedBox(height: 50, child: Center(child: CircularProgressIndicator())),
                  );
                }),
                Wrap(spacing: 8, children: [
                  TextButton.icon(onPressed: ready ? () => _export(context, d) : null, icon: const Icon(Icons.save_alt), label: const Text('Save / Send')),
                  TextButton.icon(onPressed: ready || d['status'] == 'failed' ? () => _regenerate(context, d) : null, icon: const Icon(Icons.refresh), label: const Text('Regenerate')),
                  TextButton.icon(onPressed: ready ? () => _edit(context, doc.reference, d) : null,
                      icon: const Icon(Icons.edit_outlined), label: const Text('Edit')),
                  TextButton.icon(onPressed: ready ? () => _sharing(context, doc.reference, d) : null,
                      icon: const Icon(Icons.share_outlined), label: const Text('Share')),
                  TextButton.icon(onPressed: ready || d['status'] == 'failed' ? () => _delete(context, doc.reference, d) : null,
                      icon: const Icon(Icons.delete_outline), label: const Text('Delete')),
                ]),
              ],
            )));
          },
        );
      },
    ),
  );
}


