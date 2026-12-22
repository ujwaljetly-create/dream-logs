import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../../core/services/profile_service.dart';
import '../../models/character_photo.dart';
import '../../widgets/character_photo_image.dart';
import '../dreams/dream_library_screen.dart';
import '../dreams/widgets/dream_video_player.dart';
import '../../core/services/dream_wallet_service.dart';
import '../wallet/dream_wallet_screen.dart';

import '../../core/theme/app_theme.dart';
import '../../core/services/dream_cast_service.dart';
import '../../widgets/dream_gradient.dart';

class CreateDreamScreen extends StatefulWidget {
  const CreateDreamScreen({super.key});
  @override
  State<CreateDreamScreen> createState() => _CreateDreamScreenState();
}

class _CreateDreamScreenState extends State<CreateDreamScreen> {
  bool movie = false;
  String style = 'Cinematic';
  late final selected = <String>{uid};
  // Absence means use all current defaults; a list means an explicit override.
  final referencePhotoIds = <String, List<String>>{};
  final _friendProfiles = <String, Future<CastUser?>>{};
  final description = TextEditingController();
  bool saving = false;
  final profileService = ProfileService();
  final walletService = DreamWalletService();
  final castService = DreamCastService();
  late final _sent = castService.watchSentInvites();
  late final _incoming = castService.watchIncomingInvites();
  late final _personas = castService.watchPersonas();
  bool addingPhoto = false;

