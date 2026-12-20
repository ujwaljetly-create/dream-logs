import 'package:cloud_firestore/cloud_firestore.dart';

class CharacterPhoto {
  const CharacterPhoto({
    required this.id,
    required this.storagePath,
    required this.availableForFriends,
    required this.isDefault,
  });

  final String id;
  final String storagePath;
  final bool availableForFriends;
  final bool isDefault;

  factory CharacterPhoto.fromDocument(
    QueryDocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    final data = doc.data();
    return CharacterPhoto(
      id: doc.id,
      storagePath: data['storagePath'] as String? ?? '',
      availableForFriends: data['availableForDreams'] == true,
      isDefault: data['isDefault'] == true,
    );
  }

  static List<String> resolve(
    List<CharacterPhoto> photos,
    List<String>? overrideIds,
  ) {
    return photos
        .where((p) => overrideIds == null
            ? p.isDefault
            : overrideIds.contains(p.id))
        .map((p) => p.id)
        .toList();
  }
}
