import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

class WalletConnectionError implements Exception {
  const WalletConnectionError(this.stage, this.code, {this.diagnostic});
  final String stage;
  final String code;
  final String? diagnostic;
}

class DreamWalletService {
  static const int storyTokens = 20;
  static const int movieTokens = 100;
  static const int welcomeTokens = 40;

  final _db = FirebaseFirestore.instance;
  final _functions = FirebaseFunctions.instanceFor(region: 'us-central1');
  String get uid => FirebaseAuth.instance.currentUser!.uid;

  DocumentReference<Map<String, dynamic>> get _wallet => _db.collection('dreamWallets').doc(uid);

  // Home and Create can mount simultaneously. Only one initialization call
  // per signed-in account is needed; the server grant remains idempotent.
  static final _initializing = <String, Future<void>>{};

  Future<void> ensureWallet() {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return Future.error(const WalletConnectionError('Sign in', 'unauthenticated'));
    return _initializing.putIfAbsent(user.uid, () => _initialize(user));
  }

  Future<void> _initialize(User user) async {
    try {
      final ref = _db.collection('dreamWallets').doc(user.uid);
      // An existing wallet remains accessible if the callable is temporarily
      // down. Do not manufacture a balance or grant tokens from the client.
      await _withRetry('Firestore wallet', user, () async {
        final snapshot = await ref.get(const GetOptions(source: Source.server));
        if (!snapshot.exists) {
          await _withRetry('Wallet initialization', user, () async {
            await _functions.httpsCallable('ensureDreamWallet').call(<String, dynamic>{});
          });
        }
      });
    } finally {
      _initializing.remove(user.uid);
    }
  }

  Future<void> _withRetry(String stage, User user, Future<void> Function() action) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        if (FirebaseAuth.instance.currentUser?.uid != user.uid) {
          throw const WalletConnectionError('Sign in', 'unauthenticated');
        }
        await action();
        return;
      } on FirebaseException catch (error) {
        if (attempt == 0 && error.code == 'unauthenticated') {
          try { await user.getIdToken(true); } on FirebaseException catch (authError) {
            throw _connectionError('Sign in', authError);
          }
          continue;
        }
        if (attempt == 0 && ['unavailable', 'deadline-exceeded', 'aborted'].contains(error.code)) {
          await Future<void>.delayed(const Duration(milliseconds: 800));
          continue;
        }
        throw _connectionError(stage, error);
      }
    }
  }

  static WalletConnectionError _connectionError(String stage, FirebaseException error) {
    final details = error is FirebaseFunctionsException ? error.details : null;
    final raw = details is Map ? details['diagnosticCode'] : null;
    final diagnostic = raw is String && RegExp(r'^WALLET_DB_[A-Z0-9_-]{1,40}$').hasMatch(raw) ? raw : null;
    debugPrint('Dream wallet: $stage · ${error.code}${diagnostic == null ? '' : ' · $diagnostic'}');
    return WalletConnectionError(stage, error.code, diagnostic: diagnostic);
  }

  static String walletErrorMessage(Object? error, {String stage = 'Wallet'}) {
    final info = error is WalletConnectionError ? error :
      error is FirebaseException ? _connectionError(stage, error) :
      WalletConnectionError(stage, 'unknown');
    final hint = switch (info.code) {
      'unauthenticated' => 'Please sign in again and retry.',
      'permission-denied' => 'Access to the wallet was denied. Check that the latest Firebase rules are deployed.',
      'not-found' => 'The wallet service is unavailable. Check that ensureDreamWallet is deployed in us-central1.',
      'unavailable' || 'deadline-exceeded' => 'The wallet service is temporarily unavailable. Check your connection and retry.',
      _ => 'The wallet service could not finish. Please retry or contact support.',
    };
    return '$hint\n\n${info.stage} · ${info.code}${info.diagnostic == null ? '' : '\n${info.diagnostic}'}';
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