  Future<void> _addPhoto() async {
    final option = await showModalBottomSheet<String>(context: context, builder: (ctx) =>
      SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(title: const Text('Take photo'), leading: const Icon(Icons.camera_alt),
          onTap: () => Navigator.pop(ctx, 'camera')),
        ListTile(title: const Text('Choose from phone gallery'), leading: const Icon(Icons.photo_library),
          onTap: () => Navigator.pop(ctx, 'gallery')),
        ListTile(title: const Text('Use profile picture'), leading: const Icon(Icons.account_circle),
          onTap: () => Navigator.pop(ctx, 'profile')),
      ])));
    if (option == null || !mounted) return;
    setState(() => addingPhoto = true);
    try {
      final id = option == 'profile'
          ? await profileService.useProfilePictureForDreams()
          : await profileService.addDreamReferencePhoto(source: option == 'camera' ? ImageSource.camera : ImageSource.gallery);
      if (id != null && mounted) {
        setState(() {
          selected.add(uid);
          referencePhotoIds[uid] = [id];
        });
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Photo error: $e')));
    } finally {
      if (mounted) setState(() => addingPhoto = false);
    }
  }

  void _chooseReference(String userId, List<String>? ids) {
    setState(() {
      if (ids == null) {
        referencePhotoIds.remove(userId);
      } else {
        referencePhotoIds[userId] = ids;
      }
    });
  }

  @override
  void dispose() { description.dispose(); super.dispose(); }

  Future<void> _submit() async {
    final prompt = description.text.trim();
    if (prompt.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Describe your dream first.')));
      return;
    }
    if (saving) return;
    setState(() => saving = true);
    try {
      final cost = movie ? DreamWalletService.movieTokens : DreamWalletService.storyTokens;
      final accepted = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        title: Text(movie ? 'Create a Dream Movie?' : 'Create a Dream Story?'),
        content: Text(movie
          ? 'Reserve $cost Dream Tokens for a 5-second movie. The selected references create an opening image, which is sent to Runway. Tokens are returned if generation fails.'
          : 'Reserve $cost Dream Tokens to generate your dream image. Tokens are returned if generation fails.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Generate · $cost tokens')),
        ],
      ));
      if (accepted != true || !mounted) return;
      final jobId = await walletService.generate({
        'description': prompt, 'type': movie ? 'movie' : 'story',
        'style': style, 'castIds': selected.toList(),
        'referencePhotoIds': {
          for (final entry in referencePhotoIds.entries)
            if (selected.contains(entry.key)) entry.key: entry.value,
        },
        if (movie) 'videoConsent': true,
      });
      if (mounted) {
        await Navigator.of(context).push(MaterialPageRoute(builder: (_) => _DreamJobScreen(jobId: jobId)));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(DreamWalletService.errorMessage(e))));
    } finally { if (mounted) setState(() => saving = false); }
  }

  String get uid => FirebaseAuth.instance.currentUser!.uid;

  @override
  Widget build(BuildContext context) => DreamGradient(child: SafeArea(child: ListView(
    padding: const EdgeInsets.all(20), children: [
      Row(children: [
        Expanded(child: Text('Tell Your Dream', style: Theme.of(context).textTheme.headlineMedium)),
        const DreamWalletChip(),
      ]),
      const SizedBox(height: 8),
      const Text('Describe everything you remember. People, places, emotions, sounds — even the strange parts.',
        style: TextStyle(color: DreamColors.muted, height: 1.45)),
      const SizedBox(height: 20),
      TextField(controller: description, minLines: 6, maxLines: 10, decoration: InputDecoration(hintText: 'Last night I dreamed about...')),
      const SizedBox(height: 22),
      const Text('Who was in your dream?', style: TextStyle(fontWeight: FontWeight.bold, fontFamily: 'Arial')),
      const SizedBox(height: 6),
      const Text('Select the people in your dream. Default character photos are used automatically; you can change them below.',
        style: TextStyle(color: DreamColors.muted, fontSize: 12)),
      const SizedBox(height: 12),
      StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _sent,
        builder: (context, sent) => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: _incoming,
          builder: (context, incoming) => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: _personas,
            builder: (context, personas) {
              if (sent.hasError || incoming.hasError || personas.hasError) {
                return const Text('Could not load Dream Cast.');
              }
              if (!sent.hasData || !incoming.hasData || !personas.hasData) {
                return const LinearProgressIndicator();
              }
              final friendIds = <String>{};
              for (final doc in [...sent.data!.docs, ...incoming.data!.docs]) {
                final d = doc.data();
                if (d['status'] != 'accepted') continue;
                final other = (d['senderUid'] == uid ? d['recipientUid'] : d['senderUid']) as String?;
                if (other != null && other != uid) friendIds.add(other);
              }
              return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Wrap(spacing: 12, runSpacing: 12, children: [
                _CastChoice(label: 'Me', photoUrl: null, selected: selected.contains(uid), onTap: () => _toggle(uid)),
                ...friendIds.map((id) => FutureBuilder<CastUser?>(
                  future: _friendProfiles.putIfAbsent(id, () => castService.getUserByUid(id)),
                  builder: (context, snapshot) {
                    final user = snapshot.data;
                    return _CastChoice(
                      label: user?.displayName ?? (snapshot.connectionState == ConnectionState.waiting ? 'Loading...' : 'Friend'),
                      photoUrl: user?.photoUrl,
                      selected: selected.contains(id),
                      onTap: () => _toggle(id),
                    );
                  },
                )),
                ...personas.data!.docs.map((doc) {
                  final d = doc.data();
                  final urls = List<String>.from(d['photoUrls'] ?? const []);
                  final id = 'persona:${doc.id}';
                  return _CastChoice(
                    label: d['name'] as String? ?? 'Person',
                    photoUrl: urls.isEmpty ? null : urls.first,
                    selected: selected.contains(id),
                    onTap: () => _toggle(id),
                  );
                }),
                ]),
                for (final id in friendIds.where(selected.contains))
                  FutureBuilder<CastUser?>(
                    key: ValueKey('reference:$id'),
                    future: _friendProfiles.putIfAbsent(id, () => castService.getUserByUid(id)),
                    builder: (context, user) => _ReferencePicker(
                      key: ValueKey('friend:$id'),
                      service: profileService, friendUid: id,
                      title: '${user.data?.displayName ?? 'Friend'} · reference photos',
                      overrideIds: referencePhotoIds[id],
                      onChanged: (ids) => _chooseReference(id, ids),
                    ),
                  ),
              ]);
            },
          ),
        ),
      ),
      const SizedBox(height: 24),
      Row(children: [
        const Expanded(child: Text('My reference photos', style: TextStyle(fontWeight: FontWeight.bold))),
        TextButton.icon(onPressed: addingPhoto || saving ? null : _addPhoto,
          icon: const Icon(Icons.add_a_photo), label: const Text('Add photo')),
      ]),
      if (selected.contains(uid))
        _ReferencePicker(
          key: const ValueKey('self'),
          service: profileService,
          overrideIds: referencePhotoIds[uid],
          onChanged: (ids) => _chooseReference(uid, ids),
        )
      else
        const Text('Select Me above to use your character photos.', style: TextStyle(color: DreamColors.muted)),
      const SizedBox(height: 24),
      const Text('Create as', style: TextStyle(fontWeight: FontWeight.bold, fontFamily: 'Arial')),
      const SizedBox(height: 10),
      SegmentedButton<bool>(
        segments: const [
          ButtonSegment(value: false, icon: Icon(Icons.photo_library_outlined), label: Text('Dream Story')),
          ButtonSegment(value: true, icon: Icon(Icons.movie_creation_outlined), label: Text('Dream Movie')),
        ],
        selected: {movie}, onSelectionChanged: (s) => setState(() => movie = s.first)),
      Padding(padding: const EdgeInsets.only(top: 10), child: Text(
        movie ? '5-second animated dream · ${DreamWalletService.movieTokens} tokens' :
          'Dream image · ${DreamWalletService.storyTokens} tokens',
        style: const TextStyle(color: DreamColors.muted, fontSize: 12))),
      const SizedBox(height: 24),
      const Text('Visual style', style: TextStyle(fontWeight: FontWeight.bold, fontFamily: 'Arial')),
      const SizedBox(height: 10),
      Wrap(spacing: 8, children: ['Cinematic','Fantasy','Realistic','Animated'].map((s) =>
        ChoiceChip(label: Text(s), selected: style == s, onSelected: (_) => setState(() => style = s))).toList()),
      const SizedBox(height: 30),
      FilledButton.icon(
        style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 18), backgroundColor: DreamColors.violet),
        onPressed: saving || addingPhoto ? null : _submit,
        icon: const Icon(Icons.auto_awesome), label: Text('Recreate My Dream · ${movie ? DreamWalletService.movieTokens : DreamWalletService.storyTokens} tokens')),
    ],
  )));

  void _toggle(String id) => setState(() {
    if (selected.remove(id)) {
      referencePhotoIds.remove(id);
    } else {
      selected.add(id);
    }
  });
}

