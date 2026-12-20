import 'dart:io';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:image_picker/image_picker.dart';

import '../../models/character_photo.dart';

class ProfileService {
  final _auth = FirebaseAuth.instance;
  final _db = FirebaseFirestore.instance;
  final _storage = FirebaseStorage.instance;
  final _picker = ImagePicker();

  String get uid => _auth.currentUser!.uid;

  Stream<DocumentSnapshot<Map<String, dynamic>>> watchProfile() =>
      _db.collection('users').doc(uid).snapshots();

  CollectionReference<Map<String, dynamic>> _photos(String userId) =>
      _db.collection('users').doc(userId).collection('dreamPhotos');

  Stream<List<CharacterPhoto>> watchCharacterPhotos({String? friendUid}) {
    final Query<Map<String, dynamic>> query = friendUid == null
        ? _photos(uid)
        : _photos(friendUid).where('availableForDreams', isEqualTo: true);
    return query.snapshots().map((snapshot) {
      final docs = snapshot.docs.toList()
        ..sort((a, b) {
          final at = (a.data()['createdAt'] as Timestamp?)?.millisecondsSinceEpoch ?? 0;
          final bt = (b.data()['createdAt'] as Timestamp?)?.millisecondsSinceEpoch ?? 0;
          return at.compareTo(bt);
        });
      return docs.map(CharacterPhoto.fromDocument).toList();
    });
  }

  Future<void> updateProfile({required String displayName, required String bio}) async {
    await _db.collection('users').doc(uid).update({
      'displayName': displayName.trim(),
      'bio': bio.trim(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
    await _auth.currentUser?.updateDisplayName(displayName.trim());
  }

  Future<void> uploadProfilePhoto({ImageSource source = ImageSource.gallery}) async {
    final photo = await _picker.pickImage(source: source, imageQuality: 88, maxWidth: 1400);
    if (photo == null) return;
    final ref = _storage.ref('users/$uid/profile/avatar.jpg');
    await ref.putFile(File(photo.path));
    final url = await ref.getDownloadURL();
    await _db.collection('users').doc(uid).update({
      'photoUrl': url, 'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  Future<String?> addDreamReferencePhoto({ImageSource source = ImageSource.gallery}) async {
    final photo = await _picker.pickImage(source: source, imageQuality: 90, maxWidth: 1800);
    if (photo == null) return null;
    final doc = _photos(uid).doc();
    final ref = _storage.ref('users/$uid/dreamPhotos/${doc.id}');
    final bytes = await photo.readAsBytes();
    if (bytes.length > 10 * 1024 * 1024) {
      throw StateError('Choose an image under 10 MB.');
    }
    final type = _imageType(bytes);
    await ref.putData(bytes, SettableMetadata(contentType: type));
    await _savePhoto(doc, ref);
    return doc.id;
  }

  Future<String?> useProfilePictureForDreams() async {
    final profile = await _db.collection('users').doc(uid).get();
    final url = profile.data()?['photoUrl'] as String?;
    if (url == null || url.isEmpty) throw StateError('Add a profile picture first.');
    final original = _storage.ref('users/$uid/profile/avatar.jpg');
    final bytes = await original.getData(10 * 1024 * 1024);
    if (bytes == null) throw StateError('Profile picture unavailable.');
    final doc = _photos(uid).doc();
    final dest = _storage.ref('users/$uid/dreamPhotos/${doc.id}');
    await dest.putData(bytes, SettableMetadata(contentType: _imageType(bytes)));
    await _savePhoto(doc, dest);
    return doc.id;
  }

  String _imageType(Uint8List bytes) {
    if (bytes.length >= 8 &&
        bytes[0] == 137 && bytes[1] == 80 && bytes[2] == 78 && bytes[3] == 71 &&
        bytes[4] == 13 && bytes[5] == 10 && bytes[6] == 26 && bytes[7] == 10) return 'image/png';
    if (bytes.length >= 3 && bytes[0] == 255 && bytes[1] == 216 && bytes[2] == 255) return 'image/jpeg';
    if (bytes.length >= 12 && String.fromCharCodes(bytes.sublist(0, 4)) == 'RIFF' &&
        String.fromCharCodes(bytes.sublist(8, 12)) == 'WEBP') return 'image/webp';
    throw StateError('Choose a JPEG, PNG or WebP image.');
  }

  Future<void> _savePhoto(DocumentReference<Map<String, dynamic>> doc, Reference ref) async {
    try {
      await doc.set({
        'storagePath': ref.fullPath,
        'availableForDreams': false,
        'isDefault': false,
        'createdAt': FieldValue.serverTimestamp(),
      });
    } catch (_) {
      await ref.delete();
      rethrow;
    }
  }

  Future<void> setDreamPhotoAvailable(String photoId, bool value) =>
      _photos(uid).doc(photoId).update({'availableForDreams': value});

  Future<void> setDreamPhotoDefault(String photoId, bool value) =>
      _photos(uid).doc(photoId).update({'isDefault': value});

  Future<void> deleteCharacterPhoto(CharacterPhoto photo) async {
    await _photos(uid).doc(photo.id).delete();
    if (photo.storagePath.isNotEmpty) {
      try {
        await _storage.ref(photo.storagePath).delete();
      } on FirebaseException catch (e) {
        if (e.code != 'object-not-found') rethrow;
      }
    }
  }
}
