import 'dart:typed_data';
import 'dart:convert';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';

/// Uses authenticated Storage reads, not shareable download URLs.
class CharacterPhotoImage extends StatefulWidget {
  const CharacterPhotoImage({super.key, required this.path, this.size = 76, this.friendUid, this.photoId});
  final String path;
  final double size;
  final String? friendUid;
  final String? photoId;

  @override
  State<CharacterPhotoImage> createState() => _CharacterPhotoImageState();
}

class _CharacterPhotoImageState extends State<CharacterPhotoImage> {
  late Future<Uint8List?> _bytes;

  Future<Uint8List?> _load() async {
    if (widget.friendUid != null) {
      final result = await FirebaseFunctions.instanceFor(region: 'us-central1')
          .httpsCallable('getCharacterPhoto')
          .call({'userId': widget.friendUid, 'photoId': widget.photoId});
      return base64Decode((result.data as Map)['image'] as String);
    }
    if (widget.path.isEmpty) return null;
    return FirebaseStorage.instance.ref(widget.path).getData(10 * 1024 * 1024);
  }

  @override
  void initState() {
    super.initState();
    _bytes = _load();
  }

  @override
  void didUpdateWidget(covariant CharacterPhotoImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path || oldWidget.friendUid != widget.friendUid ||
        oldWidget.photoId != widget.photoId) _bytes = _load();
  }

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(12),
    child: SizedBox(
      width: widget.size,
      height: widget.size,
      child: FutureBuilder<Uint8List?>(
        future: _bytes,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator(strokeWidth: 2));
          }
          final bytes = snapshot.data;
          if (bytes == null || snapshot.hasError) {
            return const Icon(Icons.broken_image_outlined);
          }
          return Image.memory(bytes, fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined));
        },
      ),
    ),
  );
}