class _ReferencePicker extends StatefulWidget {
  const _ReferencePicker({super.key, required this.service, this.friendUid,
    this.title, required this.overrideIds, required this.onChanged});
  final ProfileService service;
  final String? friendUid;
  final String? title;
  final List<String>? overrideIds;
  final ValueChanged<List<String>?> onChanged;

  @override
  State<_ReferencePicker> createState() => _ReferencePickerState();
}

class _ReferencePickerState extends State<_ReferencePicker> {
  late final _photos = widget.service.watchCharacterPhotos(friendUid: widget.friendUid);

  Future<void> _toggleDefault(CharacterPhoto photo) async {
    try {
      await widget.service.setDreamPhotoDefault(photo.id, !photo.isDefault);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not update default: $e')));
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<List<CharacterPhoto>>(
    stream: _photos,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return const Padding(padding: EdgeInsets.all(12), child: Text('Character photos unavailable.'));
      }
      if (!snapshot.hasData) return const LinearProgressIndicator();
      final photos = snapshot.data!;
      final used = CharacterPhoto.resolve(photos, widget.overrideIds);
      final isOverride = widget.overrideIds != null;
      final unavailable = isOverride && used.length != widget.overrideIds!.length;
      return Container(
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: DreamColors.surface, borderRadius: BorderRadius.circular(18)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (widget.title != null) Text(widget.title!, style: const TextStyle(fontWeight: FontWeight.bold)),
          Row(children: [
            Expanded(child: Text(
              unavailable ? 'Selected photo is no longer available. Choose another.' :
              used.isEmpty ? 'No reference selected' :
              isOverride ? 'Custom photo for this dream' : '${used.length} default photo(s)',
              style: const TextStyle(color: DreamColors.muted, fontSize: 12))),
            if (isOverride)
              TextButton(onPressed: () => widget.onChanged(null), child: const Text('Use defaults')),
          ]),
          if (photos.isEmpty)
            Text(widget.friendUid == null
              ? 'Add a photo here or in Profile → My Character.'
              : 'This friend has not made any photos available.',
              style: const TextStyle(color: DreamColors.muted, fontSize: 12))
          else ...[
            const Text('Tap a photo to use it instead of the defaults.',
              style: TextStyle(color: DreamColors.muted, fontSize: 12)),
            if (widget.friendUid == null)
              const Text('Tap the star to set or remove a permanent default.',
                style: TextStyle(color: DreamColors.muted, fontSize: 12)),
            const SizedBox(height: 8),
            SizedBox(height: widget.friendUid == null ? 126 : 104, child: ListView(scrollDirection: Axis.horizontal,
              children: photos.map((photo) {
                final active = used.contains(photo.id);
                return Padding(
                  key: ValueKey(photo.id),
                  padding: const EdgeInsets.only(right: 8),
                  child: Semantics(
                    button: true, selected: active,
                    label: photo.isDefault ? 'Default character photo' : 'Character photo',
                    child: InkWell(
                      onTap: () => widget.onChanged([photo.id]),
                      borderRadius: BorderRadius.circular(14),
                      child: Column(children: [
                        Container(
                          padding: const EdgeInsets.all(2),
                          decoration: BoxDecoration(
                            border: Border.all(color: active ? DreamColors.violet : Colors.transparent, width: 2),
                            borderRadius: BorderRadius.circular(14)),
                          child: Stack(children: [
                            CharacterPhotoImage(key: ValueKey(photo.id), path: photo.storagePath, size: 70,
                              friendUid: widget.friendUid, photoId: photo.id),
                            if (active) const Positioned(right: 1, top: 1,
                              child: Icon(Icons.check_circle, color: Colors.greenAccent, size: 20)),
                          ])),
                        if (widget.friendUid == null)
                          IconButton(
                            tooltip: photo.isDefault ? 'Remove default' : 'Set as default',
                            visualDensity: VisualDensity.compact,
                            icon: Icon(photo.isDefault ? Icons.star : Icons.star_border,
                              color: photo.isDefault ? DreamColors.pink : DreamColors.muted),
                            onPressed: () => _toggleDefault(photo),
                          )
                        else if (photo.isDefault)
                          const Text('Default', style: TextStyle(fontSize: 11)),
                      ]),
                    ),
                  ),
                );
              }).toList())),
          ],
        ]),
      );
    },
  );
}

