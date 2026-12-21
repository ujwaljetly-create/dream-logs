import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'dream_cast_service.dart';

typedef ChatDoc = QueryDocumentSnapshot<Map<String, dynamic>>;
typedef ChatSnapshot = QuerySnapshot<Map<String, dynamic>>;

class ChatService {
  final FirebaseFirestore db = FirebaseFirestore.instance;
  final FirebaseFunctions _functions = FirebaseFunctions.instanceFor(region: 'us-central1');
  late final String uid = FirebaseAuth.instance.currentUser!.uid;

  Stream<ChatSnapshot> watchConversations() => db.collection('conversations')
      .where('participants', arrayContains: uid)
      .orderBy('updatedAt', descending: true).snapshots();

  Stream<ChatSnapshot> watchUnread() => db.collection('chatMessages')
      .where('recipientUid', isEqualTo: uid)
      .where('readAt', isNull: true).snapshots();

  Stream<ChatSnapshot> watchPendingDelivery() => db.collection('chatMessages')
      .where('recipientUid', isEqualTo: uid)
      .where('deliveredAt', isNull: true).limit(100)
      .snapshots(includeMetadataChanges: true);

  Stream<ChatSnapshot> watchMessages(String id, {int limit = 60}) => db
      .collection('chatMessages').where('participants', arrayContains: uid)
      .where('conversationId', isEqualTo: id)
      .orderBy('createdAt', descending: true).limit(limit).snapshots();

  Future<String> openChat(String peerUid) async {
    final response = await _functions.httpsCallable('openChat').call({'peerUid': peerUid});
    return (response.data as Map)['conversationId'] as String;
  }

  String newMessageNonce() => db.collection('chatMessages').doc().id;

  Future<void> sendMessage(String peerUid, String text, String nonce) async {
    await _functions.httpsCallable('sendChatMessage').call({
      'peerUid': peerUid, 'text': text, 'nonce': nonce,
    });
  }

  Future<int> shareDream(String dreamId, String visibility, List<String> recipients) async {
    final response = await _functions.httpsCallable('shareDream').call({
      'dreamId': dreamId, 'visibility': visibility, 'recipientUids': recipients,
    });
    return ((response.data as Map)['sentTo'] as num).toInt();
  }

  Future<void> registerDevice(String token) async {
    await _functions.httpsCallable('registerChatDevice').call({'token': token});
  }

  Future<void> acknowledge(ChatDoc doc, {required bool read}) async {
    await db.runTransaction((tx) async {
      final current = await tx.get(doc.reference);
      final data = current.data();
      if (data == null || data['recipientUid'] != uid) return;
      final updates = <String, dynamic>{};
      if (data['deliveredAt'] == null) updates['deliveredAt'] = FieldValue.serverTimestamp();
      if (read && data['readAt'] == null) updates['readAt'] = FieldValue.serverTimestamp();
      if (updates.isNotEmpty) tx.update(doc.reference, updates);
    });
  }

  Stream<DocumentSnapshot<Map<String, dynamic>>> watchTyping(String conversationId, String peerUid) =>
      db.collection('conversations').doc(conversationId).collection('typing').doc(peerUid).snapshots();

  Future<void> setTyping(String conversationId, bool active) async {
    await db.collection('conversations').doc(conversationId).collection('typing').doc(uid).set({
      'typing': active, 'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  Future<CastUser> profile(String other) async {
    try {
      final friend = await DreamCastService().getUserByUid(other);
      if (friend != null && friend.displayName.trim().isNotEmpty) return friend;
    } catch (_) {}
    return CastUser(uid: other, username: '', displayName: 'Dream Logs friend');
  }

  Future<List<CastUser>> _resolveFriends(List<ChatDoc> invites) async {
    final ids = <String, CastUser>{};
    for (final invite in invites) {
      final d = invite.data();
      if (d['status'] != 'accepted') continue;
      final other = (d['senderUid'] == uid ? d['recipientUid'] : d['senderUid']);
      if (other is String && other != uid && other.isNotEmpty) {
        final side = d['senderUid'] == uid ? 'recipient' : 'sender';
        final name = (d['${side}DisplayName'] as String? ?? '').trim();
        final username = (d['${side}Username'] as String? ?? '').trim();
        ids[other] = CastUser(uid: other, username: username == other ? '' : username,
          displayName: name.isNotEmpty && name != other ? name :
            username.isNotEmpty && username != other ? username : 'Dream Logs friend',
          photoUrl: d['${side}PhotoUrl'] as String?);
      }
    }
    final friends = await Future.wait(ids.entries.map((entry) async {
      final current = await profile(entry.key);
      return current.displayName == 'Dream Logs friend' ? entry.value : current;
    }));
    return friends..sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));
  }

  Future<List<CastUser>> loadFriends() async {
    final results = await Future.wait([
      db.collection('castInvites').where('senderUid', isEqualTo: uid).get(),
      db.collection('castInvites').where('recipientUid', isEqualTo: uid).get(),
    ]);
    return _resolveFriends([...results[0].docs, ...results[1].docs]);
  }

  Stream<List<CastUser>> watchFriends() {
    late StreamController<List<CastUser>> controller;
    StreamSubscription<ChatSnapshot>? sentSub;
    StreamSubscription<ChatSnapshot>? receivedSub;
    ChatSnapshot? sent;
    ChatSnapshot? received;
    var version = 0;
    Future<void> emit() async {
      if (sent == null || received == null) return;
      final current = ++version;
      final friends = await _resolveFriends([...sent!.docs, ...received!.docs]);
      if (!controller.isClosed && current == version) controller.add(friends);
    }
    controller = StreamController<List<CastUser>>(
      onListen: () {
        sentSub = db.collection('castInvites').where('senderUid', isEqualTo: uid).snapshots().listen((s) {
          sent = s;
          unawaited(emit());
        }, onError: controller.addError);
        receivedSub = db.collection('castInvites').where('recipientUid', isEqualTo: uid).snapshots().listen((s) {
          received = s;
          unawaited(emit());
        }, onError: controller.addError);
      },
      onCancel: () async {
        version++;
        await sentSub?.cancel();
        await receivedSub?.cancel();
        // Do not close from onCancel: cancellation is already in progress.
      },
    );
    return controller.stream;
  }
}
