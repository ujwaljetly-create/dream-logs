import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

class DreamWalletService {
  static const int storyTokens = 20;
  static const int movieTokens = 100;
  static const int welcomeTokens = 40;

  final _db = FirebaseFirestore.instance;
  final _functions = FirebaseFunctions.instanceFor(region: 'us-central1');
  String get uid => FirebaseAuth.instance.currentUser!.uid;

  DocumentReference<Map<String, dynamic>> get _wallet => _db.collection('dreamWallets').doc(uid);

  Future<void> ensureWallet() async {
    await _functions.httpsCallable('ensureDreamWallet').call();
  }

  Stream<DocumentSnapshot<Map<String, dynamic>>> watchWallet() => _wallet.snapshots();

  Stream<QuerySnapshot<Map<String, dynamic>>> watchTransactions() =>
      _wallet.collection('transactions').orderBy('createdAt', descending: true).limit(100).snapshots();

  // Reuse a nonce when the same request is retried after a lost response.
  // The authenticated backend also enforces idempotency across concurrent requests.
  static final _pendingNonces = <String, String>{};
  static final _pendingCalls = <String, Future<String>>{};

  Future<String> generate(Map<String, dynamic> data) {
    final key = '$uid:${jsonEncode(data)}';
    final ongoing = _pendingCalls[key];
    if (ongoing != null) return ongoing;
    final nonce = _pendingNonces.putIfAbsent(key, () => _db.collection('dreams').doc().id);
    final future = _submit(key, nonce, data);
    _pendingCalls[key] = future;
    return future;
  }

  Future<String> _submit(String key, String nonce, Map<String, dynamic> data) async {
    try {
      final response = await _functions.httpsCallable('requestDreamGeneration').call({...data, 'nonce': nonce});
      final id = (response.data as Map)['dreamId'] as String;
      _pendingNonces.remove(key);
      return id;
    } on FirebaseFunctionsException catch (e) {
      // Definitive validation/limit errors do not create a new reservation.
      if (['invalid-argument', 'failed-precondition', 'resource-exhausted', 'already-exists', 'unauthenticated'].contains(e.code)) {
        _pendingNonces.remove(key);
      }
      rethrow;
    } finally {
      _pendingCalls.remove(key);
    }
  }

  static String errorMessage(Object error) => error is FirebaseFunctionsException
      ? (error.message ?? 'Generation could not be started. Please try again.')
      : 'Generation could not be started. Please try again.';
}