class _CastChoice extends StatelessWidget {
  const _CastChoice({required this.label, required this.photoUrl, required this.selected, required this.onTap});
  final String label; final String? photoUrl; final bool selected; final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: SizedBox(width: 76, child: Column(children: [
      Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(shape: BoxShape.circle,
          border: Border.all(color: selected ? DreamColors.violet : Colors.transparent, width: 3)),
        child: CircleAvatar(radius: 28, backgroundColor: DreamColors.surface2,
          backgroundImage: photoUrl == null ? null : NetworkImage(photoUrl!),
          child: photoUrl == null ? const Icon(Icons.person_outline) : null)),
      const SizedBox(height: 6),
      Text(label, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, fontFamily: 'Arial')),
    ])),
  );
}

class _DreamJobScreen extends StatelessWidget {
  const _DreamJobScreen({required this.jobId});
  final String jobId;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Your Dream')),
    body: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance.collection('dreams').doc(jobId).snapshots(),
      builder: (context, snapshot) {
        if (snapshot.hasError) return Center(child: Text('Could not load dream: ${snapshot.error}'));
        if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
        final data = snapshot.data!.data();
        if (data == null) return const Center(child: Text('Dream not found'));
        final status = data['status'] as String? ?? 'queued';
        final isMovie = data['type'] == 'movie';
        final videoPath = data['videoStoragePath'] as String?;
        if (status == 'failed') {
          return Center(child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('Generation failed: ${data['error'] ?? 'Unknown error'}${data['tokenStatus'] == 'refunded' ? '\n\nDream Tokens returned.' : ''}'),
          ));
        }
        if (status != 'completed') {
          return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 20),
            Text(switch (status) {
              'processing' => isMovie ? 'Creating your movie opening scene…' : 'Creating your dream image…',
              'video_ready' => data['videoWaitingReason'] == 'capacity' ? 'Waiting for video generation capacity…' : 'Preparing your movie for Runway…',
              'video_submitting' => 'Preparing your movie for Runway…',
              'video_rendering' => 'Animating your dream with Runway…',
              _ => 'Waiting for cloud generation…',
            }, textAlign: TextAlign.center),
            const SizedBox(height: 10),
            const Padding(padding: EdgeInsets.symmetric(horizontal: 20), child: Text(
              'You can leave this screen. Your dream will be saved in My Dreams.',
              textAlign: TextAlign.center, style: TextStyle(color: DreamColors.muted))),
          ]));
        }
        final scenes = (data['scenes'] as List<dynamic>? ?? const []);
        return ListView(padding: const EdgeInsets.all(20), children: [
          Text(isMovie ? 'Dream Movie' : 'Dream Story', style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
          const SizedBox(height: 10),
          FilledButton.icon(onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => DreamLibraryScreen(initialDreamId: jobId))), icon: const Icon(Icons.tune), label: const Text('Save, share, edit or regenerate')),
          const SizedBox(height: 8),
          OutlinedButton.icon(onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DreamLibraryScreen())), icon: const Icon(Icons.collections_bookmark), label: const Text('My Dreams')),
          const SizedBox(height: 16),
          if (isMovie && videoPath != null) DreamVideoPlayer(key: ValueKey(videoPath), path: videoPath),
          if (isMovie) Text(data['description'] as String? ?? ''),
          if (!isMovie) ...scenes.map((scene) {
            final item = Map<String, dynamic>.from(scene as Map);
            final path = item['storagePath'] as String?;
            if (path == null) return const SizedBox.shrink();
            return FutureBuilder<String>(
              future: FirebaseStorage.instance.ref(path).getDownloadURL(),
              builder: (context, url) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (url.hasData) Image.network(url.data!, fit: BoxFit.cover)
                else if (url.hasError) Text('Could not load image: ${url.error}')
                else const SizedBox(height: 220, child: Center(child: CircularProgressIndicator())),
                const SizedBox(height: 12),
                Text(item['caption'] as String? ?? ''),
                const SizedBox(height: 24),
              ]),
            );
          }),
        ]);
      },
    ),
  );
}


