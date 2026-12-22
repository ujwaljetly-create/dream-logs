import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/services/profile_service.dart';
import '../../models/character_photo.dart';
import '../../widgets/character_photo_image.dart';
import '../dreams/dream_library_screen.dart';
import '../wallet/dream_wallet_screen.dart';
import '../../core/theme/app_theme.dart';
import '../../widgets/dream_gradient.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});
  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final service = ProfileService();

  Future<void> _edit(Map<String, dynamic> data) async {
    final name = TextEditingController(text: data['displayName'] as String? ?? '');
    final bio = TextEditingController(text: data['bio'] as String? ?? '');
    final save = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Edit profile'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: name, decoration: const InputDecoration(labelText: 'Display name')),
        const SizedBox(height: 12),
        TextField(controller: bio, maxLines: 3, decoration: const InputDecoration(labelText: 'Bio')),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Save')),
      ],
    ));
    if (save == true) await service.updateProfile(displayName: name.text, bio: bio.text);
  }

  Future<void> _choosePhoto({required bool avatar}) async {
    final choice = await showModalBottomSheet<String>(context: context, builder: (ctx) =>
      SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(leading: const Icon(Icons.camera_alt), title: const Text('Take a new photo'),
          onTap: () => Navigator.pop(ctx, 'camera')),
        ListTile(leading: const Icon(Icons.photo_library), title: const Text('Choose from phone gallery'),
          onTap: () => Navigator.pop(ctx, 'gallery')),
        if (!avatar) ListTile(leading: const Icon(Icons.account_circle), title: const Text('Use my profile picture'),
          onTap: () => Navigator.pop(ctx, 'profile')),
      ])));
    if (choice == null) return;
    try {
      if (choice == 'profile') {
        await service.useProfilePictureForDreams();
      } else {
        final source = choice == 'camera' ? ImageSource.camera : ImageSource.gallery;
        if (avatar) { await service.uploadProfilePhoto(source: source); }
        else { await service.addDreamReferencePhoto(source: source); }
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Photo error: $e')));
    }
  }

  Future<void> _photoAction(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Photo error: $e')));
    }
  }

  Future<void> _deletePhoto(CharacterPhoto photo) async {
    final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Delete character photo?'),
      content: const Text('It will no longer be available for future dreams.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
      ],
    ));
    if (confirmed == true) await _photoAction(() => service.deleteCharacterPhoto(photo));
  }

  @override
  Widget build(BuildContext context) => DreamGradient(child: SafeArea(
    child: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: service.watchProfile(),
      builder: (context, snapshot) {
        final data = snapshot.data?.data() ?? {};
        final photo = data['photoUrl'] as String?;
        final username = data['username'] as String? ?? '';
        return ListView(padding: const EdgeInsets.all(20), children: [
          const SizedBox(height: 18),
          Center(child: Stack(children: [
            CircleAvatar(radius: 48, backgroundColor: DreamColors.surface2,
              backgroundImage: photo == null ? null : NetworkImage(photo),
              child: photo == null ? const Icon(Icons.person_outline, size: 42) : null),
            Positioned(right: 0, bottom: 0, child: CircleAvatar(radius: 17, backgroundColor: DreamColors.violet,
              child: IconButton(padding: EdgeInsets.zero, iconSize: 18, onPressed: () => _choosePhoto(avatar: true), icon: const Icon(Icons.camera_alt_outlined)))),
          ])),
          const SizedBox(height: 12),
          Center(child: Text(data['displayName'] as String? ?? 'Your Dream Log', style: Theme.of(context).textTheme.headlineMedium)),
          Center(child: Text('@' + username, style: const TextStyle(color: DreamColors.muted))),
          const SizedBox(height: 12),
          Center(child: OutlinedButton.icon(onPressed: () => _edit(data), icon: const Icon(Icons.edit_outlined), label: const Text('Edit profile'))),
          const SizedBox(height: 18),
          Text(data['bio'] as String? ?? '', textAlign: TextAlign.center),
          const SizedBox(height: 20),
          FilledButton.icon(onPressed: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => const DreamLibraryScreen())),
            icon: const Icon(Icons.auto_stories_outlined), label: const Text('My Dream Library')),
          const SizedBox(height: 12),
          OutlinedButton.icon(onPressed: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => const DreamWalletScreen())),
            icon: const Icon(Icons.stars_rounded), label: const Text('Dream Token Wallet')),
          const SizedBox(height: 28),
          Row(children: [
            Expanded(child: Text('My Character', style: Theme.of(context).textTheme.titleLarge)),
            FilledButton.icon(onPressed: () => _choosePhoto(avatar: false), icon: const Icon(Icons.add_a_photo_outlined), label: const Text('Add photo')),
          ]),
          const SizedBox(height: 8),
          const Text('Add pictures of yourself. Default photos are used automatically when you are in a dream. Friends can only use the photos you explicitly allow.',
            style: TextStyle(color: DreamColors.muted, height: 1.4)),
          const SizedBox(height: 14),
          StreamBuilder<List<CharacterPhoto>>(
            stream: service.watchCharacterPhotos(),
            builder: (context, photos) {
              if (photos.hasError) return const Text('Could not load My Character.');
              if (!photos.hasData) return const Center(child: CircularProgressIndicator());
              if (photos.data!.isEmpty) return const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: Text('No character photos yet. Add a photo to get started.', style: TextStyle(color: DreamColors.muted)));
              return Column(children: photos.data!.map((photo) {
                return Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: DreamColors.surface, borderRadius: BorderRadius.circular(18)),
                  child: Column(children: [
                    Row(children: [
                      CharacterPhotoImage(path: photo.storagePath, size: 72),
                      const SizedBox(width: 12),
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(photo.isDefault ? 'Default reference' : 'Character photo',
                          style: Theme.of(context).textTheme.titleMedium),
                        Text(photo.availableForFriends ? 'Available to friends' : 'Only me',
                          style: const TextStyle(color: DreamColors.muted)),
                      ])),
                      IconButton(tooltip: 'Delete photo', onPressed: () => _deletePhoto(photo),
                        icon: const Icon(Icons.delete_outline)),
                    ]),
                    SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Use as default'),
                      value: photo.isDefault, onChanged: (v) => _photoAction(() => service.setDreamPhotoDefault(photo.id, v))),
                    SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Allow friends to use'),
                      value: photo.availableForFriends, onChanged: (v) => _photoAction(() => service.setDreamPhotoAvailable(photo.id, v))),
                  ]),
                );
              }).toList());
            },
          ),
        ]);
      },
    ),
  ));
}


